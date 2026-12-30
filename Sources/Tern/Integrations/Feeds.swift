import AppKit
import EventKit
import TernCore
import WebKit

/// Keeps feed folders up to date: when Tern comes to the front, and every ten minutes while it is there.
@MainActor @Observable final class Feeds: NSObject, URLSessionTaskDelegate {
    static let shared = Feeds()
    static let github = [
        ("author:@me is:pr", "Pull requests I opened"), ("review-requested:@me is:pr", "Pull requests waiting for my review"),
        ("assignee:@me is:issue", "Issues assigned to me"),
    ]
    @ObservationIgnored var githubSite = URL(string: "https://github.com")!
    /// Why a folder could not be filled, by folder.
    private(set) var trouble: [String: String] = [:]
    @ObservationIgnored private var last: [String: Date] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private lazy var session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)

    func start() {
        let c = NotificationCenter.default
        c.addObserver(self, selector: #selector(front), name: NSApplication.didBecomeActiveNotification, object: nil)
        c.addObserver(self, selector: #selector(back), name: NSApplication.didResignActiveNotification, object: nil)
        front()
    }
    @objc private func front() {
        refreshAll()
        guard timer == nil, !folders.isEmpty else { return }
        timer = .scheduledTimer(withTimeInterval: 600, repeats: true) { _ in MainActor.assumeIsolated { Feeds.shared.refreshAll() } }
        timer?.tolerance = 120
    }
    @objc private func back() {
        timer?.invalidate()
        timer = nil
    }
    private var folders: [Item] { Core.shared.state.items.values.filter { $0.folder?.feed != nil } }
    private func refreshAll() {
        for f in folders where Date().timeIntervalSince(last[f.id] ?? .distantPast) > 540 { Task { await refresh(f.id, in: .shared) } }
    }

    func refresh(_ id: String, in core: Core) async {
        guard let source = core.state.items[id]?.folder?.feed?.source else { return }
        last[id] = Date()
        do {
            let links = source.hasPrefix("github:") ? try await pulls(String(source.dropFirst(7)), core, id) : try await news(source)
            trouble[id] = nil
            core.change { $0.fill(id, with: Array(links.prefix(25))) }
        } catch { trouble[id] = (error as? Problem)?.text ?? error.localizedDescription }
    }

    struct Problem: Error { let text: String }

    private func fetch(_ r: URLRequest) async throws -> Data {
        let (data, reply) = try await session.data(for: r)
        let code = (reply as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Problem(text: "The site answered with an error (\(code)).") }
        return data
    }

    /// Reads GitHub's own search with the login the folder's Space already has.
    private func pulls(_ search: String, _ core: Core, _ id: String) async throws -> [Link] {
        let home = core.state.spaces.first { s in s.pinned.contains(id) || s.today.contains(id) }
        let cookies = await Engine.store(core: core, profile: home?.profile ?? "default").httpCookieStore.allCookies()
        var at = URLComponents(url: githubSite.appendingPathComponent("search"), resolvingAgainstBaseURL: false)!
        at.queryItems = [
            .init(name: "q", value: search + " is:open archived:false sort:updated-desc"),
            .init(name: "type", value: search.contains("is:pr") ? "pullrequests" : "issues"),
        ]
        var r = URLRequest(url: at.url!)
        let host = githubSite.host ?? ""
        let mine = cookies.filter { c in
            let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
            return host == d || (c.domain.hasPrefix(".") && host.hasSuffix(c.domain))
        }
        r.httpShouldHandleCookies = false
        for (k, v) in HTTPCookie.requestHeaderFields(with: mine) { r.setValue(v, forHTTPHeaderField: k) }
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        return try Self.readSearch(await fetch(r), site: githubSite)
    }

    static func readSearch(_ data: Data, site: URL) throws -> [Link] {
        guard let all = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let payload = all["payload"] as? [String: Any],
            let search = (payload["blackbirdSearchRoute"] ?? payload) as? [String: Any], let rows = search["results"] as? [[String: Any]]
        else { throw Problem(text: "GitHub’s answer could not be read.") }
        if search["logged_in"] as? Bool == false { throw Problem(text: "Sign in to GitHub in this Space to fill this folder.") }
        return rows.compactMap { r in
            guard let n = r["number"] as? Int, let repo = (r["repo"] as? [String: Any])?["repository"] as? [String: Any],
                let owner = repo["owner_login"] as? String, let name = repo["name"] as? String
            else { return nil }
            let isPull = !(((r["issue"] as? [String: Any])?["issue"] as? [String: Any])?["pull_request_id"] is NSNull)
            let kind = isPull ? "pull" : "issues"
            return Link(url: site.appendingPathComponent("\(owner)/\(name)/\(kind)/\(n)").absoluteString, title: plain(r["hl_title"] as? String ?? "#\(n)"))
        }
    }

    private func news(_ address: String) async throws -> [Link] {
        guard let u = URL(string: address), ["http", "https"].contains(u.scheme) else { throw Problem(text: "That is not a web address.") }
        let links = FeedReader.read(try await fetch(URLRequest(url: u)), from: u)
        guard !links.isEmpty else { throw Problem(text: "No news feed was found at that address.") }
        return links
    }

    nonisolated static func plain(_ html: String) -> String {
        let text = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&nbsp;", " "), ("&amp;", "&")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Cookies are only for the site they belong to, so a redirect elsewhere is not followed.
    nonisolated func urlSession(
        _ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest,
        completionHandler done: @escaping (URLRequest?) -> Void
    ) {
        done(newRequest.url?.host == task.originalRequest?.url?.host || task.originalRequest?.value(forHTTPHeaderField: "Cookie") == nil ? newRequest : nil)
    }
}

/// Reads RSS and Atom.
private final class FeedReader: NSObject, XMLParserDelegate {
    private var links: [Link] = [], url = "", title = "", text = "", inside = false
    static func read(_ data: Data, from: URL) -> [Link] {
        let r = FeedReader(), p = XMLParser(data: data)
        p.delegate = r
        p.parse()
        return r.links.compactMap { l in
            guard let u = URL(string: l.url, relativeTo: from), ["http", "https"].contains(u.scheme) else { return nil }
            return Link(url: u.absoluteString, title: l.title)
        }
    }
    func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        text = ""
        if e == "item" || e == "entry" { (inside, url, title) = (true, "", "") }
        if e == "link", inside, let h = a["href"], url.isEmpty || a["rel"] == "alternate" { url = h }
    }
    func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
    func parser(_ p: XMLParser, foundCDATA d: Data) { text += String(decoding: d, as: UTF8.self) }
    func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        guard inside else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if e == "title", title.isEmpty { title = Feeds.plain(t) }
        if e == "link", url.isEmpty { url = t }
        if e == "item" || e == "entry" {
            inside = false
            if !url.isEmpty { links.append(Link(url: url, title: title.isEmpty ? url : title)) }
        }
    }
}
