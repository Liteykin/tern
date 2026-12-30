import Foundation

/// What Tern's program does when it is started with a command instead of as an app. `Tern mcp` lets an LLM drive the
/// running browser: it reads MCP messages from standard input, runs the scripts in them, and passes their calls on.
/// `Tern run` does the same for one script, for agents that only have a shell.
package struct CommandLineTool: Sendable {
    private enum Command: String {
        case mcp, run, functions, agents, connect, disconnect, help
        case script = "--script"
    }

    private static let help = """
        Tern is a web browser. Agents can drive the running browser through these commands:

          mcp                  Speak MCP over standard input and output. This is what an agent's settings should start.
          run <JavaScript>     Run one script and print what it returns. With - the script is read from standard input.
          functions [words]    List the functions scripts can call, as TypeScript declarations.
          agents               List the agents on this Mac, and which of them are connected to Tern.
          connect <agent>      Add Tern to an agent's settings. `disconnect <agent>` takes it out again.

        Example: run 'return (await tern.overview()).spaces.map(s => s.title)'
        The user decides in Tern's Settings, under Assistants, what agents may do.
        """

    private let command: Command
    private let rest: String

    /// `nil` if there is no command among the arguments, so that the browser should open. macOS and Xcode pass words of their own to apps.
    package init?(_ arguments: some Collection<String> = CommandLine.arguments.dropFirst()) {
        guard let first = arguments.first, let command = ["--help", "-h"].contains(first) ? .help : Command(rawValue: first) else { return nil }
        self.command = command
        rest = arguments.dropFirst().joined(separator: " ")
    }

    /// Carries out the command and ends the program.
    package func start() -> Never {
        Task { exit(await run()) }
        dispatchMain()
    }

    private func run() async -> Int32 {
        switch command {
        case .mcp: await Conversation().hold()
        case .script: await Script.runFromInput()
        case .run: return await runOnce()
        case .functions: print(BrowserFunction.lookUp(rest))
        case .agents:
            for agent in Agent.list() {
                print(
                    agent.id.padding(toLength: 14, withPad: " ", startingAt: 0)
                        + "\(agent.state.rawValue.padding(toLength: 5, withPad: " ", startingAt: 0))  \(agent.name)  (\(agent.file))")
            }
        case .connect, .disconnect:
            do { try await Agent.connect(rest, command == .connect) } catch {
                complain(error.localizedDescription)
                return 1
            }
            print(command == .connect ? "Connected. The agent finds Tern the next time it starts." : "Disconnected.")
        case .help: print(Self.help)
        }
        return 0
    }

    /// Runs a script given on the command line. Pictures are saved, and their places printed.
    private func runOnce() async -> Int32 {
        var code = rest
        if code == "-" { code = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) }
        guard !code.allSatisfy(\.isWhitespace) else {
            complain(Self.help)
            return 2
        }
        let outcome = await Script(code: code, client: "Command line").run()
        for (n, part) in outcome.content.enumerated() {
            if let text = part.text.string { outcome.failed ? complain(text) : print(text) }
            if let picture = part.data.string.flatMap({ Data(base64Encoded: $0) }) {
                let file = FileManager.default.temporaryDirectory.appending(path: "tern-\(getpid())-\(n).jpg")
                if (try? picture.write(to: file)) != nil { print("Picture: \(file.path)") }
            }
        }
        return outcome.failed ? 1 : 0
    }

    private func complain(_ text: String) { FileHandle.standardError.write(Data("\(text)\n".utf8)) }
}

// MARK: One script

/// Runs in a process of its own, which can always be ended, and which macOS ends once it has computed for too long.
private struct Script {
    /// Seconds of computing a script may use up.
    static let mostComputing = 10
    let code: String
    let client: String

    func run() async -> (content: [JSON], failed: Bool) {
        var limit = rlimit(rlim_cur: rlim_t(Self.mostComputing), rlim_max: rlim_t(Self.mostComputing))
        setrlimit(RLIMIT_CPU, &limit)
        let (pictures, camera) = AsyncStream.makeStream(of: JSON.self)
        let outcome = await ScriptEngine { [client] name, arguments in
            var value = try await Browser.ask(name, arguments, client)
            // A script has no use for the picture itself, so it goes straight to the LLM.
            if name == "screenshot", let picture = value.picture.string, var rest = value.object {
                rest["picture"] = nil
                value = .object(rest)
                camera.yield(["type": "image", "data": .string(picture), "mimeType": "image/jpeg"])
            }
            return value
        }.run(code)
        camera.finish()
        return (await pictures.reduce(into: [MCP.text(outcome.text)]) { $0.append($1) }, outcome.failed)
    }

    /// The other side of `start`.
    static func runFromInput() async {
        let job = (try? JSON(parsing: FileHandle.standardInput.readDataToEndOfFile())) ?? .null
        let outcome = await Script(code: job.code.string ?? "", client: job.client.string ?? "").run()
        await Channel(.standardOutput).write((["content": .array(outcome.content), "failed": .bool(outcome.failed)] as JSON).line)
    }

    func start() throws -> Child {
        let child = try Child(Bundle.main.executableURL!, ["--script"], hearsErrors: false)
        Task {
            await child.input.write((["code": .string(code), "client": .string(client)] as JSON).encoded)
            child.input.close()
        }
        return child
    }
}

// MARK: The running browser

private enum Browser {
    struct Trouble: LocalizedError, CustomStringConvertible {
        let description: String
        var errorDescription: String? { description }
        static let shut = Trouble(description: "Tern is not letting assistants in. Ask the user to open Tern and turn on access in Settings, under Assistants.")
        static let lost = Trouble(description: "Tern closed before it answered.")
    }

    /// Set in tests, to talk to a stand-in.
    private static let otherDoor = ProcessInfo.processInfo.environment["TERN_SOCKET"]
    private static let door = otherDoor ?? URL.applicationSupportDirectory.appending(path: "Tern/assistant.sock").path

    static func ask(_ function: String, _ arguments: JSON, _ client: String) async throws(Trouble) -> JSON {
        guard let channel = await connect() else { throw .shut }
        let request: JSON = ["name": .string(function), "args": arguments, "client": .string(client)]
        var reader = Reader(channel)
        guard await channel.write(request.line), let line = await reader.line(), let reply = try? JSON(parsing: line) else { throw .lost }
        if let error = reply.error.string { throw Trouble(description: error) }
        return reply.value
    }

    private static func connect() async -> Channel? {
        if let channel = try? Socket.connect(to: door) { return channel }
        guard await isStarting.value else { return nil }
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(100))
            if let channel = try? Socket.connect(to: door) { return channel }
        }
        return nil
    }

    /// Starts Tern in the background if it is not running. Calls that come meanwhile wait for the same start.
    private static let isStarting = Task {
        let app = Bundle.main.bundleURL
        guard otherDoor == nil, app.pathExtension == "app" else { return false }
        return (try? await Child.run(URL(filePath: "/usr/bin/open"), ["-g", app.path]).code) == 0
    }
}

// MARK: A conversation with an agent

private actor Conversation {
    private let output = Channel(.standardOutput)
    /// Scripts under way, by the number of their request.
    private var running: [JSON: Child] = [:]

    func hold() async {
        var input = Reader(Channel(.standardInput)), session = ServerSession()
        while let line = await input.line() {
            let line = String(decoding: line, as: UTF8.self)
            guard !line.allSatisfy(\.isWhitespace) else { continue }
            switch session.hear(line) {
            case .nothing: break
            case .reply(let reply): await output.write(reply.line)
            case .cancel(let id): running.removeValue(forKey: id)?.kill()
            case .execute(let script): await start(script)
            }
        }
        // The other side has gone. Scripts that are nearly done may finish, and the rest end.
        for _ in 0..<100 where !running.isEmpty { try? await Task.sleep(for: .milliseconds(20)) }
        for child in running.values { child.kill() }
    }

    private func start(_ script: ServerSession.Script) async {
        do {
            let child = try Script(code: script.code, client: script.client).start()
            running[script.id] = child
            Task { await finish(script, child) }
        } catch {
            await output.write(ServerSession.reply(to: script, [MCP.text("The script could not be started: \(error.localizedDescription)")], failed: true).line)
        }
    }

    private func finish(_ script: ServerSession.Script, _ child: Child) async {
        var reader = Reader(child.output)
        let outcome = (try? JSON(parsing: await reader.rest())) ?? .null
        // A cancelled script is no longer listed, and gets no answer.
        guard running[script.id] === child else { return }
        running[script.id] = nil
        let ended = "The script was ended. It may have computed for more than \(Script.mostComputing) seconds, or run out of memory."
        await output.write(ServerSession.reply(to: script, outcome.content.array ?? [MCP.text(ended)], failed: outcome.failed.bool ?? true).line)
    }
}
