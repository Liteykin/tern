import Foundation

/// The words of a page, from its source alone. It lets Tern say what a link holds without opening it.
package struct PageText: Equatable, Sendable {
    package let title: String
    package let text: String

    package init(html: String) {
        let source = Source(html), whole = 0..<source.bytes.count
        title = source.inside("title", nearest: true).map { Self.squashed(source.decoded($0)) } ?? ""
        // Most pages mark their own text. When that part is nearly empty, the whole page is read instead.
        let marked = ["article", "main"].lazy.compactMap { source.inside($0) }.map { source.words($0) }.first { $0.utf8.count > 200 }
        text = marked ?? source.words(source.inside("body") ?? whole)
    }

    fileprivate static func squashed(_ text: some StringProtocol) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// Goes by bytes: every sign that matters in HTML is a single one, and pages are long.
private struct Source {
    /// Holds nothing to read, or nothing that belongs to the page's own text.
    static let skipped: Set = [
        "script", "style", "noscript", "template", "svg", "nav", "header", "footer", "aside", "form", "button", "select", "iframe", "dialog",
    ]
    /// These run on within a line. Everything else starts a new one.
    static let inline: Set = [
        "a", "abbr", "b", "bdi", "cite", "code", "em", "font", "i", "kbd", "mark", "q", "s", "small", "span", "strong", "sub", "sup", "time", "u", "wbr",
    ]
    /// Enough for any model that runs on a Mac.
    static let longest = 60_000

    let bytes: [UInt8]
    /// The same in small letters, for finding tags however they are written.
    let small: [UInt8]

    init(_ html: String) {
        bytes = Array(html.utf8)
        small = bytes.map { (65...90).contains($0) ? $0 + 32 : $0 }
    }

    func find(_ what: String, in range: Range<Int>, last: Bool = false) -> Int? {
        small.withUnsafeBytes { all in
            var what = what
            return what.withUTF8 { what in
                guard range.count >= what.count else { return nil }
                if !last {
                    return memmem(all.baseAddress! + range.lowerBound, range.count, what.baseAddress!, what.count).map {
                        UnsafeRawPointer($0) - all.baseAddress!
                    }
                }
                return (range.lowerBound...(range.upperBound - what.count)).last { memcmp(all.baseAddress! + $0, what.baseAddress!, what.count) == 0 }
            }
        }
    }

    /// Just past the next `>`.
    private func tagEnd(_ from: Int, _ end: Int) -> Int { find(">", in: from..<end).map { $0 + 1 } ?? end }

    /// What the first element of this name holds, up to its last end tag, or its nearest.
    func inside(_ name: String, nearest: Bool = false) -> Range<Int>? {
        var at = 0
        while let start = find("<" + name, in: at..<bytes.count) {
            at = start + name.utf8.count + 1
            guard at < bytes.count, bytes[at] == UInt8(ascii: ">") || bytes[at].isSpace, let open = find(">", in: at..<bytes.count) else { continue }
            let from = open + 1
            return from..<(find("</" + name, in: from..<bytes.count, last: !nearest) ?? bytes.count)
        }
        return nil
    }

    func words(_ range: Range<Int>) -> String {
        var out = "", at = range.lowerBound
        let end = range.upperBound
        while out.utf8.count <= Self.longest, let tag = find("<", in: at..<end) {
            out += decoded(at..<tag)
            if tag + 4 <= end, bytes[tag..<(tag + 4)].elementsEqual("<!--".utf8) {
                at = find("-->", in: tag..<end).map { $0 + 3 } ?? end
                continue
            }
            let next = tag + 1 < end ? bytes[tag + 1] : 0, closes = next == UInt8(ascii: "/")
            let letters = small[(tag + 1)..<end].drop { $0 == UInt8(ascii: "/") }.prefix { $0.isLetterOrDigit }
            if letters.isEmpty, !closes, next != UInt8(ascii: "!") {
                // A plain "less than" sign.
                out += "<"
                at = tag + 1
                continue
            }
            let name = String(decoding: letters, as: UTF8.self)
            at = tagEnd(tag, end)
            if Self.skipped.contains(name), !closes, !bytes[..<at].suffix(2).elementsEqual("/>".utf8) { at = past(name, from: at, end) }
            if !Self.inline.contains(name) { out += "\n" }
        }
        if out.utf8.count <= Self.longest { out += decoded(at..<end) }
        return out.split(whereSeparator: \.isNewline).map(PageText.squashed).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The place after the end tag that matches, with elements of the same name inside taken into account.
    private func past(_ name: String, from: Int, _ end: Int) -> Int {
        var at = from, depth = 1
        while let close = find("</" + name, in: at..<end) {
            // Script and style hold no elements, only text that may look like them.
            if name != "script", name != "style" { depth += count(of: "<" + name, in: at..<close) }
            depth -= 1
            at = tagEnd(close, end)
            if depth == 0 { return at }
        }
        return end
    }

    private func count(of open: String, in range: Range<Int>) -> Int {
        var n = 0, at = range.lowerBound
        while let found = find(open, in: at..<range.upperBound) {
            at = found + open.utf8.count
            if at >= range.upperBound || !(bytes[at].isLetterOrDigit || bytes[at] == UInt8(ascii: "-")) { n += 1 }
        }
        return n
    }

    /// The text in a range, with signs such as `&amp;` turned into what they stand for.
    func decoded(_ range: Range<Int>) -> String {
        let text = String(decoding: bytes[range], as: UTF8.self)
        guard text.utf8.contains(UInt8(ascii: "&")) else { return text }
        return text.replacing(/&(#?[A-Za-z0-9]{1,10});/) { Self.sign(named: $0.1) ?? String($0.0) }
    }

    private static func sign(named name: Substring) -> String? {
        guard name.hasPrefix("#") else { return signs[String(name)] }
        let digits = name.dropFirst()
        let code = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return code.flatMap(Unicode.Scalar.init).map { String($0) }
    }
    private static let signs = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”", "euro": "€", "copy": "©",
    ]
}
