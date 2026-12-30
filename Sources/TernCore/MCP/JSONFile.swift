import Foundation

/// Someone else's settings file, of which one entry changes while every other character stays as it is: comments, order
/// and spacing. Each change is read back and compared before it counts.
struct JSONFile {
    struct Odd: LocalizedError {
        var errorDescription: String? { "Its settings file is written in a way Tern does not understand, so nothing was changed." }
    }

    private struct Node {
        var range: Range<Int>
        var kind: Kind
        enum Kind {
            case object([Member])
            case leaf(JSON)
        }

        var members: [Member]? { if case .object(let all) = kind { all } else { nil } }
        var value: JSON {
            switch kind {
            case .leaf(let value): value
            case .object(let all): .object(Dictionary(all.map { ($0.key, $0.node.value) }) { $1 })
            }
        }
        /// Where a key is said twice, the last one counts.
        func index(of key: String) -> Int? { members?.lastIndex { $0.key == key } }
    }
    private struct Member {
        var key: String
        var start: Int
        var node: Node
    }

    let text: String
    private let bytes: [UInt8]
    private let root: Node

    /// Nothing at all counts as an empty object.
    init(_ text: String) throws {
        self.text = text.allSatisfy(\.isWhitespace) ? "{}\n" : text
        bytes = Array(self.text.utf8)
        var reader = Reader(bytes: bytes)
        root = try reader.node()
        try reader.space()
        if reader.at < bytes.count || root.members == nil { throw Odd() }
    }

    subscript(path: [String]) -> JSON? {
        path.reduce(root.value as JSON?) { $0?.object?[$1] }
    }

    // MARK: Changing

    /// Sets the entry at a path and creates what is missing on the way to it.
    func setting(_ path: [String], to value: JSON) throws -> String {
        if self[path] == value { return text }
        var goal = root.value
        try Self.edit(&goal, path[...]) { $0 = value }

        // As far as the path exists already.
        var node = root, rest = path[...]
        while let key = rest.first, let n = node.index(of: key) {
            node = node.members![n].node
            rest.removeFirst()
        }
        let unit = root.range.lowerBound == 0 ? root.members?.first.map { margin(at: $0.start) }.flatMap { $0.isEmpty ? nil : $0 } ?? "  " : "  "
        guard let key = rest.first.map({ JSON.string($0) }) else {
            return try checked(
                [
                    bytes[..<node.range.lowerBound], Self.bytes(value.pretty(indent: unit, margin: margin(at: node.range.lowerBound))),
                    bytes[node.range.upperBound...],
                ], goal)
        }
        guard let members = node.members else { throw Odd() }
        let new = rest.dropFirst().reversed().reduce(value) { .object([$1: $0]) }

        guard let last = members.last else {
            // The first entry of an empty object, below any comments in it.
            let outer = margin(at: node.range.lowerBound), end = node.range.upperBound - 1, head = bytes[..<end].lastIndex { !$0.isSpace } ?? 0
            return try checked(
                [bytes[...head], Self.bytes("\n\(outer + unit)\(key): \(new.pretty(indent: unit, margin: outer + unit))\n\(outer)"), bytes[end...]], goal)
        }
        var reader = Reader(bytes: bytes, at: last.node.range.upperBound)
        try reader.space()
        // A comma after the last entry, where there is one, is kept and written after the new one as well.
        let hadComma = reader.take(","), after = hadComma ? reader.at : last.node.range.upperBound
        let comma = hadComma ? bytes[last.node.range.upperBound..<after] : Self.bytes(","), tail = hadComma ? "," : ""
        // What still stands on that line, such as a comment, stays with the entry it is about.
        let lineEnd = bytes[after...].firstIndex(of: 10) ?? bytes.count
        var remark = Reader(bytes: Array(bytes[after..<lineEnd]))
        let isLastOnLine = (try? remark.space()) != nil && remark.at == remark.bytes.count && lineEnd < bytes.count
        if isLastOnLine {
            let margin = margin(at: last.start)
            let entry = "\n\(margin)\(key): \(new.pretty(indent: unit, margin: margin))\(tail)"
            return try checked([bytes[..<last.node.range.upperBound], comma, bytes[after..<lineEnd], Self.bytes(entry), bytes[lineEnd...]], goal)
        }
        return try checked([bytes[..<last.node.range.upperBound], comma, Self.bytes(" \(key): \(new)\(tail)"), bytes[after...]], goal)
    }

    func removing(_ path: [String]) throws -> String {
        guard let last = path.last, self[path] != nil else { return text }
        var goal = root.value, node = root
        try Self.edit(&goal, path.dropLast()) { $0 = .object(($0.object ?? [:]).filter { $0.key != last }) }
        for key in path.dropLast() { node = node.members![node.index(of: key)!].node }
        let members = node.members!, n = node.index(of: last)!, gone = members[n]

        let line = bytes[..<gone.start].lastIndex(of: 10).map { $0 + 1 } ?? 0
        let isFirstOnLine = line > 0 && bytes[line..<gone.start].allSatisfy(\.isSpace)
        var start = isFirstOnLine ? line - 1 : gone.start
        // On a shared line, the space in front of it goes as well.
        if !isFirstOnLine, n > 0 { while bytes[start - 1] == UInt8(ascii: " ") { start -= 1 } }

        var reader = Reader(bytes: bytes, at: gone.node.range.upperBound)
        try reader.space()
        let hadComma = reader.take(","), end = hadComma ? reader.at : gone.node.range.upperBound
        var head = bytes[..<start]
        if !hadComma, n > 0 {
            // It was the last entry, so the comma before it goes too.
            var reader = Reader(bytes: bytes, at: members[n - 1].node.range.upperBound)
            try reader.space()
            if reader.next == UInt8(ascii: ",") { head.remove(at: reader.at) }
        }
        return try checked([head, bytes[end...]], goal)
    }

    private static func edit(_ value: inout JSON, _ path: ArraySlice<String>, _ change: (inout JSON) -> Void) throws {
        guard let key = path.first else { return change(&value) }
        guard var all = value.object else { throw Odd() }
        try edit(&all[key, default: [:]], path.dropFirst(), change)
        value = .object(all)
    }

    private func checked(_ parts: [ArraySlice<UInt8>], _ goal: JSON) throws -> String {
        let new = String(decoding: parts.joined(), as: UTF8.self)
        guard try JSONFile(new).root.value == goal else { throw Odd() }
        return new
    }

    private static func bytes(_ text: String) -> ArraySlice<UInt8> { Array(text.utf8)[...] }

    /// The white space a line begins with.
    private func margin(at place: Int) -> String {
        let line = bytes[..<place].lastIndex(of: 10).map { $0 + 1 } ?? 0
        return String(decoding: bytes[line...].prefix { $0 == 32 || $0 == 9 }, as: UTF8.self)
    }

    // MARK: Reading

    /// Reads JSON, also with comments and with commas after the last entry.
    private struct Reader {
        let bytes: [UInt8]
        var at = 0
        private var depth = 0

        init(bytes: [UInt8], at: Int = 0) { (self.bytes, self.at) = (bytes, at) }

        var next: UInt8? { at < bytes.count ? bytes[at] : nil }
        private func begins(_ text: String) -> Bool { bytes[at...].starts(with: text.utf8) }

        mutating func take(_ sign: Unicode.Scalar) -> Bool {
            guard next == UInt8(ascii: sign) else { return false }
            at += 1
            return true
        }

        mutating func space() throws {
            while let byte = next {
                if byte.isSpace {
                    at += 1
                } else if begins("\u{feff}") {
                    at += 3
                } else if begins("//") {
                    at = bytes[at...].firstIndex(of: 10) ?? bytes.count
                } else if begins("/*") {
                    at += 2
                    while !begins("*/") { if at < bytes.count { at += 1 } else { throw Odd() } }
                    at += 2
                } else {
                    return
                }
            }
        }

        private mutating func leaf(from start: Int) throws -> JSON {
            guard at <= bytes.count, let value = try? JSON(parsing: Data(bytes[start..<at])) else { throw Odd() }
            return value
        }

        private mutating func string() throws -> String {
            let start = at
            guard take("\"") else { throw Odd() }
            while !take("\"") {
                guard next != nil else { throw Odd() }
                at += next == UInt8(ascii: "\\") ? 2 : 1
            }
            return try leaf(from: start).string ?? ""
        }

        /// What stands between two signs, up to the closing one.
        private mutating func list(until close: Unicode.Scalar, _ each: (inout Reader) throws -> Void) throws {
            at += 1
            while true {
                try space()
                if take(close) { return }
                try each(&self)
                try space()
                if !take(","), next != UInt8(ascii: close) { throw Odd() }
            }
        }

        mutating func node() throws -> Node {
            try space()
            let start = at
            depth += 1
            defer { depth -= 1 }
            guard let next, depth <= 100 else { throw Odd() }
            let kind: Node.Kind
            switch next {
            case UInt8(ascii: "{"):
                var all: [Member] = []
                try list(until: "}") { reader in
                    let start = reader.at, key = try reader.string()
                    try reader.space()
                    guard reader.take(":") else { throw Odd() }
                    all.append(Member(key: key, start: start, node: try reader.node()))
                }
                kind = .object(all)
            case UInt8(ascii: "["):
                var all: [JSON] = []
                try list(until: "]") { all.append(try $0.node().value) }
                kind = .leaf(.array(all))
            case UInt8(ascii: "\""): kind = .leaf(.string(try string()))
            default:
                while let next = self.next, next.isLetterOrDigit || "+-.".utf8.contains(next) { at += 1 }
                kind = .leaf(try leaf(from: start))
            }
            return Node(range: start..<at, kind: kind)
        }
    }
}

extension UInt8 {
    var isSpace: Bool { self == 32 || (9...13).contains(self) }
    var isLetterOrDigit: Bool { (48...57).contains(self) || (65...90).contains(self) || (97...122).contains(self) }
}
