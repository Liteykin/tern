import Foundation

/// A row of the command bar.
package struct Suggestion: Identifiable, Hashable, Sendable {
    package enum Action: Hashable, Sendable {
        /// Shows a tab that is open already.
        case show(String)
        case open(String)
        case search(String)
        case command(String)
        /// A tool of a connected MCP server.
        case tool(server: String, name: String)
        /// Words for an extension that has a keyword of its own.
        case keyword(addOn: String, text: String)
    }
    package var title: String
    package var detail: String
    package var action: Action
    var score: Double
    package var id: Action { action }

    package init(title: String, detail: String, action: Action, score: Double = 0) {
        self.title = title
        self.detail = detail
        self.action = action
        self.score = score
    }

    /// The address it leads to, unless that is a search.
    package var page: String? { if case .open(let url) = action { url } else { nil } }
}

/// Decides how well texts match what was typed.
struct Query {
    /// Lowercase letters, which compare faster than whole characters.
    private typealias Letters = [Unicode.Scalar]
    private let whole: Letters
    private let words: [Letters]
    private let tight: Letters

    init(_ typed: String) {
        whole = Letters(typed.lowercased().unicodeScalars)
        words = whole.split(whereSeparator: \.properties.isWhitespace).map(Letters.init)
        tight = words.flatMap(\.self)
    }

    /// From 0 (no match) to 1 (starts with it).
    func score(_ text: some StringProtocol) -> Double {
        let text = Letters(text.lowercased().unicodeScalars)
        guard !whole.isEmpty, text.count >= tight.count else { return 0 }
        if text.starts(with: whole) { return 1 }
        if words.allSatisfy({ Self.contains($0, in: text, atStart: true) }) { return 0.85 }
        if words.allSatisfy({ Self.contains($0, in: text, atStart: false) }) { return 0.6 }
        // Letters in order, scored by how tightly they sit together.
        guard let first = text.firstIndex(of: tight[0]) else { return 0 }
        var at = first
        for letter in tight {
            guard let next = text[at...].firstIndex(of: letter) else { return 0 }
            at = next + 1
        }
        let share = Double(whole.count) / Double(at - first)
        return share > 0.5 ? 0.4 * share : 0
    }

    private static func contains(_ word: Letters, in text: Letters, atStart: Bool) -> Bool {
        guard text.count >= word.count else { return false }
        return (0...(text.count - word.count)).contains { n in
            text[n] == word[0] && text[n...].starts(with: word) && (!atStart || n == 0 || !text[n - 1].isWordPart)
        }
    }
}

extension Unicode.Scalar {
    fileprivate var isWordPart: Bool {
        isASCII ? ("a"..."z").contains(self) || ("0"..."9").contains(self) : properties.isAlphabetic || properties.numericType != nil
    }
}

/// What the command bar offers for some words.
package struct Suggestions: Sendable {
    package var rows: [Suggestion] = []
    /// The site that Tab would search with them.
    package var site: SearchSite?
}

extension Suggestions {
    /// 1 for something just used, falling to about a third after a day.
    private static func freshness(_ last: Date, _ now: Date) -> Double { exp(-max(0, now.timeIntervalSince(last)) / 86_400) }

    private static func row(_ visit: Visit, _ score: Double, _ now: Date) -> Suggestion {
        let bare = String(Address.bare(visit.url)), often = log(1 + Double(visit.count)) / 5
        return Suggestion(
            title: visit.title.isEmpty ? bare : visit.title, detail: bare, action: .open(visit.url),
            score: score * 0.8 + 0.2 * freshness(visit.last, now) + min(0.3, often))
    }

    private static func row(_ words: String, on site: SearchSite, _ score: Double) -> Suggestion {
        Suggestion(title: words, detail: site.title, action: .search(site.search(words)), score: score)
    }

    package init(for typed: String, in state: BrowserState, _ history: History, limit: Int = 8) {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines), query = Query(text), now = Date.now, settings = state.settings
        var seen: Set<Substring> = []

        // Open tabs. With nothing typed, the most recently used come first.
        var tabs = state.items.values.filter(\.isPage)
        if text.isEmpty {
            let selected = state.space(state.current)?.selected
            tabs = Array(tabs.filter { $0.id != selected }.sorted { $0.active > $1.active }.prefix(5))
        }
        for item in tabs {
            let bare = Address.bare(item.tab?.url ?? ""), label = item.label
            let score = text.isEmpty ? 0.5 : max(query.score(label), query.score(bare) * 0.98)
            guard score > 0 else { continue }
            if !bare.isEmpty { seen.insert(bare) }
            rows.append(
                Suggestion(
                    title: label, detail: bare.isEmpty ? item.isEasel ? "Easel" : "Note" : String(bare), action: .show(item.id),
                    score: score + 0.35 * Self.freshness(item.active, now)))
        }
        defer { rows = Array(rows.prefix(limit)) }
        guard !text.isEmpty else {
            rows.sort { $0.score > $1.score }
            return
        }

        for visit in history.find(text, limit: 200) {
            let bare = Address.bare(visit.url)
            guard seen.insert(bare).inserted, case let score = max(query.score(visit.title), query.score(bare)), score > 0 else { continue }
            rows.append(Self.row(visit, score, now))
        }
        // A site that was named outright can be opened too, even on the first visit.
        if let site = SearchSite.named(text, settings), case let bare = Address.bare(site.home), !seen.contains(bare) {
            rows.append(Suggestion(title: site.name, detail: String(bare), action: .open(site.home), score: 1.3))
        }
        if text.count > 1 {
            for (title, url) in Command.documents {
                let score = query.score(title)
                if score >= 0.6 { rows.append(Suggestion(title: title, detail: "Create", action: .open(url), score: score * 0.9)) }
            }
            for command in Command.all {
                let score = query.score(command.title)
                guard score >= 0.6 else { continue }
                rows.append(
                    Suggestion(
                        title: command.title, detail: settings.shortcuts[command.name] ?? command.keys, action: .command(command.name), score: score * 0.95))
            }
        }
        rows.sort { $0.score > $1.score }

        // What was typed always has a row, and leads unless something fits clearly better.
        let own: Suggestion
        if let url = Address.complete(text) {
            own = Suggestion(title: text, detail: "Open", action: .open(url), score: 2)
        } else if let (site, words) = SearchSite.spaced(text, settings) {
            own = Self.row(words, on: site, 2)
        } else {
            own = Self.row(text, on: .main(settings), 1.05)
        }
        rows.insert(own, at: min(rows.firstIndex { $0.score < own.score } ?? rows.count, limit - 1))

        let best = rows.lazy.prefix(limit).compactMap { row in
            switch row.action {
            case .open(let url): url
            case .show(let id): state.items[id]?.tab?.url
            default: nil
            }
        }.first
        site = SearchSite.offered(for: text, best: best, settings)
    }

    /// After Tab: a search on the site first, then its pages the user has open or has been to.
    package init(for typed: String, on site: SearchSite, in state: BrowserState, _ history: History, limit: Int = 8) {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines), query = Query(text), now = Date.now
        var seen: Set<Substring> = []
        for item in state.items.values {
            guard let url = item.tab?.url, site.covers(url) else { continue }
            let bare = Address.bare(url), label = item.label, score = text.isEmpty ? 0.5 : max(query.score(label), query.score(bare) * 0.98)
            guard score > 0, seen.insert(bare).inserted else { continue }
            rows.append(Suggestion(title: label, detail: String(bare), action: .show(item.id), score: score + 0.35 * Self.freshness(item.active, now)))
        }
        for visit in history.find("\(site.host) \(text)", limit: 400) {
            // Old searches would only repeat what is being typed.
            let bare = Address.bare(visit.url), isSearch = visit.url.contains("/search") || visit.url.contains("search_query=")
            guard site.covers(visit.url), !isSearch, bare != site.host else { continue }
            let score = text.isEmpty ? 0.5 : max(query.score(visit.title), query.score(bare))
            guard score > 0, seen.insert(bare).inserted else { continue }
            rows.append(Self.row(visit, score, now))
        }
        rows.sort { $0.score > $1.score }
        rows.insert(text.isEmpty ? Suggestion(title: "Open \(site.name)", detail: site.host, action: .open(site.home)) : Self.row(text, on: site, 2), at: 0)
        // `owner/project` on GitHub and `r/name` on Reddit are places, not words to look for.
        let isPlace =
            switch site.key {
            case "gh": text.split(separator: "/", omittingEmptySubsequences: false).count == 2 && text.first != "/" && text.last != "/"
            case "reddit": text.count > 2 && ["r/", "u/"].contains { text.hasPrefix($0) }
            default: false
            }
        if isPlace, text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/-_.".contains($0)) }) {
            rows.insert(Suggestion(title: text, detail: "Open on \(site.name)", action: .open(site.home + text)), at: 0)
        }
        rows = Array(rows.prefix(limit))
    }
}

extension BrowserState {
    /// Where typed text leads: to the address it is, or else to a search for it.
    package func address(for text: String) -> String { Address.complete(text) ?? SearchSite.main(settings).search(text) }
}
