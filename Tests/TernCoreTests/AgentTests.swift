import Foundation
import Testing

@testable import TernCore

/// Connecting agents must change one entry in their settings and nothing else.
struct SettingsFileTests {
    private let entry: JSON = ["command": "/T", "args": ["mcp"]], path = ["mcpServers", "tern"]

    @Test func anEntryFitsIn() throws {
        let fresh = "{\n  \"mcpServers\": {\n    \"tern\": {\n      \"args\": [\n        \"mcp\"\n      ],\n      \"command\": \"/T\"\n    }\n  }\n}\n"
        #expect(try JSONFile("").setting(path, to: entry) == fresh)
        #expect(try JSONFile("{\"a\":1}").setting(path, to: entry) == "{\"a\":1, \"mcpServers\": {\"tern\":{\"args\":[\"mcp\"],\"command\":\"/T\"}}}")
    }

    @Test(arguments: [
        "{\n  // the theme\n  \"theme\": \"dark\", // like night\n  /* servers */\n  \"mcpServers\": {\n    \"sea\": { \"command\": \"x\" } // keep\n  },\n}\n",
        "{\n\t\"mcpServers\": {\n\t\t\"sea\": {\n\t\t\t\"url\": \"https://a.example//b\"\n\t\t},\n\t},\n\t\"z\": [1, 2,],\n}",
        "{\"mcpServers\":{\"sea\":{\"command\":\"a \\\"} // b\"}},\"n\":-1.5e3}",
        "{\n  \"mcpServers\": {}\n}",
        "{\n  \"mcpServers\": {\n    // none yet\n  }\n}",
        "{\r\n  \"mcpServers\": {\r\n    \"sea\": { \"command\": \"ü\" } // keep\r\n  }\r\n}\r\n",
    ])
    func everythingElseStays(text: String) throws {
        let new = try JSONFile(text).setting(path, to: entry)
        #expect(try JSONFile(new)[path] == entry)
        for note in ["// the theme\n  \"theme\"", "\"dark\", // like night\n", "/* servers */\n  \"mcpServers\"", "// keep", "// none yet"]
        where text.contains(note) {
            #expect(new.contains(note), "\(new)")
        }
        #expect(try JSONFile(new).setting(path, to: entry) == new, "setting it again changes nothing")
        let back = try JSONFile(new).removing(path)
        #expect(try JSONFile(back)[["mcpServers"]] == JSONFile(text)[["mcpServers"]])
        func bare(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        #expect(bare(back) == bare(text))
    }

    @Test(arguments: ["{", "[]", "{\"a\" 1}", "{\"mcpServers\": 3}", "{} {}", "hello", "{\"a\": \"", "{\"a\": \"\\", "{/*", "{\"a\": 1 \"b\": 2}"])
    func whatIsNotUnderstoodIsLeftAlone(text: String) {
        #expect(throws: JSONFile.Odd.self) { try JSONFile(text).setting(path, to: entry) }
    }
}

struct AgentTests {
    private static let app = "/Applications/It's Tern.app/Contents/MacOS/Tern", moved = "/Users/x/Applications/Tern.app/Contents/MacOS/Tern"
    private let home = try! TemporaryFolder()

    private func put(_ file: String, _ text: String) throws {
        try FileManager.default.createDirectory(at: home.file(file).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: home.file(file))
    }
    private func get(_ file: String) throws -> String { try String(contentsOf: home.file(file), encoding: .utf8) }
    private func connect(_ id: String, _ on: Bool = true, to program: String = app) async throws { try await Agent.connect(id, on, in: home.url, to: program) }

    private static let servers = "{\n  \"mcpServers\": {\n    \"sea\": { \"command\": \"x\" }\n  }\n}\n"

    @Test(arguments: [
        ("codex", ".codex/config.toml", "model = \"m\"\n\n[mcp_servers.sea]\ncommand = \"x\"\n\n# about notes\n[notes]\na = [\n  \"b\",\n]\n"),
        ("goose", ".config/goose/config.yaml", "GOOSE_PROVIDER: x\nextensions:\n  developer:\n    enabled: true\n    type: builtin\n\n# end\nother: 1\n"),
        ("cursor", ".cursor/mcp.json", servers), ("gemini", ".gemini/settings.json", servers), ("copilot", ".copilot/mcp-config.json", servers),
        ("droid", ".factory/mcp.json", servers),
        ("claude", "Library/Application Support/Claude/claude_desktop_config.json", servers),
        ("vscode", "Library/Application Support/Code/User/mcp.json", "{\n\t\"servers\": {}\n}"),
        ("zed", ".config/zed/settings.json", "// Zed\n{\n  \"theme\": \"One\",\n}\n"), ("amp", ".config/amp/settings.json", "{\n  \"amp.x\": 1\n}"),
        ("crush", ".config/crush/crushrc", "#!/bin/bash\nmcp add sea --command x\n"),
        ("opencode", ".config/opencode/opencode.json", "{\n  \"mcp\": { \"sea\": { \"type\": \"local\", \"command\": [\"x\"] } }\n}"),
    ])
    func everyAgentConnectsAndDisconnects(id: String, file: String, text: String) async throws {
        try put(file, text)
        try await connect(id)
        let new = try get(file)
        #expect(new.contains("mcp") && new != text && new.contains("sea") == text.contains("sea"))
        try await connect(id, to: Self.moved)
        #expect(try !get(file).contains("It's"), "it follows Tern to a new place")
        try await connect(id, false)
        let back = try get(file)
        // Where the list of servers was missing, an empty one is left behind.
        if ["vscode", "zed", "amp"].contains(id) { #expect(!back.contains("tern")) } else { #expect(back == text) }
    }

    @Test(arguments: ["kiro", "qwen", "codex", "lmstudio", "opencode"])
    func settingsThatDoNotExistYetAreMade(id: String) async throws { try await connect(id) }

    @Test(arguments: [
        ("codex", ".codex/config.toml", "mcp_servers = { sea = { command = \"x\" } }\n"),
        ("codex", ".codex/config.toml", "[mcp_servers]\ntern = { command = \"/usr/bin/bird\" }\n"),
        ("goose", ".config/goose/config.yaml", "extensions: { a: 1 }\n"), ("kiro", ".kiro/settings/mcp.json", "{ oops"),
        ("cursor", ".cursor/mcp.json", #"{"mcpServers":{"tern":{"command":"/usr/bin/bird"}}}"#),
    ])
    func otherServersAndOddFilesAreLeftAlone(id: String, file: String, text: String) async throws {
        try put(file, text)
        await #expect(throws: (any Error).self) { try await connect(id) }
        if id == "cursor" { await #expect(throws: Agent.Trouble.self) { try await connect(id, false) } }
        #expect(try get(file) == text)
    }

    @Test func codexKeepsWhatTheUserAllowed() async throws {
        let file = ".codex/config.toml"
        try put(
            file,
            "[mcp_servers.tern]\ncommand = \"/old/Tern\"\nargs = [\n  \"mcp\",\n]\n\n[mcp_servers.tern.tools.execute]\napproval_mode = \"approve\"\n\n[z]\na = 1\n"
        )
        try await connect("codex")
        #expect(try get(file).contains("tools.execute]\napproval_mode"))
        #expect(try !get(file).contains("/old/"))
        try await connect("codex", false)
        #expect(try get(file).trimmingCharacters(in: .newlines) == "[z]\na = 1", "until the entry goes")
    }

    @Test func privateFilesStayPrivateAndLinksStayLinks() async throws {
        let files = FileManager.default, link = ".kiro/settings/mcp.json"
        try put("real/mcp.json", "{}")
        try files.setAttributes([.posixPermissions: 0o640], ofItemAtPath: home.file("real/mcp.json").path)
        try files.createDirectory(at: home.file(".kiro/settings"), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: home.file(link), withDestinationURL: home.file("real/mcp.json"))
        try await connect("kiro")
        #expect(try files.attributesOfItem(atPath: home.file(link).path)[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect(try get("real/mcp.json").contains("tern"))
        #expect(try files.attributesOfItem(atPath: home.file("real/mcp.json").path)[.posixPermissions] as? Int == 0o640)
        #expect(try files.contentsOfDirectory(atPath: home.file("real").path).count == 1)
    }

    @Test func installedAgentsAreListed() async throws {
        try put(".cursor/mcp.json", Self.servers)
        #expect(Agent.list(in: home.url, for: Self.app).first { $0.id == "cursor" }?.state == .off)
        try await connect("cursor")
        #expect(Agent.list(in: home.url, for: Self.app).first { $0.id == "cursor" }?.state == .on)
        #expect(Agent.list(in: home.url, for: Self.moved).first { $0.id == "cursor" }?.state == .old)
    }
}
