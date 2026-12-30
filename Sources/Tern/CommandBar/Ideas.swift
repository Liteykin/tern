import SwiftUI

/// Asks the chosen search engine how a search might continue. Off unless the user turns it on.
enum Ideas {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.timeoutIntervalForRequest = 3
        return URLSession(configuration: c)
    }()
    static let places = [
        "google": "https://suggestqueries.google.com/complete/search?client=firefox", "ddg": "https://duckduckgo.com/ac/?type=list",
        "bing": "https://www.bing.com/osjson.aspx?form=osd", "ecosia": "https://ac.ecosia.org/autocomplete?type=list",
        "kagi": "https://kagi.com/api/autosuggest?v=1",
        "yt": "https://suggestqueries.google.com/complete/search?client=firefox&ds=yt",
        "ytm": "https://suggestqueries.google.com/complete/search?client=firefox&ds=yt",
    ]
    static func fetch(_ text: String, engine: String) async -> [String] {
        guard var c = places[engine].flatMap({ URLComponents(string: $0) }) else { return [] }
        c.queryItems = (c.queryItems ?? []) + [URLQueryItem(name: engine == "bing" ? "query" : "q", value: text)]
        guard let u = c.url, let (data, _) = try? await session.data(from: u) else { return [] }
        return read(data)
    }
    /// The common format: the words typed, then a list.
    static func read(_ data: Data) -> [String] {
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        return ((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [Any])?.dropFirst().first as? [String] ?? []
    }
}
