import Foundation
import TernCore
import Testing

struct SearchTests {
    let history = try! History(folder: nil)

    @Test(arguments: [
        ("example.com", "https://example.com"), ("localhost:3000/a", "http://localhost:3000/a"), ("127.0.0.1", "http://127.0.0.1"),
        ("https://a.b/c?d=e f", nil), ("what is rust", nil),
        ("rust", nil), ("3.14", nil), ("me@example.com", nil), ("javascript:alert(1)", nil), ("data:text/html,hi", nil),
    ])
    func addressesAreToldFromSearches(typed: String, address: String?) {
        #expect(Address.complete(typed) == address)
    }

    @Test func suggestionsRankSensibly() {
        var s = Sample(tabs: 2)
        s.state.openTab("https://github.com/rust-lang/rust", title: "rust-lang/rust", in: s.space, select: true)
        history.visit("https://doc.rust-lang.org/book/", title: "The Book")
        var rows = Suggestions(for: "rust-lang", in: s.state, history).rows
        #expect(rows[0].opensTab)
        #expect(rows.contains { $0.page?.contains("book") == true })
        #expect(rows.contains { $0.search != nil })
        rows = Suggestions(for: "yt lo fi & chill", in: s.state, history).rows
        #expect(rows[0].search?.hasSuffix("search_query=lo+fi+%26+chill") == true)
        rows = Suggestions(for: "example.org", in: s.state, history).rows
        #expect(rows[0].page == "https://example.org")
        #expect(Suggestions(for: "100%_", in: s.state, history, limit: 1).rows.count == 1)
    }

    @Test func newDocumentsAreSuggested() {
        #expect(Suggestions(for: "google doc", in: BrowserState(), history).rows.contains { $0.title == "New Google Doc" && $0.detail == "Create" })
    }

    private func offered(_ typed: String, _ state: BrowserState = BrowserState()) -> String? { Suggestions(for: typed, in: state, history).site?.name }

    @Test(arguments: [
        ("youtube", "YouTube"), ("yt", "YouTube"), ("you", "YouTube"), ("youtube.com", "YouTube"), ("https://www.youtube.com/", "YouTube"),
        ("youtube m", "YouTube Music"), ("ytm", "YouTube Music"),
        ("GitHub", "GitHub"), ("gi", "GitHub"), ("spot", "Spotify"), ("chat", "ChatGPT"), ("claude", "Claude"), ("x", "X"), ("so", "Stack Overflow"),
        ("example.org", "example.org"),
        ("", nil), ("y", nil), ("youtube cats", nil), ("what is rust", nil), ("zzz", nil), ("localhost:3000", nil),
    ])
    func tabOffersASite(typed: String, name: String?) {
        #expect(offered(typed) == name)
    }

    @Test func wordsThatStartWithASiteAreStillWords() {
        let rows = Suggestions(for: "youtube", in: BrowserState(), history).rows
        #expect(rows[0].title == "YouTube" && rows[1].detail == "Search Google")
        #expect(Suggestions(for: "claude code price", in: BrowserState(), history).rows[0].detail == "Search Google")
    }

    @Test func aSiteIsSearchedAfterTab() throws {
        var s = Sample(tabs: 1)
        func find(_ key: String, _ typed: String) throws -> [Suggestion] {
            Suggestions(for: typed, on: try #require(SearchSite.named(key: key, s.state.settings)), in: s.state, history).rows
        }
        history.visit("https://habr.com/ru/articles/1/", title: "Маяки")
        #expect(offered("hab") == "habr.com", "known only from a visit")
        #expect(
            try find("site:habr.com", "свет & море")[0].search
                == "https://www.google.com/search?q=%D1%81%D0%B2%D0%B5%D1%82+%26+%D0%BC%D0%BE%D1%80%D0%B5+site%3Ahabr.com")
        #expect(try find("spotify", "low tide/50%")[0].search == "https://open.spotify.com/search/low%20tide%2F50%25")
        #expect(try find("claude", "why")[0].detail == "Ask Claude")

        // What is open there, what was visited there, and nothing from elsewhere.
        s.state.openTab("https://github.com/rust-lang/rust", title: "rust-lang/rust", in: s.space)
        history.visit("https://github.com/tokio-rs/tokio", title: "tokio: an async runtime")
        history.visit("https://gist.github.com/1", title: "A gist")
        history.visit("https://github.com/search?q=tokio", title: "Search tokio")
        history.visit("https://notgithub.com/tokio", title: "tokio elsewhere github.com")
        var rows = try find("gh", "")
        #expect(rows[0].title == "Open GitHub" && rows.count == 4)
        rows = try find("gh", "tokio")
        #expect(rows[0].detail == "Search GitHub" && rows.count == 2)
        #expect(try find("gh", "rust-lang/cargo")[0].page == "https://github.com/rust-lang/cargo")
        #expect(try find("gh", "and/or what")[0].search?.contains("search?q=") == true)
        // YouTube Music is a site of its own, not a part of YouTube.
        history.visit("https://music.youtube.com/watch?v=1", title: "A song")
        #expect(try find("yt", "").count == 1)
    }

    @Test func theUsersOwnSitesComeFirst() {
        var state = BrowserState()
        state.settings.sites = [OwnSite(name: "Tide Wiki", key: "tw", url: "https://wiki.example/find?q=%s")]
        for typed in ["tw", "tide", "wiki.ex"] { #expect(offered(typed, state) == "Tide Wiki") }
        #expect(Suggestions(for: "tw spring tide", in: state, history).rows[0].search == "https://wiki.example/find?q=spring+tide")
    }
}

extension Suggestion {
    fileprivate var search: String? { if case .search(let url) = action { url } else { nil } }
    fileprivate var opensTab: Bool { if case .show = action { true } else { false } }
}
