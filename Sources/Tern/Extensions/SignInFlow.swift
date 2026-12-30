import AppKit
import TernCore
import WebKit

/// Signs the user in to a service for an extension: a small window with the service's own page, which ends when that page
/// goes to the address made for the extension.
@available(macOS 15.4, *)
enum SignInFlow {
    static func run(_ details: JSON, for a: AddOn) async throws -> URL {
        guard let url = details.url.string.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme) else { throw Oops("Invalid URL.") }
        let core = Core.shared, asks = details.interactive.bool ?? false
        let t = WebTab(id: UUID().uuidString, core: core, profile: core.state.space(core.state.current)?.profile ?? "default", listed: false)
        let home = a.id.lowercased() + ".chromiumapp.org", (ends, ended) = AsyncStream.makeStream(of: URL?.self)
        let own = Set([home] + [URL(string: a.context?.baseURL.absoluteString ?? "")?.host()].compactMap(\.self))
        t.catches = { url in
            guard let host = url.host()?.lowercased(), own.contains(host) || host.hasSuffix(".extensions.allizom.org") else { return false }
            ended.yield(url)
            return true
        }
        t.load(url)
        // Without the user it may only pass through: someone signed in already gets there without seeing anything.
        let window = asks ? LittleTern.show(t, popup: NSSize(width: 520, height: 680)).window : nil
        let closing = window.map { w in
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in ended.yield(nil) }
        }
        let limit =
            asks
            ? nil
            : Task {
                try await Task.sleep(for: .seconds(details.timeoutMsForNonInteractive.double.map { min($0 / 1000, 60) } ?? 20))
                ended.yield(nil)
            }
        var first = ends.makeAsyncIterator()
        let end = await first.next() ?? nil
        limit?.cancel()
        if let closing { NotificationCenter.default.removeObserver(closing) }
        if let window, window.isVisible { window.close() }
        if !asks { t.stop() }
        guard let end else { throw Oops(asks ? "The user did not approve access." : "User interaction required.") }
        return end
    }
}
