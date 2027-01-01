import AppKit
import SwiftUI
import TernCore
import WebKit

/// Opening pages: here, in a tab, as a preview or in a Little Tern.
extension WindowModel {
    func select(_ id: String) {
        if core.state.items[id]?.isFolder == true {
            return withAnimation(.snappy(duration: 0.22)) {
                core.change { $0.items[id]?.folder?.open = !(core.state.items[id]?.folder?.open ?? false) }
            }
        }
        guard core.state.items[id] != nil else { return }
        closePreview()
        if id != selectedID { leave() }
        core.change { $0.select(id, in: spaceID) }
        let before = focusedItem?.id
        selection[spaceID] = core.state.split(holding: id)?.id ?? id
        focusedPane = core.state.items[id]?.isSplit == true ? nil : id
        focusPage()
        if let p = page { arrive(p) }
        if case .choose = login?.kind { login = nil }
        pageShown()
        core.pool.trim()
        if #available(macOS 15.4, *), !core.isPrivate, let now = focusedItem?.id, now != before { Extensions.shared.activated(now, before: before) }
    }

    /// Keeps a picture of the pages going out of sight, records when they were last seen, and floats a video that is still playing.
    private func leave() {
        for p in shown.compactMap({ core.pool.existing($0.id) }) {
            p.shown()
            p.takeThumbnail()
            if core.state.settings.autoPip, core.pool.playing.contains(p.id) { Task { if await p.pip(true) { floating.insert(p.id) } } }
        }
    }
    private func arrive(_ p: WebTab) {
        if floating.remove(p.id) != nil { Task { _ = await p.pip(false) } }
    }

    func goToMedia() {
        switch Media.shared.source {
        case .tab(let id):
            if let l = LittleTern.holding(id, in: core) { return l.window.bringForward() }
            if let home = core.state.home(of: id), home != spaceID { show(space: home) }
            select(id)
        case .app(let id):
            if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { NSWorkspace.shared.openApplication(at: u, configuration: .init()) }
        case nil: break
        }
    }

    func open(_ url: URL, _ how: Opening, from: WebTab? = nil) {
        if let lone {
            switch how {
            case .here: lone.load(url)
            case .foreground: inBrowser { $0.open(url, how) }
            case .background:
                AppDelegate.shared.browserWindow(for: core).model.open(url, how)
                say("Opened in \(space.title)")
            case .preview, .window: LittleTern.open(url, core: core)
            }
            return
        }
        switch how {
        case .here:
            if let p = page { p.load(url) } else { open(url, .foreground) }
        case .foreground, .background:
            let front = how == .foreground
            core.opener = from?.id
            defer { core.opener = nil }
            guard let id = core.change({ $0.openTab(url.absoluteString, in: spaceID, select: front) }) else { return }
            if front {
                select(id)
            } else {
                if let item = core.state.items[id] { _ = tab(item) }
                say("Opened in the background")
            }
        case .preview: showPreview(url)
        case .window: LittleTern.open(url, core: core)
        }
    }

    /// Wraps a page that WebKit made for us, such as `window.open`, in a new tab.
    func adopt(configuration c: WKWebViewConfiguration, _ how: Opening, from: WebTab) -> WKWebView? {
        if lone != nil {
            let t = WebTab(id: UUID().uuidString, core: core, profile: from.profile, listed: false, configuration: c)
            LittleTern.show(t)
            return t.web
        }
        core.opener = from.id
        defer { core.opener = nil }
        guard let id = core.change({ $0.openTab("about:blank", in: spaceID, select: how == .foreground) }) else { return nil }
        let t = WebTab(id: id, core: core, profile: from.profile, configuration: c)
        t.window = self
        core.pool.adopt(t)
        if how == .foreground { DispatchQueue.main.async { self.select(id) } }
        return t.web
    }

    func popup(configuration c: WKWebViewConfiguration, features f: WKWindowFeatures, from: WebTab) -> WKWebView {
        let t = WebTab(id: UUID().uuidString, core: core, profile: from.profile, listed: false, configuration: c)
        LittleTern.show(t, popup: NSSize(width: f.width?.doubleValue ?? 520, height: f.height?.doubleValue ?? 640))
        return t.web
    }

    func pageClosed(_ t: WebTab) {
        if t === preview { closePreview() } else if t.isListed { core.change { $0.archive(t.id) } } else { t.web.window?.close() }
    }

    func discard(_ t: WebTab) {
        if t === preview { return closePreview() }
        guard t.isListed else {
            t.web.window?.close()
            return
        }
        core.change { $0.discard(t.id) }
        core.pool.unload(t.id)
        if let next = selectedID { select(next) }
    }

    func showPreview(_ url: URL) {
        closePreview()
        turnPreview += 1
        let mine = turnPreview
        let t = WebTab(id: UUID().uuidString, core: core, profile: space.profile, listed: false)
        t.window = self
        t.load(url)
        // Making a page takes a moment, so it is over with before anything moves.
        DispatchQueue.main.async { if mine == self.turnPreview { self.preview = t } }
    }

    func closePreview() {
        turnPreview += 1
        guard let p = preview else { return }
        preview = nil
        // Taking a page apart is slow, so it waits until the page is out of sight.
        p.web.pauseAllMediaPlayback(completionHandler: nil)
        Glide.after { p.stop() }
        focusPage()
    }

    func keepPreview(split: Bool = false) {
        let beside = focusedItem?.id
        guard let p = preview, let id = take(p) else { return }
        turnPreview += 1
        preview = nil
        if split, let beside { join(beside, id) } else { select(id) }
        focusPage()
    }

    /// Makes a tab of a page from a preview or a Little Tern, just as it is: nothing loads again and nothing typed is lost.
    func take(_ t: WebTab) -> String? {
        guard let url = t.url, let id = core.change({ $0.openTab(url.absoluteString, title: t.title, in: spaceID) }) else { return nil }
        // A Space with other logins needs a page of its own.
        guard t.profile == space.profile else {
            t.stop()
            return id
        }
        let from = t.window, old = t.id
        t.list(as: id)
        t.window = self
        if #available(macOS 15.4, *), !core.isPrivate { Extensions.shared.listed(old, as: id, from: from) }
        return id
    }
}
