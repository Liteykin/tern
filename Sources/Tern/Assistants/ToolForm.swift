import Foundation
import TernCore

extension MCPClient.Tool {
    /// The form for this tool. JSON objects have no order, so what is needed comes first and the rest goes by name.
    var fields: [ToolField] {
        guard let all = schema.properties.object else { return [] }
        let needed = schema.required.array?.compactMap(\.string).filter { all[$0] != nil } ?? []
        return (needed + all.keys.filter { !needed.contains($0) }.sorted()).map { ToolField($0, all[$0] ?? .null, isNeeded: needed.contains($0)) }
    }
}

/// One thing a tool wants to know.
struct ToolField: Identifiable {
    enum Kind: Equatable {
        case text, long, number, whole, flag
        case choice([String])
        case json
    }

    let name: String
    let title: String
    let hint: String
    let kind: Kind
    let isNeeded: Bool
    /// What the form begins with.
    let start: String
    var id: String { name }

    init(_ name: String, _ schema: JSON, isNeeded: Bool) {
        self.name = name
        self.isNeeded = isNeeded
        title = schema.title.string ?? name.replacing(/([a-z])([A-Z])/) { "\($0.1) \($0.2)" }.replacing("_", with: " ").capitalized
        hint = schema["description"].string ?? ""
        start = schema.default.string ?? (schema.default.isNull ? "" : schema.default.description)
        kind =
            switch (schema.enum.array?.compactMap(\.string), schema.type.string) {
            case (let choices?, _): .choice(choices)
            case (nil, "string"): ["body", "content", "text", "message", "code", "description"].contains(name.lowercased()) ? .long : .text
            case (nil, "number"): .number
            case (nil, "integer"): .whole
            case (nil, "boolean"): .flag
            default: .json
            }
    }

    /// What was typed, as the tool wants it. Throws when it does not fit.
    func value(_ typed: String) throws -> JSON? {
        let text = kind == .long || kind == .text ? typed : typed.trimmingCharacters(in: .whitespaces)
        if text.isEmpty {
            if isNeeded, kind != .flag { throw Oops("\(title) is missing.") }
            return isNeeded ? false : nil
        }
        switch kind {
        case .text, .long, .choice: return .string(text)
        case .flag: return .bool(text == "true")
        case .whole: if let n = Int(text) { return .int(n) } else { throw Oops("\(title) must be a whole number.") }
        case .number: if let n = Double(text) { return .double(n) } else { throw Oops("\(title) must be a number.") }
        case .json: if let value = try? JSON(parsing: text) { return value } else { throw Oops("\(title) must be JSON.") }
        }
    }
}
