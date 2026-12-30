import Foundation
import TernCore

/// A small MCP server, either as the newest protocol has it or as older ones do.
package struct StandInServer: Sendable {
    package enum Era: String, Sendable, CaseIterable { case new, old }
    package static let newest = "2026-07-28"
    private static let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="

    package let era: Era
    package init(_ era: Era) { self.era = era }

    private static let tools: [JSON] = [
        [
            "name": "add_task", "title": "Add Task", "description": "Adds a task to the list.",
            "inputSchema": [
                "type": "object", "required": ["title"],
                "properties": [
                    "title": ["type": "string", "description": "What to do", "x-mcp-header": "Title"], "url": ["type": "string"],
                    "urgent": ["type": "boolean", "x-mcp-header": "Urgent"],
                    "hours": ["type": "integer", "default": 2], "size": ["type": "string", "enum": ["small", "large"]], "tags": ["type": "array"],
                ],
            ],
        ],
        ["name": "list_tasks", "description": "Shows the list.", "annotations": ["readOnlyHint": true], "inputSchema": ["type": "object"]],
        ["name": "fail", "inputSchema": ["type": "object"]],
    ]

    /// The reply to one message, or `nil` for notices.
    package func answer(_ message: JSON) -> JSON? {
        guard let id = message.object?["id"] else { return nil }
        let params = message.params, version = params._meta["io.modelcontextprotocol/protocolVersion"]
        func refuse(_ code: Int, _ text: String, _ data: JSON = [:]) -> JSON {
            ["jsonrpc": "2.0", "id": id, "error": ["code": .int(code), "message": .string(text), "data": data]]
        }
        func text(_ text: String) -> JSON { ["type": "text", "text": .string(text)] }
        if era == .new, version != .string(Self.newest) {
            return refuse(-32022, "Unsupported protocol version", ["supported": [.string(Self.newest)], "requested": version])
        }

        var result: JSON
        switch (message.method.string, era) {
        case ("server/discover", .new): result = ["supportedVersions": [.string(Self.newest)], "capabilities": ["tools": [:]]]
        case ("initialize", .old): result = ["protocolVersion": "2025-06-18", "capabilities": ["tools": [:]], "serverInfo": ["name": "old"]]
        // Two pages, so that both get read.
        case ("tools/list", _):
            result =
                params.cursor.isNull ? ["tools": .array(Array(Self.tools.prefix(2))), "nextCursor": "more"] : ["tools": .array(Array(Self.tools.dropFirst(2)))]
        case ("tools/call", _):
            switch params.name.string {
            case "add_task":
                result = ["content": [text("Added \(params.arguments)"), ["type": "image", "data": .string(Self.pixel), "mimeType": "image/png"]]]
            case "list_tasks": result = ["content": [], "structuredContent": ["tasks": ["Paint"]]]
            default: result = ["content": [text("The list is full.")], "isError": true]
            }
        default: return refuse(-32601, "Unknown method")
        }
        if era == .new { result.resultType = "complete" }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    /// Speaks over standard input and output until the other side closes them.
    package func serve() async {
        let output = Channel(.standardOutput)
        var input = Reader(Channel(.standardInput)), isReady = false
        var early: [JSON] = []
        func next() async -> JSON? { await input.line().map { try! JSON(parsing: $0) } }
        while let message = early.isEmpty ? await next() : early.removeFirst() {
            isReady = isReady || message.method == "notifications/initialized"
            if era == .old, message.method == "tools/list" {
                precondition(isReady, "tools were asked for too early")
                // Older servers may ask things back, and wait for the reply.
                await output.write(Data(#"{"jsonrpc":"2.0","id":"back","method":"ping"}"#.utf8) + [10])
                while let reply = await next(), reply.id != "back" { early.append(reply) }
            }
            if let reply = answer(message) { await output.write(reply.encoded + [10]) }
        }
    }
}
