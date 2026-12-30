import Foundation

/// A site that can be searched from the command bar: type its name, press Tab, then type what to look for there.
package struct SearchSite: Hashable, Sendable {
    /// Finds the site again: a short name, `own:` and a name for the user's own, or `site:` and a host for any other.
    package let key: String
    package let name: String
    /// An assistant, which is asked rather than searched.
    package let asks: Bool
    package let home: String
    let host: String
    /// `%s` stands for the words, or `%p` inside a path.
    private let template: String

    package var title: String { (asks ? "Ask " : "Search ") + name }

    package func search(_ words: String) -> String {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return template.replacing("%s", with: Address.escaped(words)).replacing("%p", with: Address.escaped(words, space: "%20"))
    }

    /// True for pages of this site, and of parts of it that are not sites of their own here.
    func covers(_ url: String) -> Bool {
        let other = Address.host(of: url)
        return other == host || (other.hasSuffix("." + host) && !Known.all.contains { $0.host == other })
    }

    private init(_ known: Known) {
        self.init(key: known.keys[0], name: known.name, asks: known.asks, home: "https://\(known.host)/", host: known.host, template: known.template)
    }
    private init(key: String, name: String, asks: Bool = false, home: String, host: String, template: String) {
        (self.key, self.name, self.asks, self.home, self.host, self.template) = (key, name, asks, home, host, template)
    }
    private init?(_ own: OwnSite) {
        guard !own.name.isEmpty, own.url.contains("%s"), own.url.hasPrefix("http") else { return nil }
        let home = own.url.split(separator: "/", omittingEmptySubsequences: false).prefix(3).joined(separator: "/") + "/"
        self.init(key: "own:" + own.name, name: own.name, home: home, host: String(Address.host(of: own.url)), template: own.url)
    }
    /// A site without a known search page, searched through the main search engine.
    private init(host: some StringProtocol, through settings: BrowserSettings) {
        let template = Self.main(settings).template.replacing("%s", with: "%s+site%3A\(host)")
        self.init(key: "site:\(host)", name: String(host), home: "https://\(host)/", host: String(host), template: template)
    }
}

// MARK: Finding a site

extension SearchSite {
    /// The main search engine.
    package static func main(_ settings: BrowserSettings) -> SearchSite {
        SearchSite(Known.all.first { $0.keys[0] == settings.searchEngine } ?? Known.all[0])
    }

    package static func named(key: String, _ settings: BrowserSettings) -> SearchSite? {
        if key.hasPrefix("site:") { return SearchSite(host: key.dropFirst(5), through: settings) }
        return own(settings).first { $0.key == key } ?? Known.all.first { $0.keys[0] == key }.map(SearchSite.init)
    }

    /// The user's own sites come before the built-in ones.
    private static func own(_ settings: BrowserSettings) -> [SearchSite] { settings.sites.compactMap(SearchSite.init) }

    /// `yt lighthouse`: the site a short name before a space stands for, and the rest.
    static func spaced(_ text: String, _ settings: BrowserSettings) -> (site: SearchSite, words: String)? {
        guard let space = text.firstIndex(of: " ") else { return nil }
        let short = text[..<space].lowercased(), words = text[space...].trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return nil }
        let mine = settings.sites.first { !$0.key.isEmpty && $0.key.lowercased() == short }.map { "own:" + $0.name }
        return (mine ?? (Known.spaced.contains(short) ? short : nil)).flatMap { named(key: $0, settings) }.map { ($0, words) }
    }

    /// A site whose full name was typed.
    static func named(_ text: String, _ settings: BrowserSettings) -> SearchSite? {
        let name = text.lowercased()
        return own(settings).first { $0.name.lowercased() == name }
            ?? (name.count > 1 ? Known.all.first { $0.name.lowercased() == name }.map(SearchSite.init) : nil)
    }

    /// The site that Tab would search, going by what has been typed: a name or its beginning, a short name, or an address.
    /// `best` is the address of the first page suggested, for sites Tern knows only from visits.
    static func offered(for text: String, best: String?, _ settings: BrowserSettings) -> SearchSite? {
        let typed = String(Address.host(of: text.trimmingCharacters(in: .whitespaces).lowercased()))
        guard !typed.isEmpty else { return nil }
        func begins(_ name: some StringProtocol) -> Bool { typed.count > 1 && name.lowercased().hasPrefix(typed) }

        if let mine = settings.sites.first(where: { $0.key.lowercased() == typed }) { return named(key: "own:" + mine.name, settings) }
        if let exact = Known.all.first(where: { $0.keys.contains(typed) || $0.name.lowercased() == typed || $0.host == typed }) { return SearchSite(exact) }
        if let mine = own(settings).first(where: { begins($0.name) || begins($0.host) }) { return mine }
        if let known = Known.all.first(where: { begins($0.name) || begins($0.host) || $0.keys.contains { $0.count > 3 && begins($0) } }) {
            return SearchSite(known)
        }
        // Any other site, once its address has been typed or is what the typing leads to.
        let address = Address.complete(typed).flatMap { $0.hasPrefix("https://") ? Address.host(of: $0) : nil }
        let visited = best.map { Address.host(of: $0) }.flatMap { begins($0) && $0.contains(".") && !$0.contains(":") ? $0 : nil }
        guard let host = address ?? visited else { return nil }
        return Known.all.first { $0.host == host }.map(SearchSite.init) ?? SearchSite(host: host, through: settings)
    }
}

// MARK: Known sites

/// `keys` are short names; the first identifies the site.
private struct Known: Sendable {
    let name: String
    let keys: [String]
    let host: String
    let template: String
    var asks: Bool { Self.asked.contains(keys[0]) }

    init(_ name: String, _ keys: String..., host: String, _ template: String) {
        (self.name, self.keys, self.host, self.template) = (name, keys, host, template)
    }

    static let asked: Set = ["chatgpt", "claude", "pplx", "grok", "copilot", "mistral", "aimode"]
    /// Short names nobody types for another reason. These also work with a space, as in `yt lighthouse`.
    static let spaced: Set = ["yt", "ytm", "gh", "ddg", "pplx", "wiki", "mdn"]

    /// Those that can be the main search engine come first. After that the order settles which one a few letters mean.
    static let all = [
        Known("Google", "google", "g", host: "google.com", "https://www.google.com/search?q=%s"),
        Known("DuckDuckGo", "ddg", host: "duckduckgo.com", "https://duckduckgo.com/?q=%s"),
        Known("Kagi", "kagi", host: "kagi.com", "https://kagi.com/search?q=%s"),
        Known("Bing", "bing", host: "bing.com", "https://www.bing.com/search?q=%s"),
        Known("Ecosia", "ecosia", host: "ecosia.org", "https://www.ecosia.org/search?q=%s"),
        Known("YouTube", "yt", host: "youtube.com", "https://www.youtube.com/results?search_query=%s"),
        Known("YouTube Music", "ytm", "music", host: "music.youtube.com", "https://music.youtube.com/search?q=%s"),
        Known("GitHub", "gh", host: "github.com", "https://github.com/search?q=%s"),
        Known("Spotify", "spotify", host: "open.spotify.com", "https://open.spotify.com/search/%p"),
        Known("ChatGPT", "chatgpt", "gpt", "openai", host: "chatgpt.com", "https://chatgpt.com/?q=%s"),
        Known("Claude", "claude", host: "claude.ai", "https://claude.ai/new?q=%s"),
        Known("Perplexity", "pplx", host: "perplexity.ai", "https://www.perplexity.ai/search?q=%s"),
        Known("Grok", "grok", host: "grok.com", "https://grok.com/?q=%s"),
        Known("Copilot", "copilot", host: "copilot.com", "https://copilot.com/?q=%s"),
        Known("Mistral", "mistral", "le chat", host: "chat.mistral.ai", "https://chat.mistral.ai/chat?q=%s"),
        Known("Google AI Mode", "aimode", "ai mode", host: "google.com", "https://www.google.com/search?udm=50&q=%s"),
        Known("Google Images", "images", host: "google.com", "https://www.google.com/search?udm=2&q=%s"),
        Known("Google Maps", "maps", host: "google.com", "https://www.google.com/maps/search/%p"),
        Known("Google Drive", "drive", host: "drive.google.com", "https://drive.google.com/drive/search?q=%s"),
        Known("Google Scholar", "scholar", host: "scholar.google.com", "https://scholar.google.com/scholar?q=%s"),
        Known("Google Translate", "translate", host: "translate.google.com", "https://translate.google.com/?sl=auto&op=translate&text=%s"),
        Known("Gmail", "gmail", "mail", host: "mail.google.com", "https://mail.google.com/mail/#search/%p"),
        Known("Wikipedia", "wiki", host: "en.wikipedia.org", "https://en.wikipedia.org/w/index.php?search=%s"),
        Known("Reddit", "reddit", host: "reddit.com", "https://www.reddit.com/search/?q=%s"),
        Known("X", "x", "twitter", host: "x.com", "https://x.com/search?q=%s"),
        Known("Bluesky", "bluesky", "bsky", host: "bsky.app", "https://bsky.app/search?q=%s"),
        Known("LinkedIn", "linkedin", host: "linkedin.com", "https://www.linkedin.com/search/results/all/?keywords=%s"),
        Known("Pinterest", "pinterest", host: "pinterest.com", "https://www.pinterest.com/search/pins/?q=%s"),
        Known("TikTok", "tiktok", host: "tiktok.com", "https://www.tiktok.com/search?q=%s"),
        Known("Hacker News", "hn", host: "news.ycombinator.com", "https://hn.algolia.com/?q=%s"),
        Known("Product Hunt", "producthunt", "ph", host: "producthunt.com", "https://www.producthunt.com/search?q=%s"),
        Known("Apple Music", "applemusic", host: "music.apple.com", "https://music.apple.com/us/search?term=%s"),
        Known("Apple Maps", "applemaps", host: "maps.apple.com", "https://maps.apple.com/search?query=%s"),
        Known("SoundCloud", "soundcloud", host: "soundcloud.com", "https://soundcloud.com/search?q=%s"),
        Known("Twitch", "twitch", host: "twitch.tv", "https://www.twitch.tv/search?term=%s"),
        Known("Netflix", "netflix", host: "netflix.com", "https://www.netflix.com/search?q=%s"),
        Known("IMDb", "imdb", host: "imdb.com", "https://www.imdb.com/find/?q=%s"),
        Known("Steam", "steam", host: "store.steampowered.com", "https://store.steampowered.com/search/?term=%s"),
        Known("Amazon", "amazon", host: "amazon.com", "https://www.amazon.com/s?k=%s"),
        Known("eBay", "ebay", host: "ebay.com", "https://www.ebay.com/sch/i.html?_nkw=%s"),
        Known("Etsy", "etsy", host: "etsy.com", "https://www.etsy.com/search?q=%s"),
        Known("Stack Overflow", "stackoverflow", "so", host: "stackoverflow.com", "https://stackoverflow.com/search?q=%s"),
        Known("MDN", "mdn", host: "developer.mozilla.org", "https://developer.mozilla.org/en-US/search?q=%s"),
        Known("npm", "npm", host: "npmjs.com", "https://www.npmjs.com/search?q=%s"),
        Known("crates.io", "crates", host: "crates.io", "https://crates.io/search?q=%s"),
        Known("Docs.rs", "docsrs", host: "docs.rs", "https://docs.rs/releases/search?query=%s"),
        Known("PyPI", "pypi", host: "pypi.org", "https://pypi.org/search/?q=%s"),
        Known("Hugging Face", "huggingface", "hf", host: "huggingface.co", "https://huggingface.co/search/full-text?q=%s"),
        Known("arXiv", "arxiv", host: "arxiv.org", "https://arxiv.org/search/?searchtype=all&query=%s"),
        Known("WolframAlpha", "wolfram", host: "wolframalpha.com", "https://www.wolframalpha.com/input?i=%s"),
        Known("Yandex", "yandex", host: "yandex.com", "https://yandex.com/search/?text=%s"),
        Known("Brave Search", "brave", host: "search.brave.com", "https://search.brave.com/search?q=%s"),
        Known("Startpage", "startpage", host: "startpage.com", "https://www.startpage.com/sp/search?query=%s"),
    ]
}
