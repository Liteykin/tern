import Foundation

/// An agent on this Mac that can be connected to Tern, by one entry in its own settings.
package struct Agent: Identifiable, Sendable, Hashable {
    package enum State: String, Sendable {
        case on, off
        /// Set to a Tern that has moved since.
        case old
        /// A different server has the name.
        case other
    }
    package struct Trouble: LocalizedError {
        package let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    package let id: String
    package let name: String
    package let state: State
    /// Its settings file.
    package let file: String

    /// Those that are installed.
    package static func list(in home: URL = .homeDirectory, for program: String = program) -> [Agent] {
        Known.all.filter { $0.signs.contains { $0.isThere(home) } }.map {
            Agent(id: $0.id, name: $0.name, state: $0.state(home, program), file: "~/\($0.file(home))")
        }
    }

    /// Connects one agent to a program, or takes the entry out again.
    package static func connect(_ id: String, _ on: Bool, in home: URL = .homeDirectory, to program: String = program) async throws {
        guard let agent = Known.all.first(where: { $0.id == id }) else { throw Trouble("Tern does not know that agent.") }
        switch agent.state(home, program) {
        case .other: throw Trouble("\(agent.name) already has another server called “\(Known.entry)”, which Tern leaves alone.")
        case .on where on, .off where !on: return
        case .old where on && agent.way == .claude: try await agent.change(home, program, false)
        default: break
        }
        try await agent.change(home, program, on)
        guard agent.state(home, program) == (on ? .on : .off) else { throw Trouble("\(agent.name) did not take the change.") }
    }

    /// Where Tern itself is.
    package static let program = Bundle.main.executablePath ?? ""
}

// MARK: How each agent is set up

private struct Known: Sendable {
    static let entry = "tern"

    /// Shows that an agent is installed.
    enum Sign {
        case command(String)
        case app(String)
        case file(String)

        func isThere(_ home: URL) -> Bool {
            switch self {
            case .command(let name): Known.command(name, home) != nil
            case .app(let name): [URL.applicationDirectory, home.appending(path: "Applications")].contains { $0.appending(path: "\(name).app").exists }
            case .file(let path): home.appending(path: path).exists
            }
        }
    }

    enum Way: Equatable {
        /// JSON, with the name of the list of servers, and what an entry says besides the command.
        case json(String, JSON = [:])
        case openCode, toml, goose, crush
        /// Claude Code rewrites its settings all the time, so it is asked to make the change itself.
        case claude

        static let servers = json("mcpServers")
    }

    let id: String
    let name: String
    /// Any of these means that it is installed.
    let signs: [Sign]
    /// Its settings. The first that exists is used, or else the first.
    let files: [String]
    let way: Way

    init(_ id: String, _ name: String, _ signs: [Sign], _ files: [String], _ way: Way) {
        (self.id, self.name, self.signs, self.files, self.way) = (id, name, signs, files, way)
    }

    static let all = [
        Known("claude-code", "Claude Code", [.command("claude"), .file(".claude.json")], [".claude.json"], .claude),
        Known("codex", "Codex", [.command("codex"), .file(".codex"), .app("Codex")], [".codex/config.toml"], .toml),
        Known(
            "opencode", "OpenCode", [.command("opencode"), .file(".config/opencode")], [".config/opencode/opencode.jsonc", ".config/opencode/opencode.json"],
            .openCode),
        Known("claude", "Claude app", [.app("Claude")], ["Library/Application Support/Claude/claude_desktop_config.json"], .servers),
        Known("cursor", "Cursor", [.app("Cursor"), .command("cursor-agent"), .file(".cursor")], [".cursor/mcp.json"], .servers),
        Known(
            "vscode", "VS Code", [.app("Visual Studio Code"), .file("Library/Application Support/Code/User")],
            ["Library/Application Support/Code/User/mcp.json"], .json("servers", ["type": "stdio"])),
        Known(
            "copilot", "GitHub Copilot CLI", [.command("copilot"), .file(".copilot")], [".copilot/mcp-config.json"],
            .json("mcpServers", ["type": "local", "tools": ["*"]])),
        Known("gemini", "Gemini CLI", [.command("gemini"), .file(".gemini/settings.json")], [".gemini/settings.json"], .servers),
        Known(
            "antigravity", "Antigravity", [.app("Antigravity"), .file(".gemini/antigravity")],
            [".gemini/config/mcp_config.json", ".gemini/antigravity/mcp_config.json"], .servers),
        Known("zed", "Zed", [.app("Zed"), .file(".config/zed")], [".config/zed/settings.json"], .json("context_servers", ["env": [:]])),
        Known("windsurf", "Windsurf", [.app("Windsurf"), .file(".codeium/windsurf")], [".codeium/windsurf/mcp_config.json"], .servers),
        Known("amp", "Amp", [.command("amp"), .file(".config/amp")], [".config/amp/settings.json"], .json("amp.mcpServers")),
        Known("droid", "Factory Droid", [.command("droid"), .file(".factory")], [".factory/mcp.json"], .json("mcpServers", ["type": "stdio"])),
        Known("goose", "Goose", [.command("goose"), .app("Goose"), .file(".config/goose")], [".config/goose/config.yaml"], .goose),
        Known("crush", "Crush", [.command("crush"), .file(".config/crush")], [".config/crush/crushrc", ".config/crush/crush.json"], .crush),
        Known("kiro", "Kiro", [.app("Kiro"), .command("kiro-cli"), .file(".kiro")], [".kiro/settings/mcp.json"], .servers),
        Known("qwen", "Qwen Code", [.command("qwen"), .file(".qwen")], [".qwen/settings.json"], .servers),
        Known("cline", "Cline", [.command("cline"), .file(".cline")], [".cline/data/settings/cline_mcp_settings.json"], .servers),
        Known(
            "cline-vscode", "Cline in VS Code", [.file("Library/Application Support/Code/User/globalStorage/saoudrizwan.claude-dev")],
            ["Library/Application Support/Code/User/globalStorage/saoudrizwan.claude-dev/settings/cline_mcp_settings.json"], .servers),
        Known("auggie", "Augment", [.command("auggie"), .file(".augment")], [".augment/settings.json"], .servers),
        Known("lmstudio", "LM Studio", [.app("LM Studio"), .file(".lmstudio")], [".lmstudio/mcp.json"], .servers),
    ]

    private static let folders = [
        ".local/bin", "/opt/homebrew/bin", "/usr/local/bin", ".bun/bin", ".npm-global/bin", ".volta/bin", ".cargo/bin", ".claude/local", ".opencode/bin",
        "go/bin",
    ]
    static func command(_ name: String, _ home: URL) -> URL? {
        folders.map { ($0.hasPrefix("/") ? URL(filePath: $0) : home.appending(path: $0)).appending(path: name) }.first(where: \.exists)
    }

    func file(_ home: URL) -> String { files.first { home.appending(path: $0).exists } ?? files[0] }
}

extension URL {
    fileprivate var exists: Bool { FileManager.default.fileExists(atPath: path) }
}

// MARK: Reading and changing settings

extension Known {
    func state(_ home: URL, _ program: String) -> Agent.State {
        let file = file(home)
        switch command(in: (try? String(contentsOf: home.appending(path: file), encoding: .utf8)) ?? "", isJSON: !file.hasSuffix("rc")) {
        case nil: return .off
        case program: return .on
        case let command?: return ["/Tern", "/tern-mcp"].contains { command.hasSuffix($0) } ? .old : .other
        }
    }

    /// The program that Tern's entry in these settings starts.
    private func command(in text: String, isJSON: Bool) -> String? {
        func json(_ path: String...) -> String? { (try? JSONFile(text))?[path].map { $0.command.string ?? $0.command[0].string ?? "" } }
        return switch way {
        case .json(let list, _): json(list, Self.entry)
        case .claude: json("mcpServers", Self.entry)
        case .openCode: json("mcp", "servers", Self.entry) ?? json("mcp", Self.entry)
        case .toml: LineFile(text).tomlCommand(Self.entry)
        case .goose: LineFile(text).yamlCommand(Self.entry, in: "extensions", key: "cmd")
        case .crush: isJSON ? json("mcp", Self.entry) : LineFile(text).crushCommand
        }
    }

    func change(_ home: URL, _ program: String, _ on: Bool) async throws {
        if way == .claude { return try await askClaude(home, program, on) }
        let file = file(home), url = home.appending(path: file)
        var old = ""
        do { old = try String(contentsOf: url, encoding: .utf8) } catch CocoaError.fileReadNoSuchFile {} catch {
            throw Agent.Trouble("~/\(file) could not be read: \(error.localizedDescription)")
        }
        let new = try await changed(old, isJSON: !file.hasSuffix("rc"), home, program, on)
        do { try Self.replace(url, old, with: new) } catch { throw Agent.Trouble("~/\(file) could not be changed: \(error.localizedDescription)") }
    }

    private func changed(_ text: String, isJSON: Bool, _ home: URL, _ program: String, _ on: Bool) async throws -> String {
        func json(_ path: String..., extra: JSON = [:]) throws -> String {
            let plain: JSON = ["command": .string(program), "args": ["mcp"]], file = try JSONFile(text)
            return on ? try file.setting(path, to: .object(plain.object!.merging(extra.object!) { $1 })) : try file.removing(path)
        }
        var lines = LineFile(text)
        switch way {
        case .json(let list, let extra): return try json(list, Self.entry, extra: extra)
        case .openCode:
            let file = try JSONFile(text)
            guard on else { return try JSONFile(file.removing(["mcp", "servers", Self.entry])).removing(["mcp", Self.entry]) }
            // Version 2 passes over an entry that says more than it expects.
            let path = await wantsServersDeeper(file, home) ? ["mcp", "servers", Self.entry] : ["mcp", Self.entry]
            return try file.setting(path, to: ["type": "local", "command": [.string(program), "mcp"]])
        case .toml: if on { try lines.setTOML(Self.entry, command: program, ["mcp"]) } else { lines.removeTOML(Self.entry) }
        case .goose where !on: lines.removeYAML(Self.entry, in: "extensions")
        case .goose:
            guard !lines.lines.isEmpty else { throw Agent.Trouble("Goose has no settings yet. Set it up first, then try again.") }
            let body = ["enabled: true", "name: \(Self.entry)", "type: stdio", "cmd: \(JSON.string(program))", "args:", "- mcp", "envs: {}", "timeout: 300"]
            try lines.setYAML(Self.entry, in: "extensions", body)
        case .crush where isJSON: return try json("mcp", Self.entry, extra: ["type": "stdio"])
        case .crush: lines.setCrush(command: on ? program : nil)
        case .claude: break
        }
        return lines.text
    }

    /// Whether OpenCode wants its servers one level deeper, as it does since version 2.
    private func wantsServersDeeper(_ file: JSONFile, _ home: URL) async -> Bool {
        let list = file[["mcp"]] ?? .null
        if list.servers.object != nil { return true }
        if list.object?.values.contains(where: { $0.type.string != nil }) == true { return false }
        guard let command = Self.command("opencode", home), let said = try? await Child.run(command, ["--version"]).output else { return true }
        return Int(said.drop { !$0.isNumber }.prefix { $0.isNumber }).map { $0 >= 2 } ?? true
    }

    private func askClaude(_ home: URL, _ program: String, _ on: Bool) async throws {
        guard let claude = Self.command("claude", home) ?? Self.command("claude", .homeDirectory) else {
            throw Agent.Trouble("The `claude` command was not found. Copy the command below and run it in Terminal instead.")
        }
        let arguments = on ? ["mcp", "add", "--scope", "user", Self.entry, "--", program, "mcp"] : ["mcp", "remove", "--scope", "user", Self.entry]
        let said = try await Child.run(claude, arguments, in: home, environment: ["HOME": home.path])
        if said.code != 0 {
            throw Agent.Trouble("Claude Code said: \((said.errors.isEmpty ? said.output : said.errors).trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    /// Replaces a file in one step, unless it changed in the meantime. A link to it stays a link.
    private static func replace(_ url: URL, _ old: String, with new: String) throws {
        if old == new { return }
        let real = url.resolvingSymlinksInPath(), folder = real.deletingLastPathComponent(), files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let mode = try? files.attributesOfItem(atPath: real.path)[.posixPermissions] as? Int
        let draft = folder.appending(path: ".tern-\(getpid())")
        defer { try? files.removeItem(at: draft) }
        guard files.createFile(atPath: draft.path, contents: Data(new.utf8), attributes: [.posixPermissions: mode ?? 0o600]) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        if ((try? String(contentsOf: real, encoding: .utf8)) ?? "") != old { throw Agent.Trouble("it was being changed by something else. Try again") }
        guard rename(draft.path, real.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
