import Foundation
import Testing

@testable import TernCore

/// Tern as an MCP server.
struct ServerSessionTests {
    private var session = ServerSession()

    private mutating func reply(_ message: JSON) throws -> JSON {
        guard case .reply(let reply) = session.hear(message.description) else { throw BrowserFunction.Mistake(description: "no reply to \(message)") }
        return reply
    }

    @Test mutating func olderClientsShakeHands() throws {
        func hello(_ version: String) -> JSON {
            [
                "jsonrpc": "2.0", "id": 1, "method": "initialize",
                "params": ["protocolVersion": .string(version), "clientInfo": ["name": "old"], "capabilities": [:]],
            ]
        }
        #expect(try reply(hello("2025-06-18")).result.protocolVersion == "2025-06-18")
        #expect(try reply(hello("1999-01-01")).result.protocolVersion == "2025-11-25")
        let notice = session.hear(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        #expect(notice == .nothing)
        let list = try reply(["jsonrpc": "2.0", "id": 2, "method": "tools/list"]).result
        #expect(list.tools.array?.count == 2 && list.resultType.isNull)
        let step = session.hear(#"{"jsonrpc":"2.0","id":"x","method":"tools/call","params":{"name":"execute","arguments":{"code":"1"}}}"#)
        #expect(step == .execute(.init(id: "x", code: "1", client: "old", isModern: false)))
    }

    @Test mutating func modernClientsNeedNoHandshake() throws {
        func ask(_ method: String, _ version: String = "2026-07-28") -> JSON {
            let meta: JSON = ["io.modelcontextprotocol/protocolVersion": .string(version), "io.modelcontextprotocol/clientInfo": ["name": "New\nclient"]]
            return ["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": ["_meta": meta, "name": "execute", "arguments": ["code": "1"]]]
        }
        let about = try reply(ask("server/discover")).result
        #expect(about.supportedVersions[0] == "2026-07-28" && about.resultType == "complete" && about.cacheScope == "public")
        #expect(about._meta["io.modelcontextprotocol/serverInfo"].name == "tern")
        let list = try reply(ask("tools/list")).result
        #expect(list.ttlMs.int != nil)
        #expect(list.tools.encoded.count < 3000, "the point of code mode: what an LLM carries around all the time stays small")
        let refusal = try reply(ask("tools/list", "2031-01-01")).error
        #expect(refusal.code == -32022 && refusal.data.requested == "2031-01-01")
        let step = session.hear(ask("tools/call").description)
        #expect(step == .execute(.init(id: 1, code: "1", client: "Newclient", isModern: true)))
        #expect(try reply(["jsonrpc": "2.0", "id": 1, "method": "nope"]).error.code == -32601)
        guard case .reply(let trouble) = session.hear("{oops") else { throw BrowserFunction.Mistake(description: "no reply") }
        #expect(trouble.error.code == -32700)
    }
}

struct BrowserFunctionTests {
    @Test func functionsCanBeLookedUp() throws {
        let all = BrowserFunction.lookUp("")
        for function in BrowserFunction.all { #expect(all.contains("tern.\(function.name)(")) }
        let some = BrowserFunction.lookUp("click")
        #expect(some.contains("tern.click(args: { ref: string /* From `findElements` */; tab?: string"))
        #expect(some.contains("type Page =") && !some.contains("tern.writeNote("))
        #expect(BrowserFunction.lookUp("zebra").hasPrefix("Nothing matches"))
    }

    @Test(
        arguments: [
            ("click", [:], "needs `ref`"), ("click", ["ref": 3], "`ref` must be a string"), ("click", ["ref": "e1", "x": 1], "takes no `x`"),
            ("click", "e1", "takes one object"),
            ("changeTabs", ["action": "explode"], "one of show, close"), ("changeTabs", ["action": "close", "ids": [1]], "an array of strings"),
            ("sudo", [:], "no such function"),
        ] as [(String, JSON, String)])
    func theDoorRefusesMistakes(name: String, arguments: JSON, says: String) {
        let request: JSON = ["name": .string(name), "args": arguments, "client": "a"]
        #expect { try Door.Request(request.encoded) } throws: { "\($0)".contains(says) }
    }

    @Test func theDoorTellsWhatAFunctionMayDo() throws {
        let request = try Door.Request(Data(#"{"name":"runScript","args":{"code":"1"},"client":"a\u0007b"}"#.utf8))
        #expect(request.function.access == .risks && request.client == "ab")
        #expect(try Door.Request(Data(#"{"name":"overview","args":{}}"#.utf8)).function.access == .reads)
    }
}

/// The real commands, talking to a stand-in for the browser.
@Suite(.timeLimit(.minutes(1))) struct ScriptTests {
    /// An agent's side of a conversation with `Tern mcp`.
    final class Conversation {
        let folder: TemporaryFolder
        let child: Child
        private let door: Door?
        private var reader: Reader

        init(isOpen: Bool = true) throws {
            folder = try TemporaryFolder()
            let socket = folder.url.path + "/s"
            door = isOpen ? try Door(at: socket, answer: Self.browser) : nil
            child = try Child(tool, ["mcp"], environment: ["TERN_SOCKET": socket])
            reader = Reader(child.output)
        }
        deinit { child.kill() }

        @Sendable static func browser(_ request: Door.Request) async throws -> JSON {
            switch request.function.name {
            case "overview": return ["spaces": [["title": "Home", "tabs": [["title": "ünï 🦜"], ["title": "b"]]]]]
            case "wait":
                try await Task.sleep(for: .milliseconds(300))
                return request.arguments.text
            case "screenshot": return ["picture": "QUJD", "title": "A page"]
            case "changeTabs": return .null
            case let name: throw BrowserFunction.Mistake(description: "no \(name)")
            }
        }

        func send(_ message: JSON) async { await child.input.write(message.line) }
        func execute(_ code: String, id: Int = 1) async {
            await send(["jsonrpc": "2.0", "id": .int(id), "method": "tools/call", "params": ["name": "execute", "arguments": ["code": .string(code)]]])
        }
        func script(_ code: String) async throws -> (said: String, failed: Bool, content: JSON) {
            await execute(code)
            let result = try JSON(parsing: try #require(await reader.line())).result
            return (result.content[0].text.string ?? "", result.isError == true, result.content)
        }
    }

    @Test func scriptsDriveTheBrowser() async throws {
        let talk = try Conversation()
        #expect(try FileManager.default.attributesOfItem(atPath: talk.folder.url.path + "/s")[.posixPermissions] as? Int == 0o600)
        for (code, says, fails) in [
            ("const o = await tern.overview(); return o.spaces[0].tabs.map(t => t.title).join()", "ünï 🦜,b", false),
            ("tern.overview().then(o => o.spaces.length)", "1", false),
            ("await tern.changeTabs({ action: 'close' });", "Done. The script returned nothing.", false),
            ("async () => { console.log('step', { a: 1 }); return [1, null]; }", "step {\"a\":1}\n[1,null]", false),
            ("try { await tern.click({ ref: 'e1' }) } catch (e) { return 'caught ' + e.message }", "caught no click", false),
            ("await tern.click({ ref: 'e1' })", "Error: no click", true),
            ("return tern.nothing()", "tern.nothing is not a function", true),
            ("const x = ;", "SyntaxError", true),
            ("await new Promise(() => {})", "will never happen", true),
            (
                "return [typeof fetch, typeof XMLHttpRequest, typeof require, typeof process, typeof document, typeof run].join()",
                "undefined,undefined,undefined,undefined,undefined,undefined", false
            ),
            ("let n = 0; setTimeout(() => n++, 20); await sleep(60); return n", "1", false),
            ("return 'x'.repeat(70000)", "[Cut off after 60000 characters", false),
        ] {
            let (said, failed, _) = try await talk.script(code)
            #expect(said.contains(says) && failed == fails, "\(code) → \(said.prefix(300))")
        }
        let time = try await ContinuousClock().measure {
            let said = try await talk.script("return Promise.all([1, 2, 3, 4, 5].map(n => tern.wait({ text: 't' + n })))").said
            #expect(said == #"["t1","t2","t3","t4","t5"]"#)
        }
        #expect(time < .milliseconds(1200), "calls made together run together")
        let picture = try await talk.script("return tern.screenshot()")
        #expect(picture.said == #"{"title":"A page"}"# && picture.content[1].data == "QUJD" && picture.content[1].type == "image")
    }

    @Test func runawayScriptsAreStopped() async throws {
        let talk = try Conversation()
        for code in ["for (;;) {}", "for (;;) await 0", "for (;;) await tern.overview()"] {
            await talk.execute(code, id: 7)
            try await Task.sleep(for: .milliseconds(400))
            await talk.send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 7]])
        }
        #expect(try await talk.script("return 'still here'").said == "still here", "cancelled scripts get no answer, so the next line is for this one")
        let left = try await Child.run(URL(filePath: "/usr/bin/pgrep"), ["-P", "\(talk.child.id)"]).output
        #expect(left == "", "a cancelled script is still running")
        // Nobody cancels this one, so macOS has to. How long that takes depends on what else the Mac is doing.
        let (said, failed, _) = try await talk.script("for (;;) await 0")
        #expect(failed && said.contains("computed for more than 10 seconds"))
    }

    @Test func aShutDoorIsExplained() async throws {
        let (said, failed, _) = try await Conversation(isOpen: false).script("return tern.overview()")
        #expect(failed && said.contains("turn on access in Settings"))
    }

    @Test func aDoorThatClosesLetsNobodyWait() async throws {
        let folder = try TemporaryFolder(), socket = folder.url.path + "/s"
        var door: Door? = try Door(at: socket) { _ in
            try await Task.sleep(for: .seconds(30))
            return .null
        }
        let channel = try Socket.connect(to: socket)
        await channel.write(Data(#"{"name":"overview","args":{}}"#.utf8) + [10])
        try await Task.sleep(for: .milliseconds(100))
        #expect(door != nil)
        door = nil
        var reader = Reader(channel)
        #expect(await reader.line() == nil)
        #expect(throws: Socket.Failure.self) { try Socket.connect(to: socket) }
    }

    @Test func oneScriptRunsFromTheCommandLine() async throws {
        let good = try await Child.run(tool, ["run", "return", "1", "+", "2"]),
            bad = try await Child.run(tool, ["run", "-"], input: Data("throw new Error('no')".utf8))
        #expect(good.code == 0 && good.output == "3\n")
        #expect(bad.code == 1 && bad.errors == "Error: no\n")
        #expect(try await Child.run(tool, ["functions", "click"]).output.contains("tern.click("))
    }
}
