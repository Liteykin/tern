import Foundation

/// Uses the tools of another MCP server: a program on this Mac, or an address on the web.
package actor MCPClient {
    package struct Tool: Sendable, Hashable {
        package var name: String
        package var title: String
        package var about: String
        package var schema: JSON
        package var readsOnly: Bool

        package init(name: String, title: String, about: String, schema: JSON, readsOnly: Bool) {
            (self.name, self.title, self.about, self.schema, self.readsOnly) = (name, title, about, schema, readsOnly)
        }
    }

    package struct Outcome: Sendable, Equatable {
        package var text = ""
        package var pictures: [Data] = []
        package var failed = false

        package init(text: String = "", pictures: [Data] = [], failed: Bool = false) { (self.text, self.pictures, self.failed) = (text, pictures, failed) }
    }

    /// An answer that says no.
    package struct Refusal: LocalizedError {
        package var text: String
        var code = 0
        var status = 0
        var data: JSON = .null

        fileprivate var wantsToken: Bool { status == 401 || status == 403 }
        package var errorDescription: String? {
            wantsToken ? "The server wants an access token, or a different one. Servers with a sign-in page are not supported yet." : text
        }
        static let late = Refusal(text: "The server did not answer in time.")
        static let stopped = Refusal(text: "The server stopped before it answered.")
    }

    /// What has been agreed with the server.
    private struct Terms: Sendable {
        var version = MCP.modern
        var session: String?
        var program: ServerProgram?
        var isModern: Bool { version == MCP.modern }
    }

    private static let patience = Duration.seconds(90)
    private static let largest = 32 << 20
    private static let web: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()

    private let place: String
    private let token: String
    private var agreement: Task<Terms, any Error>?
    /// Apart from the agreement, so that it can be ended while that is still being reached.
    private var program: ServerProgram?
    private var count = 0

    package init(_ place: String, token: String = "") {
        self.place = place
        self.token = token
    }

    deinit { program?.child.stop() }

    /// Ends the server's program. Calls still waiting for it fail.
    package func close() {
        program?.child.stop()
        program = nil
        agreement = nil
    }

    // MARK: Tools

    package func tools() async throws -> [Tool] {
        var all: [Tool] = [], next: JSON = .null
        repeat {
            let page = try await ask("tools/list", next.isNull ? [:] : ["cursor": next])
            for tool in page.tools.array ?? [] {
                guard let name = tool.name.string else { continue }
                let hints = tool.annotations
                all.append(
                    Tool(
                        name: name, title: tool.title.string ?? hints.title.string ?? Self.capitalized(name), about: tool["description"].string ?? "",
                        schema: tool.inputSchema.object == nil ? [:] : tool.inputSchema, readsOnly: hints.readOnlyHint == true))
            }
            next = page.nextCursor
        } while !next.isNull && all.count < 1000
        return all
    }

    package func call(_ tool: Tool, _ arguments: JSON) async throws -> Outcome {
        // A server may ask for some values as headers too, so that it can pass a request on without reading it.
        var headers = ["Mcp-Name": Self.header(tool.name)]
        for (name, field) in tool.schema.properties.object ?? [:] {
            guard let header = field["x-mcp-header"].string, let value = arguments.object?[name] else { continue }
            headers["Mcp-Param-\(header)"] = Self.header(value.string ?? value.description)
        }
        let result = try await ask("tools/call", ["name": .string(tool.name), "arguments": arguments], headers)
        if result.resultType == "input_required" { throw Refusal(text: "This tool asks for more in a way Tern does not support yet.") }

        let content = result.content.array ?? []
        let lines = content.compactMap { $0.text.string ?? $0.resource.text.string ?? $0.uri.string ?? $0.resource.uri.string }
        var outcome = Outcome(text: lines.joined(separator: "\n"), failed: result.isError == true)
        outcome.pictures = content.filter { $0.type == "image" }.compactMap { $0.data.string.flatMap { Data(base64Encoded: $0) } }
        if outcome.text.isEmpty, !result.structuredContent.isNull { outcome.text = result.structuredContent.pretty() }
        return outcome
    }

    private static func capitalized(_ name: String) -> String {
        name.split { $0 == "_" || $0 == " " }.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// Header values are plain text. Anything else is wrapped the way the protocol says.
    private static func header(_ value: String) -> String {
        let isPlain =
            !value.isEmpty && value.utf8.allSatisfy { (32..<127).contains($0) } && value.first != " " && value.last != " " && !value.hasPrefix("=?base64?")
        return isPlain ? value : "=?base64?\(Data(value.utf8).base64EncodedString())?="
    }

    // MARK: Agreeing on a revision

    private func ask(_ method: String, _ params: JSON, _ headers: [String: String] = [:]) async throws -> JSON {
        try await send(terms(), method, params, headers).result
    }

    private func terms() async throws -> Terms {
        if let program, await program.hasEnded { close() }
        // Calls that come at the same time share one agreement.
        let agreement = agreement ?? Task { try await agree() }
        self.agreement = agreement
        do { return try await agreement.value } catch {
            if self.agreement == agreement { close() }
            throw error
        }
    }

    /// Finds out which revision the server speaks. Older ones want a handshake first.
    private func agree() async throws -> Terms {
        let isRemote = ["http://", "https://"].contains { place.hasPrefix($0) }
        if !isRemote { program = try ServerProgram(place) }
        var terms = Terms(program: program)
        do {
            let result = try await send(terms, "server/discover", [:], patience: .seconds(isRemote ? 30 : 8)).result
            if result.supportedVersions.array?.contains(.string(MCP.modern)) != false { return terms }
        } catch let refusal as Refusal {
            if refusal.wantsToken { throw refusal }
            let isTooNew = refusal.data.supported.array?.contains { ($0.string ?? "~") < MCP.modern } != true
            if refusal.code == MCP.Code.unsupportedVersion, isTooNew { throw Refusal(text: "The server speaks no version of MCP that Tern knows.") }
        }
        if let program = terms.program, await program.hasEnded { throw await program.lastWords }

        terms.version = MCP.legacy[0]
        let hello = try await send(terms, "initialize", ["protocolVersion": .string(terms.version), "capabilities": [:], "clientInfo": Self.me])
        terms.session = hello.session
        terms.version = hello.result.protocolVersion.string ?? terms.version
        let ready: JSON = ["jsonrpc": "2.0", "method": "notifications/initialized"]
        if let program = terms.program { try await program.tell(ready) } else { _ = try await post(ready, terms, patience: Self.patience) }
        return terms
    }

    private static var me: JSON { ["name": "Tern", "version": .string(MCP.version)] }

    // MARK: Sending

    /// Sends one request and waits for its answer. Also gives the session that a web server opened with it.
    private func send(
        _ terms: Terms, _ method: String, _ params: JSON, _ headers: [String: String] = [:], patience: Duration = patience
    ) async throws -> (result: JSON, session: String?) {
        count += 1
        var params = params
        if terms.isModern { params._meta = [MCP.versionKey: .string(MCP.modern), MCP.clientKey: Self.me, MCP.abilitiesKey: [:]] }
        let message: JSON = ["jsonrpc": "2.0", "id": .int(count), "method": .string(method), "params": params]
        let (reply, session) =
            if let program = terms.program { (try await program.ask(message, patience), String?.none) } else {
                try await post(message, terms, terms.isModern ? headers.merging(["Mcp-Method": method]) { $1 } : [:], patience: patience)
            }
        if reply.error.object != nil {
            throw Refusal(text: reply.error.message.string ?? "The server refused.", code: reply.error.code.int ?? 0, data: reply.error.data)
        }
        return (reply.result, session)
    }

    private func post(_ message: JSON, _ terms: Terms, _ headers: [String: String] = [:], patience: Duration) async throws -> (reply: JSON, session: String?) {
        guard let url = URL(string: place) else { throw Refusal(text: "That is not a web address.") }
        // The clock starts anew with everything that arrives.
        var request = URLRequest(url: url, timeoutInterval: TimeInterval(patience.components.seconds))
        request.httpMethod = "POST"
        request.httpBody = message.encoded
        request.allHTTPHeaderFields = headers
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if message.method != "initialize" { request.setValue(terms.version, forHTTPHeaderField: "MCP-Protocol-Version") }
        request.setValue(terms.session, forHTTPHeaderField: "Mcp-Session-Id")
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }

        let (body, response) = try await Self.web.bytes(for: request)
        // Whatever is still to come after the answer is not waited for.
        defer { body.task.cancel() }
        let head = response as? HTTPURLResponse, status = head?.statusCode ?? 0, session = head?.value(forHTTPHeaderField: "Mcp-Session-Id")
        let id = message.id
        if id.isNull { return (.null, session) }

        let isStream = head?.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("text/event-stream") == true
        var held = Data(), event = Data(), size = 0
        func ours(_ data: Data) -> JSON? { (try? JSON(parsing: data)).flatMap { $0.id == id && $0.method.isNull ? $0 : nil } }
        for try await byte in body {
            size += 1
            if size > Self.largest { throw Refusal(text: "The answer is too large.") }
            guard isStream, byte == 10 else {
                held.append(byte)
                continue
            }
            // Notices may come first. The answer is the event with our number.
            if held.last == 13 { held.removeLast() }
            if held.starts(with: Data("data:".utf8)) {
                event += held.dropFirst(5)
            } else if held.isEmpty {
                if let reply = ours(event) { return (reply, session) }
                event = Data()
            }
            held = Data()
        }
        if isStream {
            guard let reply = ours(event) else { throw Refusal.stopped }
            return (reply, session)
        }
        guard status != 401, let reply = try? JSON(parsing: held), reply.object?["result"] != nil || reply.error.object != nil else {
            throw Refusal(text: "The server answered with an error (\(status)).", status: status)
        }
        return (reply, session)
    }
}

/// How the app keeps the tools of a server. The schema is a file within the file.
extension MCPClient.Tool: Codable {
    private enum CodingKeys: CodingKey { case name, title, about, schema, readsOnly }

    package init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try c.decode(String.self, forKey: .name), title: try c.decode(String.self, forKey: .title), about: try c.decode(String.self, forKey: .about),
            schema: try JSON(parsing: c.decode(Data.self, forKey: .schema)), readsOnly: try c.decode(Bool.self, forKey: .readsOnly))
    }

    package func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(title, forKey: .title)
        try c.encode(about, forKey: .about)
        try c.encode(schema.encoded, forKey: .schema)
        try c.encode(readsOnly, forKey: .readsOnly)
    }
}

/// A server that runs as a program on this Mac.
private actor ServerProgram {
    /// A program nobody has used for this long is ended, and started again when it is next needed.
    private static let longestRest = Duration.seconds(300)

    nonisolated let child: Child
    private var waiting: [JSON: CheckedContinuation<JSON, any Error>] = [:]
    /// The end of what it wrote about its troubles.
    private var said = ""
    private(set) var hasEnded = false
    private var resting: Task<Void, any Error>?

    init(_ command: String) throws {
        // A login shell, so that commands are found where they are in Terminal.
        child = try Child(URL(filePath: "/bin/zsh"), ["-lc", "exec \(command)"], in: .homeDirectory)
        Task { await listen() }
        Task { await hearErrors() }
    }

    func ask(_ message: JSON, _ patience: Duration) async throws -> JSON {
        resting?.cancel()
        let id = message.id
        let impatience = Task {
            try await Task.sleep(for: patience)
            waiting.removeValue(forKey: id)?.resume(throwing: MCPClient.Refusal.late)
        }
        defer {
            impatience.cancel()
            rest()
        }
        if hasEnded { throw await lastWords }
        return try await withCheckedThrowingContinuation { reply in
            waiting[id] = reply
            Task { await child.input.write(message.line) }
        }
    }

    func tell(_ message: JSON) async throws {
        if await !child.input.write(message.line) { throw await lastWords }
    }

    var lastWords: MCPClient.Refusal {
        get async {
            // Its complaint may still be on the way.
            try? await Task.sleep(for: .milliseconds(50))
            let last = said.split(whereSeparator: \.isNewline).last { !$0.allSatisfy(\.isWhitespace) }
            return .init(text: "The server’s program ended." + (last.map { " It said: \($0)" } ?? ""))
        }
    }

    private func listen() async {
        var reader = Reader(child.output)
        while let line = await reader.line() {
            guard let message = try? JSON(parsing: line) else { continue }
            guard let method = message.method.string else {
                waiting.removeValue(forKey: message.id)?.resume(returning: message)
                continue
            }
            // Older servers may ask things back. Tern only says that it is there.
            guard !message.id.isNull else { continue }
            let reply: JSON =
                method == "ping" ? ["jsonrpc": "2.0", "id": message.id, "result": [:]] : MCP.failure(message.id, MCP.Code.unknownMethod, "Not supported")
            await child.input.write(reply.line)
        }
        // It has closed its side, so it is over.
        hasEnded = true
        child.input.close()
        let refusal = await lastWords
        for reply in waiting.values { reply.resume(throwing: refusal) }
        waiting = [:]
        try? await Task.sleep(for: .seconds(2))
        child.kill()
    }

    private func hearErrors() async {
        guard let errors = child.errors else { return }
        var reader = Reader(errors)
        while let line = await reader.line() { said = String((said + String(decoding: line, as: UTF8.self) + "\n").suffix(400)) }
    }

    private func rest() {
        resting?.cancel()
        resting = Task {
            try await Task.sleep(for: Self.longestRest, tolerance: .seconds(30))
            if waiting.isEmpty { child.stop() }
        }
    }
}
