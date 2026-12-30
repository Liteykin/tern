import SwiftUI
import TernCore
import WebKit

struct LinkCard: Equatable {
    let url: URL
    let at: CGPoint
    var title: String
    var text = ""
    var busy = true
}

/// Sums up what a link holds before it is opened: rest the pointer on it and hold Shift.
/// The page is fetched without cookies, so the site does not learn who asked. The Mac's own model reads it.
@MainActor final class LinkSummary: NSObject, WKScriptMessageHandler {
    static let shared = LinkSummary()
    static var isOn: Bool { Intelligence.isReady && Core.shared.state.settings.linkSummaries }
    private var task: Task<Void, Never>?
    /// The last few, so that going back to a link shows the same at once.
    private var kept: [(url: URL, title: String, text: String)] = []
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.timeoutIntervalForRequest = 8
        return URLSession(configuration: c)
    }()

    static let script = WKUserScript(
        source: """
            (() => {
              let over = null, timer = 0, told = false;
              const tell = m => webkit.messageHandlers.ternLink.postMessage(m);
              const stop = () => { clearTimeout(timer); if (told) { told = false; tell({}); } };
              const typing = () => { const a = document.activeElement; return a && (a.isContentEditable || /^(INPUT|TEXTAREA)$/.test(a.tagName)); };
              const start = () => { clearTimeout(timer); if (typing()) return; timer = setTimeout(() => {
                if (!over?.isConnected) return;
                const r = over.getBoundingClientRect(); told = true;
                tell({ url: over.href, text: over.innerText.trim().slice(0, 200), x: r.left, y: r.bottom }); }, 400); };
              addEventListener('mouseover', e => {
                if (!e.isTrusted) return;
                const a = e.composedPath().find(n => n.tagName === 'A' && /^https?:/.test(n.href)) || null;
                if (a === over) return;
                stop(); over = a; if (a && e.shiftKey) start(); }, { capture: true, passive: true });
              addEventListener('keydown', e => { if (!e.isTrusted || e.repeat) return; e.key === 'Shift' && over ? start() : stop(); }, true);
              addEventListener('keyup', e => { if (e.key === 'Shift') stop(); }, true);
              addEventListener('mousedown', stop, true);
              addEventListener('scroll', stop, { capture: true, passive: true });
            })()
            """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let web = m.webView, let win = (web.navigationDelegate as? WebTab)?.window, let b = m.body as? [String: Any] else { return }
        guard let link = (b["url"] as? String).flatMap({ URL(string: $0) }), let x = b["x"] as? Double, let y = b["y"] as? Double, Self.isOn else {
            return stop(in: win)
        }
        let p = web.convert(NSPoint(x: x * web.pageZoom, y: y * web.pageZoom), to: nil)
        show(link, named: b["text"] as? String ?? "", at: CGPoint(x: p.x, y: (web.window?.contentView?.bounds.height ?? 0) - p.y), in: win)
    }

    func show(_ url: URL, named name: String, at p: CGPoint, in win: WindowModel) {
        task?.cancel()
        if let k = kept.first(where: { $0.url == url }) {
            win.linkCard = LinkCard(url: url, at: p, title: k.title, text: k.text, busy: false)
            return
        }
        withAnimation(.snappy(duration: 0.16)) { win.linkCard = LinkCard(url: url, at: p, title: name.isEmpty ? url.host ?? "" : name) }
        task = Task {
            let page = await read(url)
            guard !Task.isCancelled, win.linkCard?.url == url else { return }
            guard let page, page.text.count > 80 else {
                win.linkCard?.text = "This page can only be read by opening it."
                win.linkCard?.busy = false
                return
            }
            if !page.title.isEmpty { win.linkCard?.title = page.title }
            var text = ""
            let show: (String) -> Void = {
                if !Task.isCancelled {
                    text = $0
                    win.linkCard?.text = $0
                }
            }
            do { try await Intelligence.summarize(page.text, show: show) } catch { show("The Mac’s model could not sum this up.") }
            guard !Task.isCancelled else { return }
            win.linkCard?.busy = false
            kept.append((url, win.linkCard?.title ?? page.title, text))
            if kept.count > 30 { kept.removeFirst() }
        }
    }
    func stop(in win: WindowModel) {
        task?.cancel()
        withAnimation(.easeOut(duration: 0.12)) { win.linkCard = nil }
    }

    private func read(_ url: URL) async -> PageText? {
        var ask = URLRequest(url: url)
        ask.setValue("text/html", forHTTPHeaderField: "Accept")
        guard let (data, answer) = try? await session.data(for: ask), let http = answer as? HTTPURLResponse, 200..<300 ~= http.statusCode,
            ["text/html", "application/xhtml+xml", "text/plain"].contains(http.mimeType ?? ""), data.count < 3_000_000
        else { return nil }
        let latin = ["iso-8859-1", "windows-1252"].contains(http.textEncodingName?.lowercased() ?? "")
        return PageText(html: (latin ? String(data: data, encoding: .windowsCP1252) : nil) ?? String(decoding: data, as: UTF8.self))
    }
}

struct LinkCardView: View {
    let card: LinkCard
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                SiteIcon(url: card.url, size: 14)
                Text(card.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                Spacer(minLength: 0)
                if card.busy { ProgressView().controlSize(.small) }
            }
            if !card.text.isEmpty { Text(card.text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true) }
            Text(card.url.host ?? "").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(14).frame(width: 340, alignment: .leading)
        .background(Surface(radius: 12)).shadow(color: .black.opacity(0.24), radius: 16, y: 6)
        .accessibilityElement(children: .combine)
    }
}
