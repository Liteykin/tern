import Foundation

/// What both sides of the Model Context Protocol need: Tern as a server, and Tern using other servers.
/// Tern speaks the stateless revision of July 2026 and the older ones that begin with a handshake.
enum MCP {
    static let modern = "2026-07-28"
    static let legacy = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    static let versionKey = "io.modelcontextprotocol/protocolVersion"
    static let clientKey = "io.modelcontextprotocol/clientInfo"
    static let abilitiesKey = "io.modelcontextprotocol/clientCapabilities"
    static let serverKey = "io.modelcontextprotocol/serverInfo"

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    enum Code {
        static let notJSON = -32700, notARequest = -32600, unknownMethod = -32601, wrongArguments = -32602, unsupportedVersion = -32022
    }

    static func text(_ text: String) -> JSON { ["type": "text", "text": .string(text)] }

    static func failure(_ id: JSON, _ code: Int, _ message: String, data: JSON? = nil) -> JSON {
        var error: JSON = ["code": .int(code), "message": .string(message)]
        if let data { error.data = data }
        return ["jsonrpc": "2.0", "id": id, "error": error]
    }
}

extension JSON {
    /// One message on a line of its own.
    var line: Data { encoded + [10] }
}
