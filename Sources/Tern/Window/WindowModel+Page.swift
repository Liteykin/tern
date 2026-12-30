import AppKit
import TernCore
import UniformTypeIdentifiers
import WebKit

/// What can be done with the page on screen: finding, copying, capturing, saving and printing.
extension WindowModel {
    func find(back: Bool = false) {
        guard let w = page?.web, !findText.isEmpty else { return findMissed = false }
        let c = WKFindConfiguration()
        c.backwards = back
        c.wraps = true
        w.find(findText, configuration: c) { [weak self] r in self?.findMissed = !r.matchFound }
    }

    /// Replaces every match in the note on screen.
    func replace(with new: String) {
        guard let p = page, p.isNote, !findText.isEmpty else { return }
        Task {
            let n =
                try? await p.web.callAsyncJavaScript(
                    """
                    const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), look = new RegExp(from.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&'), 'gi');
                    let n = 0, t; while (t = walk.nextNode()) { if (t.parentElement.closest('nav, style')) continue; const v = t.data.replace(look, () => (n++, to)); if (v !== t.data) t.data = v; }
                    if (n) document.body.dispatchEvent(new Event('input', { bubbles: true })); return n;
                    """, arguments: ["from": findText, "to": new], in: nil, contentWorld: .defaultClient) as? Int
            say(n ?? 0 == 0 ? "No matches" : n == 1 ? "1 replaced" : "\(n ?? 0) replaced")
        }
    }

    func copyURL(markdown: Bool = false) {
        guard let p = page, let u = p.url?.absoluteString else { return }
        Self.clipboard.clearContents()
        Self.clipboard.setString(markdown ? "[\(p.title)](\(u))" : u, forType: .string)
        say(markdown ? "Copied as Markdown" : "Link copied")
    }

    /// Copies the page as an image: all that is visible, or an area given in the window's own coordinates.
    func capture(_ area: CGRect? = nil) {
        capturing = false
        guard let root = window?.contentView else { return }
        let pages = shown.compactMap { core.pool.existing($0.id)?.web }.filter { $0.window != nil }
        func place(_ r: CGRect, in web: NSView) -> CGRect {
            web.convert(NSRect(x: r.minX, y: root.bounds.height - r.maxY, width: r.width, height: r.height), from: nil).intersection(web.bounds)
        }
        let web =
            area.flatMap { r in pages.max { a, b in place(r, in: a).width * place(r, in: a).height < place(r, in: b).width * place(r, in: b).height } }
            ?? page?.web
        guard let web else { return }
        let c = WKSnapshotConfiguration()
        if let area {
            let r = place(area, in: web)
            guard !r.isEmpty else { return say("Choose part of the page") }
            c.rect = r
        }
        Task {
            var image = try? await web.takeSnapshot(configuration: c)
            if image == nil {
                // A covered window does not draw again, so use what it last drew.
                c.afterScreenUpdates = false
                image = try? await web.takeSnapshot(configuration: c)
            }
            guard let image else { return say("Could not capture this page") }
            Self.clipboard.clearContents()
            Self.clipboard.writeObjects([image])
            say(area == nil ? "Page image copied" : "Area copied")
        }
    }

    func copyQuote() {
        guard let p = page, let u = p.url?.absoluteString else { return }
        Task {
            let picked = (try? await p.web.evaluateJavaScript("String(getSelection())")) as? String ?? ""
            guard !picked.isEmpty else { return say("Select some text first") }
            Self.clipboard.clearContents()
            Self.clipboard.setString("“\(picked)”\n\(u)", forType: .string)
            say("Quote copied")
        }
    }

    func savePage() {
        guard let p = page, let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.webArchive]
        panel.nameFieldStringValue = p.title.replacingOccurrences(of: "/", with: "-")
        panel.beginSheetModal(for: window) { r in
            guard r == .OK, let file = panel.url else { return }
            p.web.createWebArchiveData { result in
                do {
                    try result.get().write(to: file)
                    self.say("Page saved")
                } catch { self.say("Could not save this page") }
            }
        }
    }

    func viewSource() {
        guard let p = page else { return }
        Task {
            guard let html = (try? await p.web.evaluateJavaScript("document.documentElement.outerHTML")) as? String else { return }
            let safe = html.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            let t = WebTab(id: UUID().uuidString, core: core, profile: space.profile, listed: false)
            t.web.loadHTMLString(
                "<title>Source</title><meta name=color-scheme content='light dark'><pre style='font:12px/1.5 ui-monospace;white-space:pre-wrap'>\(safe)</pre>",
                baseURL: nil)
            LittleTern.show(t)
        }
    }

    /// Lets the user click something on the page and returns a selector for it.
    func pickElement() async -> String? {
        try? await page?.web.callAsyncJavaScript(
            """
            return await new Promise(done => {
              let last; const mark = e => { if (last) last.style.outline = ''; last = e; if (e) e.style.outline = '2px solid #BF5B45'; };
              const over = e => mark(e.target);
              const end = r => { mark(null); removeEventListener('mouseover', over, true); removeEventListener('click', hit, true); removeEventListener('keydown', key, true); done(r); };
              const key = e => { if (e.key === 'Escape') end(null); };
              const hit = e => { e.preventDefault(); e.stopImmediatePropagation(); const parts = [];
                for (let n = e.target; n && n !== document.body && parts.length < 5; n = n.parentElement) {
                  if (n.id) { parts.unshift('#' + CSS.escape(n.id)); break; }
                  const same = n.parentElement ? [...n.parentElement.children].filter(c => c.tagName === n.tagName) : [n];
                  parts.unshift(n.tagName.toLowerCase() + (same.length > 1 ? `:nth-of-type(${same.indexOf(n) + 1})` : '')); }
                end(parts.join(' > ')); };
              addEventListener('mouseover', over, true); addEventListener('click', hit, true); addEventListener('keydown', key, true); });
            """, arguments: [:], in: nil, contentWorld: .defaultClient) as? String
    }

    func printPage() {
        guard let w = page?.web, let window else { return }
        let op = w.printOperation(with: .shared)
        op.view?.frame = w.bounds
        op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
}
