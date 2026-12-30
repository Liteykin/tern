import Foundation

/// Someone else's settings file that is best changed line by line. Every line keeps its own ending.
struct LineFile {
    private(set) var lines: [String]

    init(_ text: String) {
        var all = text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(Substring($0)) }
        // What follows the last line feed is a line only if there is something in it.
        let last = all.removeLast()
        lines = all.map { $0 + "\n" } + (last.isEmpty ? [] : [last])
    }

    var text: String { lines.joined() }

    /// A block of lines: from the first one that `begins` to the next one that `ends` it. Blank lines and comments at its end belong to what follows.
    fileprivate func block(in range: Range<Int>? = nil, begins: (String) -> Bool, ends: (String) -> Bool) -> Range<Int>? {
        let range = range ?? lines.indices
        guard let start = lines[range].firstIndex(where: begins) else { return nil }
        var end = start + 1
        for n in end..<max(end, range.upperBound) {
            if ends(lines[n]) { break }
            if lines[n].saysSomething { end = n + 1 }
        }
        return start..<end
    }

    /// The value of a key in lines such as `key = "value"` or `key: value`.
    fileprivate func value(of key: String, _ sign: Character, in range: Range<Int>) -> String? {
        lines[range].lazy.compactMap { line -> String? in
            guard let end = line.firstIndex(of: sign), line[..<end].trimmed == key else { return nil }
            let value = line[line.index(after: end)...].trimmed
            switch value.first {
            case "'": return value.dropFirst().split(separator: "'", omittingEmptySubsequences: false).first.map(String.init)
            case "\"":
                // Up to the first quote that closes it, whatever comment follows.
                return value.indices.dropFirst().lazy.filter { value[$0] == "\"" }.compactMap { try? JSON(parsing: String(value[...$0])).string }.first
            default: return String(value.split(separator: " #", maxSplits: 1, omittingEmptySubsequences: false).first ?? "").trimmed
            }
        }.first
    }

    fileprivate mutating func replace(_ range: Range<Int>, with new: [String]) {
        if range.lowerBound > 0, !new.isEmpty, !lines[range.lowerBound - 1].hasSuffix("\n") { lines[range.lowerBound - 1] += "\n" }
        lines.replaceSubrange(range, with: new.map { $0 + "\n" })
    }
}

extension StringProtocol {
    fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    fileprivate var saysSomething: Bool { !trimmed.isEmpty && !trimmed.hasPrefix("#") }
    fileprivate var depth: Int { prefix { $0 == " " }.count }
}

// MARK: Codex: a table `[mcp_servers.<name>]`

extension LineFile {
    /// `[ mcp_servers."x" ]  # note` as `[mcp_servers.x]`.
    private static func header(_ line: some StringProtocol) -> String {
        String(line.prefix { $0 != "#" }.filter { !$0.isWhitespace && $0 != "\"" && $0 != "'" })
    }
    private static func isHeader(_ line: String) -> Bool { line.trimmed.hasPrefix("[") }

    /// The table itself, without those below it.
    private func table(_ name: String) -> Range<Int>? { block(begins: { Self.header($0) == "[mcp_servers.\(name)]" }, ends: Self.isHeader) }

    func tomlCommand(_ name: String) -> String? { table(name).map { value(of: "command", "=", in: $0) ?? "" } }

    mutating func setTOML(_ name: String, command: String, _ arguments: [String]) throws {
        // The same servers written as `mcp_servers = { … }` cannot be added to from below.
        var section = ""
        for line in lines {
            if Self.isHeader(line) { section = Self.header(line) }
            let key = Self.header(line.prefix { $0 != "=" }).prefix { $0 != "." }
            if (section.isEmpty && key == "mcp_servers") || (section == "[mcp_servers]" && key == name) { throw JSONFile.Odd() }
        }
        let new = ["[mcp_servers.\(name)]", "command = \(JSON.string(command))", "args = \(JSON.array(arguments.map(JSON.string)))"]
        if let old = table(name) { return replace(old, with: new) }
        while lines.last?.trimmed.isEmpty == true { lines.removeLast() }
        replace(lines.count..<lines.count, with: lines.isEmpty ? new : [""] + new)
    }

    /// Takes out the table and all those below it, each with the empty line that set it apart.
    mutating func removeTOML(_ name: String) {
        while let old = table(name) ?? block(begins: { Self.header($0).hasPrefix("[mcp_servers.\(name).") }, ends: Self.isHeader) {
            let hasGap = old.lowerBound > 0 && lines[old.lowerBound - 1] == "\n"
            lines.removeSubrange((old.lowerBound - (hasGap ? 1 : 0))..<old.upperBound)
        }
    }
}

// MARK: Goose: an entry of a map in YAML

extension LineFile {
    /// The entry `name` in the map `section`, and how far the entries of that map are set in.
    private func entry(_ name: String, in section: String) -> (setIn: Int, lines: Range<Int>?) {
        guard let map = block(begins: { $0.trimmed == "\(section):" && $0.depth == 0 }, ends: { $0.saysSomething && $0.depth == 0 }) else { return (2, nil) }
        let inside = (map.lowerBound + 1)..<map.upperBound, setIn = lines[inside].first(where: \.saysSomething)?.depth ?? 2
        return (setIn, block(in: inside, begins: { $0.depth == setIn && $0.trimmed == "\(name):" }, ends: { $0.saysSomething && $0.depth <= setIn }))
    }

    func yamlCommand(_ name: String, in section: String, key: String) -> String? {
        entry(name, in: section).lines.map { value(of: key, ":", in: $0) ?? "" }
    }

    /// `body` holds the lines below the name, set in as if the name stood at the edge.
    mutating func setYAML(_ name: String, in section: String, _ body: [String]) throws {
        let (setIn, old) = entry(name, in: section)
        func fresh(_ setIn: Int) -> [String] { (["\(name):"] + body.map { "  " + $0 }).map { String(repeating: " ", count: setIn) + $0 } }
        if let old { return replace(old, with: fresh(setIn)) }
        guard let start = lines.firstIndex(where: { $0.hasPrefix("\(section):") }) else {
            return replace(lines.count..<lines.count, with: ["\(section):"] + fresh(2))
        }
        switch lines[start].trimmed {
        case "\(section):": replace((start + 1)..<(start + 1), with: fresh(setIn))
        case "\(section): {}": replace(start..<(start + 1), with: ["\(section):"] + fresh(2))
        default: throw JSONFile.Odd()
        }
    }

    mutating func removeYAML(_ name: String, in section: String) {
        guard let old = entry(name, in: section).lines else { return }
        lines.removeSubrange(old)
        // A map without entries has to say so, or it reads as nothing at all.
        if let map = block(begins: { $0.trimmed == "\(section):" && $0.depth == 0 }, ends: { $0.saysSomething && $0.depth == 0 }), map.count == 1 {
            lines[map.lowerBound] = "\(section): {}\n"
        }
    }
}

// MARK: Crush: a line of a shell script

extension LineFile {
    private static let crush = "mcp add tern "

    var crushCommand: String? {
        lines.first { $0.hasPrefix(Self.crush) }.map { line in
            guard let start = line.range(of: "--command '"), let end = line.range(of: "' --args", options: .backwards) else { return "" }
            return String(line[start.upperBound..<end.lowerBound]).replacing(#"'\''"#, with: "'")
        }
    }

    mutating func setCrush(command: String?) {
        lines.removeAll { $0.hasPrefix(Self.crush) }
        if let command { replace(lines.count..<lines.count, with: ["\(Self.crush)--command '\(command.replacing("'", with: #"'\''"#))' --args mcp"]) }
    }
}
