import AppKit
import TernCore
import WebKit

/// What the suites share. All but the first use an ordinary window, because private ones leave some things out.
extension SelfTest {
    func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    func ask(_ t: WebTab?, _ js: String) async -> String {
        (try? await t?.web.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page)) as? String ?? ""
    }
    func ready(_ t: WebTab?) async { for _ in 0..<50 where t?.loading != false || t?.web.url == nil { await pause(100) } }
    func colour(_ win: NSWindow) -> [CGFloat] {
        guard let v = win.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return [] }
        v.cacheDisplay(in: v.bounds, to: rep)
        let s = CGFloat(rep.pixelsWide) / v.bounds.width
        guard let c = rep.colorAt(x: Int(4 * s), y: Int(v.bounds.height / 2 * s))?.usingColorSpace(.deviceRGB) else { return [] }
        return [c.redComponent, c.greenComponent, c.blueComponent]
    }
    /// Moves the pointer for the window's own content, without touching the real one.
    func hover(_ win: BrowserWindow, _ x: CGFloat, _ y: CGFloat) async {
        if let e = NSEvent.mouseEvent(
            with: .mouseMoved, location: NSPoint(x: x, y: win.frame.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        {
            // Scrolling lists are views of their own, so tell every view under the point that follows the pointer.
            var v = win.contentView?.hitTest(e.locationInWindow)
            while let here = v {
                if !here.trackingAreas.isEmpty { here.mouseMoved(with: e) }
                v = here.superview
            }
            win.mouseMoved(with: e)
        }
        await pause(80)
    }
    /// An ordinary window with one page open.
    func stage() async -> (Core, BrowserWindow, WindowModel, String, URL, String) {
        WindowModel.clipboard = NSPasteboard(name: .init("tern-self-test-\(ProcessInfo.processInfo.processIdentifier)"))
        let core = Core.shared, win = AppDelegate.shared.browserWindow(for: core), w = win.model
        let site = "http://localhost:\(base)", page = URL(string: site + "/details.html")!
        win.actsAsKey = true
        for p in ["default", "self-test-profile"] {
            await Engine.store(core: core, profile: p).removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        }
        w.open(page, .foreground)
        await ready(w.page)
        return (core, win, w, site, page, w.selectedID ?? "")
    }
    func leave() {
        for t in Core.shared.pool.live.keys { Core.shared.pool.unload(t) }
        finish()
    }

    /// Turns the toolbar off, so that rows sit where they do on any other site.
    func plainSidebar(_ core: Core) async {
        var s = core.state.settings
        s.localToolbar = false
        core.save(s)
        try? await Task.sleep(for: .milliseconds(150))
    }

    /// The favourites block sits above the list in ordinary windows, even when it is empty.
    func pinnedOffset(_ w: WindowModel) -> CGFloat { w.core.isPrivate ? 0 : 22 }
}
