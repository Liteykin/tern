import Foundation
import Synchronization
import TernTestKit
import Testing

@testable import TernCore

/// Tern as the client of other MCP servers, with real programs and real connections.
@Suite(.timeLimit(.minutes(1))) struct ClientTests {
    private func command(_ era: StandInServer.Era) -> String { "'\(tool.path)' server \(era.rawValue)" }
    private let task: JSON = ["title": "Täsk", "hours": 3]

    private func reason(_ place: String) async -> String {
        do {
            _ = try await MCPClient(place).tools()
            return "it worked"
        } catch { return error.localizedDescription }
    }

    @Test(arguments: StandInServer.Era.allCases)
    func programsOfBothAges(era: StandInServer.Era) async throws {
        let client = MCPClient(command(era)), tools = try await client.tools()
        #expect(tools.map(\.title) == ["Add Task", "List Tasks", "Fail"])
        #expect(tools[1].readsOnly && !tools[0].readsOnly)
        let added = try await client.call(tools[0], task)
        #expect(added.text.hasPrefix(#"Added {"hours":3,"#) && added.pictures.count == 1 && !added.failed)
        #expect(try await client.call(tools[1], [:]).text.contains("Paint"))
        #expect(try await client.call(tools[2], [:]) == .init(text: "The list is full.", failed: true))
        // It starts again after it was closed, and calls made together share one start.
        await client.close()
        async let one = client.tools(), two = client.tools()
        #expect(try await [one.count, two.count] == [3, 3])
    }

    @Test func programsThatFail() async throws {
        #expect(await reason("no-such-program-here").contains("not found"))
        #expect(await reason("sh -c 'echo no key >&2; exit 3'") == "The server’s program ended. It said: no key")
        // Closing ends a program that never answers, and whoever waits hears of it.
        let client = MCPClient("sleep 60")
        let time = await ContinuousClock().measure {
            async let waits = client.tools()
            try? await Task.sleep(for: .milliseconds(500))
            await client.close()
            do {
                _ = try await waits
                Issue.record("it worked")
            } catch { #expect(error.localizedDescription.contains("ended")) }
        }
        #expect(time < .seconds(3))
    }

    @Test(arguments: StandInServer.Era.allCases)
    func addressesOfBothAges(era: StandInServer.Era) async throws {
        let seen = Seen(), site = TestSite(pages: .temporaryDirectory)
        let server = try WebServer { request in
            await seen.add(request)
            return site.answer(request)
        }
        let address = "http://127.0.0.1:\(server.port)/mcp/\(era.rawValue)", client = MCPClient(address, token: "open-sesame"), tools = try await client.tools()
        #expect(tools.map(\.name) == ["add_task", "list_tasks", "fail"])
        #expect(try await client.call(tools[0], ["title": "Täsk", "urgent": true]).text.hasPrefix("Added"))
        let last = try #require(await seen.requests.last)
        if era == .new {
            #expect(last.header("Mcp-Param-Title") == "=?base64?VMOkc2s=?=" && last.header("Mcp-Param-Urgent") == "true")
            #expect(last.header("Mcp-Name") == "add_task" && last.header("Mcp-Method") == "tools/call")
            #expect(await reason(address).contains("access token"))
        } else {
            #expect(last.header("Mcp-Name").isEmpty && last.header("MCP-Protocol-Version") == "2025-06-18" && last.header("Mcp-Session-Id") == "s1")
        }
    }

    @Test func addressesThatFail() async throws {
        #expect(await reason("http://127.0.0.1:9/mcp") != "it worked")
        let server = try WebServer { _ in .init("text/html", "<p>Hello</p>") }
        #expect(await reason("http://127.0.0.1:\(server.port)/") == "The server answered with an error (200).")
    }

    private actor Seen {
        var requests: [WebServer.Request] = []
        func add(_ request: WebServer.Request) { requests.append(request) }
    }
}
