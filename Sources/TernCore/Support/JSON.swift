import Foundation

/// Any JSON value, for messages whose shape is not known beforehand. What is missing reads as `null`.
@dynamicMemberLookup
package enum JSON: Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    package init(parsing data: Data) throws {
        self.init(bridging: try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed))
    }

    package init(parsing text: String) throws {
        try self.init(parsing: Data(text.utf8))
    }

    package init(encoding value: some Encodable) throws {
        try self.init(parsing: JSONEncoder().encode(value))
    }

    /// From what Foundation and JavaScriptCore make of JSON.
    package init(bridging value: Any?) {
        switch value {
        case let v as String: self = .string(v)
        case let v as NSNumber where CFGetTypeID(v) == CFBooleanGetTypeID(): self = .bool(v.boolValue)
        case let v as NSNumber: self = CFNumberIsFloatType(v) ? .double(v.doubleValue) : .int(v.intValue)
        case let v as [Any]: self = .array(v.map(JSON.init(bridging:)))
        case let v as [String: Any]: self = .object(v.mapValues(JSON.init(bridging:)))
        default: self = .null
        }
    }

    // MARK: Reading

    package var isNull: Bool { self == .null }
    package var bool: Bool? { if case .bool(let v) = self { v } else { nil } }
    package var string: String? { if case .string(let v) = self { v } else { nil } }
    package var array: [JSON]? { if case .array(let v) = self { v } else { nil } }
    package var object: [String: JSON]? { if case .object(let v) = self { v } else { nil } }
    package var int: Int? { if case .int(let v) = self { v } else { nil } }
    package var double: Double? {
        switch self {
        case .int(let v): Double(v)
        case .double(let v): v
        default: nil
        }
    }

    package subscript(dynamicMember key: String) -> JSON {
        get { self[key] }
        set { self[key] = newValue }
    }

    package subscript(key: String) -> JSON {
        get { object?[key] ?? .null }
        set {
            var all = object ?? [:]
            all[key] = newValue
            self = .object(all)
        }
    }

    package subscript(index: Int) -> JSON {
        guard let array, array.indices.contains(index) else { return .null }
        return array[index]
    }

    package func decode<T: Decodable>(_ type: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(type, from: encoded)
    }

    /// As Foundation and WebKit take it.
    package var bridged: Any {
        switch self {
        case .null: NSNull()
        case .bool(let v): v
        case .int(let v): v
        case .double(let v): v
        case .string(let v): v
        case .array(let v): v.map(\.bridged)
        case .object(let v): v.mapValues(\.bridged)
        }
    }

    // MARK: Writing

    /// In one line, with the keys in order, so that the same value always reads the same.
    package var encoded: Data { Data(written(indent: nil, margin: "")) }

    /// Over several lines. Every line but the first begins with the margin.
    package func pretty(indent: String = "  ", margin: String = "") -> String {
        String(decoding: written(indent: indent, margin: margin), as: UTF8.self)
    }

    private func written(indent: String?, margin: String) -> [UInt8] {
        var out: [UInt8] = []
        write(to: &out, indent: indent, margin: margin)
        return out
    }

    private func write(to out: inout [UInt8], indent: String?, margin: String) {
        switch self {
        case .null: out += "null".utf8
        case .bool(let v): out += (v ? "true" : "false").utf8
        case .int(let v): out += "\(v)".utf8
        case .double(let v): out += (v.isFinite ? "\(v)" : "null").utf8
        case .string(let v): Self.write(v, to: &out)
        case .array(let all):
            Self.list(all, "[", "]", to: &out, indent: indent, margin: margin) { value, inner, out in
                value.write(to: &out, indent: indent, margin: inner)
            }
        case .object(let all):
            Self.list(all.sorted { $0.key < $1.key }, "{", "}", to: &out, indent: indent, margin: margin) { entry, inner, out in
                Self.write(entry.key, to: &out)
                out += (indent == nil ? ":" : ": ").utf8
                entry.value.write(to: &out, indent: indent, margin: inner)
            }
        }
    }

    private static func list<Element>(
        _ all: [Element], _ open: String, _ close: String, to out: inout [UInt8], indent: String?, margin: String,
        each: (Element, _ margin: String, inout [UInt8]) -> Void
    ) {
        out += open.utf8
        let inner = margin + (indent ?? "")
        for (n, element) in all.enumerated() {
            if n > 0 { out += ",".utf8 }
            if indent != nil { out += "\n\(inner)".utf8 }
            each(element, inner, &out)
        }
        if indent != nil, !all.isEmpty { out += "\n\(margin)".utf8 }
        out += close.utf8
    }

    private static func write(_ text: String, to out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "\""): out += #"\""#.utf8
            case UInt8(ascii: "\\"): out += #"\\"#.utf8
            case UInt8(ascii: "\n"): out += #"\n"#.utf8
            case UInt8(ascii: "\r"): out += #"\r"#.utf8
            case UInt8(ascii: "\t"): out += #"\t"#.utf8
            case ..<0x20: out += (#"\u00"# + (byte < 16 ? "0" : "") + String(byte, radix: 16)).utf8
            default: out.append(byte)
            }
        }
        out.append(UInt8(ascii: "\""))
    }
}

extension JSON: CustomStringConvertible {
    package var description: String { String(decoding: encoded, as: UTF8.self) }
}

extension JSON: ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByStringInterpolation,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral
{
    package init(booleanLiteral value: Bool) { self = .bool(value) }
    package init(integerLiteral value: Int) { self = .int(value) }
    package init(floatLiteral value: Double) { self = .double(value) }
    package init(stringLiteral value: String) { self = .string(value) }
    package init(arrayLiteral elements: JSON...) { self = .array(elements) }
    package init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(elements) { $1 }) }
}
