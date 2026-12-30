import Foundation
import TernCore

/// The web as Tern's self-test sees it: pages from a folder, downloads, a login cookie, a silent sound, feeds and MCP servers.
package struct TestSite: Sendable {
    package let pages: URL
    package let shop: TestShop?
    package init(pages: URL, shop: TestShop? = nil) { (self.pages, self.shop) = (pages, shop) }

    package func answer(_ request: WebServer.Request) -> WebServer.Response {
        let user = request.header("Cookie").split(separator: "; ").first { $0.hasPrefix("tern_test=") }?.dropFirst(10)
        if request.method == "POST" { return request.path.hasPrefix("/mcp/") ? tools(request) : .init("text/html", "<title>Signed in</title>") }
        if request.path.hasPrefix("/shop/") { return shop?.answer(request.path, request.query, base: "http://" + request.header("Host")) ?? .status(404) }
        switch request.path {
        // Signs in at once, as a service does that knows the visitor.
        case "/oauth": return .init("text/html", "<script>location = decodeURIComponent('\(request.query)') + '?code=42'</script>")
        case "/report.txt": return .init("text/plain", "tide table\n", headers: ["Content-Disposition": "attachment; filename=\"report.txt\""])
        case "/data.bin": return .init("application/octet-stream", Data((0..<3000).map { UInt8($0 % 3 + 1) }))
        case "/silence.wav": return .init("audio/wav", Self.silence(seconds: 20))
        case "/feed.xml": return .init("application/rss+xml", Self.news(Int(request.query) ?? 2))
        case "/atom.xml": return .init("application/atom+xml", Self.atom)
        case "/search": return .init("application/json", Self.github(request.query, isSignedIn: user != nil).encoded)
        case "/login": return .init("text/html", "<title>in</title>", headers: ["Set-Cookie": "tern_test=\(request.query); Max-Age=120; Path=/"])
        case "/whoami": return .init("text/html", "<title>\(user ?? "nobody")</title>")
        case "/slow.zip":
            var slow = WebServer.Response("application/zip", Data(count: 4_000_000))
            slow.pace = (10_000, .milliseconds(50))
            return slow
        // Only one of the sites has an icon. It goes by number, as macOS lets apps ask few local names without encryption.
        case "/favicon.ico" where request.header("Host").hasPrefix("127."): return .init("image/x-icon", Self.icon)
        default: return file(request.path)
        }
    }

    private func file(_ path: String) -> WebServer.Response {
        // Nothing outside the folder.
        guard !path.contains("..") else { return .status(404) }
        let file = pages.appending(path: path.hasSuffix("/") ? path + "index.html" : path)
        guard let body = try? Data(contentsOf: file) else { return .status(404) }
        let types = [
            "html": "text/html", "js": "text/javascript", "json": "application/json", "mp4": "video/mp4", "png": "image/png", "zip": "application/zip",
        ]
        return .init(types[file.pathExtension] ?? "application/octet-stream", body)
    }

    // MARK: MCP

    /// `/mcp/new` wants a token and the new headers, `/mcp/old` a session, and answers as a stream.
    private func tools(_ request: WebServer.Request) -> WebServer.Response {
        guard let message = try? JSON(parsing: request.body) else { return .status(400) }
        let method = message.method.string ?? ""
        if request.path == "/mcp/new" {
            let name = message.params.name.string ?? ""
            guard request.header("Authorization") == "Bearer open-sesame" else { return .status(401) }
            let isRight =
                request.header("Mcp-Method") == method && request.header("MCP-Protocol-Version") == StandInServer.newest && request.header("Mcp-Name") == name
            guard isRight, name != "add_task" || request.header("Mcp-Param-Title") == "=?base64?VMOkc2s=?=" else { return .status(400) }
            return .init("application/json", (StandInServer(.new).answer(message) ?? .null).encoded)
        }
        guard method != "server/discover", method == "initialize" || request.header("Mcp-Session-Id") == "s1" else { return .status(400) }
        guard let answer = StandInServer(.old).answer(message) else { return .status(202) }
        let notice: JSON = ["jsonrpc": "2.0", "method": "notifications/message", "params": ["data": "working"]]
        var stream = WebServer.Response(
            "text/event-stream; charset=utf-8", "event: message\r\ndata: \(notice)\r\n\r\ndata: \(answer)\n\n", headers: ["Mcp-Session-Id": "s1"])
        // In small pieces, and the stream stays open after the answer.
        stream.pace = (110, .milliseconds(1))
        stream.staysOpen = true
        return stream
    }

    // MARK: Files

    /// Numbers as files of the old PC world hold them.
    private static func bytes(_ numbers: UInt32...) -> Data {
        numbers.reduce(into: Data()) { data, n in withUnsafeBytes(of: n.littleEndian) { data.append(contentsOf: $0) } }
    }

    /// A sound file with nothing in it.
    private static func silence(seconds: UInt32) -> Data {
        let rate: UInt32 = 8000, size = rate * 2 * seconds
        return Data("RIFF".utf8) + bytes(36 + size) + Data("WAVEfmt ".utf8) + bytes(16, 1 | 1 << 16, rate, rate * 2, 2 | 16 << 16) + Data("data".utf8)
            + bytes(size) + Data(count: Int(size))
    }

    /// A plain blue square of 32 pixels, as an icon file that holds a bitmap.
    private static let icon: Data = {
        let side: UInt32 = 32, size = 40 + side * side * 4 + side * 4
        let picture = bytes(40, side, side * 2, 1 | 32 << 16, 0, 0, 0, 0, 0, 0) + Data((0..<(32 * 32)).flatMap { _ in [0xD0, 0x80, 0x20, 0xFF] as [UInt8] })
        return Data([0, 0, 1, 0, 1, 0, 32, 32, 0, 0, 1, 0, 32, 0]) + bytes(size, 22) + picture + Data(count: Int(size) - picture.count)
    }()

    private static func news(_ count: Int) -> String {
        let items = (1...count).reversed().map { "<item><title>Tides &amp;amp; time \($0)</title><link>/story/\($0)</link></item>" }.joined()
        return #"<?xml version="1.0"?><rss version="2.0"><channel><title>News</title><link>/</link>\#(items)</channel></rss>"#
    }

    private static let atom = """
        <?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>Log</title>
        <entry><title type="html"><![CDATA[<b>Fog</b> lifts]]></title><link rel="alternate" href="https://example.com/fog"/></entry></feed>
        """

    /// Shaped like the answer of github.com/search.
    private static func github(_ query: String, isSignedIn: Bool) -> JSON {
        func row(_ n: Int, _ title: String) -> JSON {
            [
                "number": .int(n), "hl_title": .string(title), "repo": ["repository": ["owner_login": "harbour", "name": "lights"]],
                "issue": ["issue": ["pull_request_id": query.contains("pullrequests") ? 5 : .null]],
            ]
        }
        return [
            "payload": ["blackbirdSearchRoute": ["results": [row(7, "Fix the <em>lamp</em> &amp; lens"), row(5, "Paint")], "logged_in": .bool(isSignedIn)]]
        ]
    }
}
