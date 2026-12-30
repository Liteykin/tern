import Foundation
import TernCore

struct Server: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var name: String
    /// A web address, or a command that starts the server on this Mac.
    var place: String
    var tools: [MCPClient.Tool] = []
}

/// Other MCP servers whose tools the user can run from the command bar. Nothing runs until one is used.
@Observable final class Servers {
    static let shared = Servers()

    private(set) var all: [Server] = Core.defaults.data(forKey: "servers").flatMap { try? JSONDecoder().decode([Server].self, from: $0) } ?? [] {
        didSet { Core.defaults.set(try? JSONEncoder().encode(all), forKey: "servers") }
    }
    private(set) var trouble: [String: String] = [:]
    /// A server's program ends when its client goes.
    @ObservationIgnored private var clients: [String: MCPClient] = [:]

    /// Connects before keeping it, so that a wrong address or command is noticed at once.
    func add(name: String, place: String, token: String) async throws {
        var server = Server(name: name, place: place.trimmingCharacters(in: .whitespaces))
        if let url = URL(string: server.place), url.scheme == "http", !["localhost", "127.0.0.1"].contains(url.host()) {
            throw Oops("Use an https address. Plain http is only safe on this Mac.")
        }
        let client = MCPClient(server.place, token: token)
        server.tools = try await client.tools()
        if !token.isEmpty { ServerToken.set(token, for: server.id) }
        clients[server.id] = client
        all.append(server)
    }

    func remove(_ server: Server) {
        clients[server.id] = nil
        ServerToken.set(nil, for: server.id)
        all.removeAll { $0.id == server.id }
    }

    func refresh(_ server: Server) async {
        do {
            let tools = try await client(for: server).tools()
            trouble[server.id] = nil
            if let n = all.firstIndex(where: { $0.id == server.id }), all[n].tools != tools { all[n].tools = tools }
        } catch { trouble[server.id] = error.localizedDescription }
    }

    func run(_ tool: MCPClient.Tool, of server: Server, _ arguments: JSON) async throws -> MCPClient.Outcome {
        do { return try await client(for: server).call(tool, arguments) } catch {
            clients[server.id] = nil
            throw error
        }
    }

    func quit() { clients = [:] }

    private func client(for server: Server) -> MCPClient {
        if let client = clients[server.id] { return client }
        let client = MCPClient(server.place, token: ServerToken.get(server.id) ?? "")
        clients[server.id] = client
        return client
    }
}

// MARK: The command bar

extension Servers {
    /// The tools that match every word typed.
    func suggest(_ text: String) -> [Suggestion] {
        let words = text.lowercased().split(separator: " ")
        guard !all.isEmpty, text.count > 1, !words.isEmpty else { return [] }
        func fits(_ text: String) -> Bool {
            let whole = text.lowercased().split { !$0.isLetter && !$0.isNumber }
            return words.allSatisfy { word in whole.contains { $0.hasPrefix(word) } }
        }
        let found = all.flatMap { server in server.tools.filter { fits("\($0.title) \($0.name) \(server.name)") }.map { (server, $0) } }
        // Tools that match by their own title come before those that need the server's name.
        let ordered = found.filter { fits($0.1.title) } + found.filter { !fits($0.1.title) }
        return ordered.prefix(4).map { server, tool in Suggestion(title: tool.title, detail: server.name, action: .tool(server: server.id, name: tool.name)) }
    }

    func find(_ server: String, _ tool: String) -> (Server, MCPClient.Tool)? {
        guard let server = all.first(where: { $0.id == server }), let tool = server.tools.first(where: { $0.name == tool }) else { return nil }
        return (server, tool)
    }
}

/// Access tokens live in the Keychain.
private enum ServerToken {
    private static func query(_ id: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "Tern MCP server", kSecAttrAccount: id]
    }

    static func set(_ token: String?, for id: String) {
        SecItemDelete(query(id) as CFDictionary)
        if let token { SecItemAdd(query(id).merging([kSecValueData: Data(token.utf8)]) { $1 } as CFDictionary, nil) }
    }

    static func get(_ id: String) -> String? {
        var found: CFTypeRef?
        SecItemCopyMatching(query(id).merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        return (found as? Data).map { String(decoding: $0, as: UTF8.self) }
    }
}
