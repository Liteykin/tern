import Foundation

/// Reading web addresses as people type and see them.
package enum Address {
    /// Decides whether typed text is an address, and completes it if so.
    package static func complete(_ typed: String) -> String? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if let end = text.range(of: "://") {
            switch text[..<end.lowerBound].lowercased() {
            case "http", "https", "webkit-extension": return URL(string: text)?.host()?.isEmpty == false ? text : nil
            case "file": return URL(string: text) != nil ? text : nil
            default: return nil
            }
        }
        if text == "about:blank" { return text }

        let host = text.prefix { !"/?#".contains($0) }
        var name = host, hasPort = false
        if let colon = host.lastIndex(of: ":") {
            let port = host[host.index(after: colon)...]
            guard !port.isEmpty, port.allSatisfy(\.isASCIIDigit) else { return nil }
            (name, hasPort) = (host[..<colon], true)
        }
        if name == "localhost" || name.hasSuffix(".local") || isNumeric(name) { return "http://" + text }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        let isDomain = parts.count > 1 && !name.contains("@") && !parts.contains("") && parts.last!.count > 1 && parts.last!.allSatisfy(\.isLetter)
        guard isDomain || (hasPort && !name.isEmpty), URL(string: "https://" + text)?.host() != nil else { return nil }
        return "https://" + text
    }

    private static func isNumeric(_ host: Substring) -> Bool {
        var address = in_addr()
        return inet_pton(AF_INET, String(host), &address) == 1
    }

    /// An address without what every address has: `github.com/swiftlang` for `https://www.github.com/swiftlang/`.
    package static func bare(_ url: some StringProtocol) -> Substring {
        var rest = withoutScheme(url)
        while rest.last == "/" { rest.removeLast() }
        return rest
    }

    package static func host(of url: some StringProtocol) -> Substring { withoutScheme(url).prefix { !"/?#".contains($0) } }

    private static func withoutScheme(_ url: some StringProtocol) -> Substring {
        var rest = Substring(url)
        if let end = rest.range(of: "://") { rest = rest[end.upperBound...] }
        return rest.hasPrefix("www.") ? rest.dropFirst(4) : rest
    }

    /// Words as the end of a search address holds them.
    package static func escaped(_ words: String, space: String = "+") -> String {
        let plain = words.addingPercentEncoding(withAllowedCharacters: unescaped) ?? ""
        return plain.replacing(" ", with: space)
    }
    private static let unescaped = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789*-._ ")
}

extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
