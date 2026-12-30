import AppKit
import TernCore
import WebKit

/// What extensions see of a tab. It stays the same while its page goes to sleep and wakes up again, so that extensions do not
/// lose track of it.
@available(macOS 15.4, *)
final class TabFace: NSObject, WKWebExtensionTab {
    fileprivate(set) var id: String
    /// The page of a preview or a Little Tern, which has no place in the sidebar.
    fileprivate weak var loose: WebTab?
    /// The tab with the page that opened it.
    fileprivate weak var opener: TabFace?
    fileprivate init(_ id: String, loose: WebTab? = nil) { (self.id, self.loose) = (id, loose) }

    private var core: Core { .shared }
    private var item: Item? { core.state.items[id] }
    var page: WebTab? { loose ?? core.pool.existing(id) }
    var win: WindowModel? {
        if let own = page?.window, own.window?.isVisible == true { return own }
        return AppDelegate.shared.main
    }
    private var gone: any Error { Oops("No such tab.") }

    func window(for c: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { win }
    func parentTab(for c: WKWebExtensionContext) -> (any WKWebExtensionTab)? { opener }
    func webView(for c: WKWebExtensionContext) -> WKWebView? { page?.web }
    func title(for c: WKWebExtensionContext) -> String? { page?.title ?? item?.tab?.title }
    func url(for c: WKWebExtensionContext) -> URL? { page?.url ?? item?.url }
    func isLoadingComplete(for c: WKWebExtensionContext) -> Bool { page?.loading != true }
    func isPinned(for c: WKWebExtensionContext) -> Bool { loose == nil && core.state.isKept(id) }
    func isSelected(for c: WKWebExtensionContext) -> Bool { win?.lone === page && page != nil || win?.shown.contains { $0.id == id } ?? false }
    func isPlayingAudio(for c: WKWebExtensionContext) -> Bool { core.pool.playing.contains(id) }
    func isMuted(for c: WKWebExtensionContext) -> Bool { core.pool.muted.contains(id) }
    func size(for c: WKWebExtensionContext) -> CGSize { page?.web.bounds.size ?? win?.window?.frame.size ?? .zero }
    func zoomFactor(for c: WKWebExtensionContext) -> Double { Double(page?.web.pageZoom ?? 1) }
    func shouldGrantPermissionsOnUserGesture(for c: WKWebExtensionContext) -> Bool { true }

    func setPinned(_ on: Bool, for c: WKWebExtensionContext) async throws { if on != isPinned(for: c), loose == nil { core.change { $0.togglePin(id) } } }
    func setMuted(_ on: Bool, for c: WKWebExtensionContext) async throws {
        guard on != isMuted(for: c) else { return }
        core.pool.toggleMute(id)
        Extensions.shared.changed(id, .muted)
    }
    func setZoomFactor(_ zoom: Double, for c: WKWebExtensionContext) async throws {
        page?.web.pageZoom = min(max(zoom, 0.3), 5)
        Extensions.shared.changed(id, .zoomFactor)
    }
    func activate(for c: WKWebExtensionContext) async throws {
        guard loose == nil else { return (page?.window?.window as? BareWindow)?.bringForward() ?? () }
        guard let win else { throw gone }
        if let home = core.state.home(of: id), home != win.spaceID { win.show(space: home) }
        win.select(id)
    }
    func setSelected(_ on: Bool, for c: WKWebExtensionContext) async throws { if on { try await activate(for: c) } }
    func close(for c: WKWebExtensionContext) async throws {
        if let loose { return loose.web.window?.close() ?? () }
        // Closing a kept tab only puts it away, and that is as far as an extension gets too.
        win?.close(id)
    }
    func loadURL(_ url: URL, for c: WKWebExtensionContext) async throws {
        guard loose == nil else { return page?.load(url) ?? () }
        guard let item else { throw gone }
        // An address that starts a sleeping tab has to be there before the tab wakes.
        if core.pool.existing(id) == nil { core.change { $0.items[id]?.tab?.url = url.absoluteString } }
        (win?.tab(item) ?? core.pool.tab(item, profile: "default")).load(url)
    }
    func reload(fromOrigin: Bool, for c: WKWebExtensionContext) async throws { page?.reload(fromOrigin: fromOrigin) }
    func goBack(for c: WKWebExtensionContext) async throws { page?.web.goBack() }
    func goForward(for c: WKWebExtensionContext) async throws { page?.web.goForward() }
    func duplicate(using t: WKWebExtension.TabConfiguration, for c: WKWebExtensionContext) async throws -> (any WKWebExtensionTab)? {
        guard let url = url(for: c), let win = AppDelegate.shared.main else { throw gone }
        return win.add(url, isActive: t.shouldBeActive)
    }
    func detectWebpageLocale(for c: WKWebExtensionContext) async throws -> Locale? {
        let text = try await page?.web.evaluateJavaScript("(document.body?.innerText ?? '').slice(0, 4000)", in: nil, contentWorld: .defaultClient) as? String
        return Languages.main(of: text ?? "").map(Locale.init(identifier:))
    }
    func takeSnapshot(using s: WKSnapshotConfiguration, for c: WKWebExtensionContext) async throws -> NSImage? {
        try await page?.web.takeSnapshot(configuration: s)
    }
}

/// The faces of all tabs.
@available(macOS 15.4, *)
struct Faces {
    private(set) var all: [String: TabFace] = [:]
    mutating func face(_ id: String) -> TabFace {
        if let known = all[id] { return known }
        let new = TabFace(id)
        all[id] = new
        return new
    }
    mutating func face(of t: WebTab) -> TabFace {
        let f = face(t.id)
        if !t.isListed { f.loose = t }
        return f
    }
    mutating func forget(_ id: String) -> TabFace? { all.removeValue(forKey: id) }
    /// A page from a preview or a Little Tern became a tab.
    mutating func list(_ old: String, as new: String) {
        guard let f = all.removeValue(forKey: old) else { return }
        (f.id, f.loose) = (new, nil)
        all[new] = f
    }
}

// MARK: Keeping WebKit informed

@available(macOS 15.4, *)
extension Extensions {
    /// Tells WebKit which tabs came, went or changed. It costs nothing while there are no extensions.
    func follow(_ now: BrowserState) {
        guard !running.isEmpty else {
            seen = nil
            return
        }
        let pages = now.pagesInOrder, kept = Set(pages.filter { now.isKept($0) })
        let new = Seen(tabs: Dictionary(uniqueKeysWithValues: pages.compactMap { id in now.items[id]?.tab.map { (id, $0) } }), kept: kept)
        guard let old = seen else {
            seen = new
            for id in pages { controller.didOpenTab(faces.face(id)) }
            return
        }
        guard new != old else { return }
        seen = new
        for (id, tab) in new.tabs {
            guard let before = old.tabs[id] else {
                if faces.all[id] == nil {
                    let f = faces.face(id)
                    f.opener = Core.shared.opener.flatMap { faces.all[$0] }
                    controller.didOpenTab(f)
                }
                continue
            }
            var what: WKWebExtension.TabChangedProperties = []
            if before.url != tab.url { what.insert(.URL) }
            if before.title != tab.title { what.insert(.title) }
            if old.kept.contains(id) != new.kept.contains(id) { what.insert(.pinned) }
            if !what.isEmpty { controller.didChangeTabProperties(what, for: faces.face(id)) }
        }
        for id in old.tabs.keys where new.tabs[id] == nil { if let f = faces.forget(id) { controller.didCloseTab(f, windowIsClosing: false) } }
        tellBookmarks(from: old, to: new)
    }
    struct Seen: Equatable {
        var tabs: [String: Item.Tab]
        var kept: Set<String>
    }

    func changed(_ id: String, _ what: WKWebExtension.TabChangedProperties) {
        guard !running.isEmpty, let f = faces.all[id] else { return }
        controller.didChangeTabProperties(what, for: f)
    }
    func activated(_ id: String, before: String?) {
        guard !running.isEmpty else { return }
        controller.didActivateTab(faces.face(id), previousActiveTab: before.map { faces.face($0) })
        for w in Core.shared.windows.allObjects { w.panelFollows() }
    }
    func opened(_ w: WindowModel) {
        guard !w.core.isPrivate else { return }
        controller.didOpenWindow(w)
        if let t = w.lone { controller.didOpenTab(faces.face(of: t)) }
    }
    func closed(_ w: WindowModel) {
        guard !w.core.isPrivate else { return }
        if let t = w.lone, !t.isListed, let f = faces.forget(t.id) { controller.didCloseTab(f, windowIsClosing: true) }
        controller.didCloseWindow(w)
    }
    func focused(_ w: WindowModel?) {
        guard !running.isEmpty, w?.core.isPrivate != true else { return }
        controller.didFocusWindow(w)
    }
    func listed(_ old: String, as new: String, from: WindowModel?) {
        guard faces.all[old] != nil else { return }
        faces.list(old, as: new)
        controller.didMoveTab(faces.face(new), from: 0, in: from)
    }
    func tell(_ event: String, _ args: JSON...) { for a in running where a.ears.hears(event) { a.ears.tell(event, list: args) } }
}

@available(macOS 15.4, *)
extension WindowModel: WKWebExtensionWindow {
    /// The tab an extension's button is about.
    var face: TabFace? {
        guard !core.isPrivate else { return nil }
        if let lone { return Extensions.shared.faces.face(of: lone) }
        return focusedItem.flatMap { $0.isTab ? Extensions.shared.faces.face($0.id) : nil }
    }
    /// Opens a page for an extension.
    @discardableResult func add(_ url: URL, isActive: Bool) -> TabFace? {
        guard let id = core.change({ $0.openTab(url.absoluteString, in: spaceID) }) else { return nil }
        if isActive { select(id) } else if let item = core.state.items[id] { _ = tab(item) }
        return Extensions.shared.faces.face(id)
    }

    func tabs(for c: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        if let face, lone != nil { return [face] }
        return core.state.pagesInOrder.map { Extensions.shared.faces.face($0) }.filter { $0.win === self }
    }
    func activeTab(for c: WKWebExtensionContext) -> (any WKWebExtensionTab)? { face }
    func windowType(for c: WKWebExtensionContext) -> WKWebExtension.WindowType { lone == nil ? .normal : .popup }
    func windowState(for c: WKWebExtensionContext) -> WKWebExtension.WindowState {
        guard let window else { return .normal }
        return window.isMiniaturized ? .minimized : window.styleMask.contains(.fullScreen) ? .fullscreen : window.isZoomed ? .maximized : .normal
    }
    func setWindowState(_ state: WKWebExtension.WindowState, for c: WKWebExtensionContext) async throws {
        guard let window else { return }
        switch state {
        case .minimized: window.miniaturize(nil)
        case .fullscreen: if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        case .maximized: if !window.isZoomed { window.zoom(nil) }
        default:
            if window.isMiniaturized { window.deminiaturize(nil) }
            if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        }
    }
    func isPrivate(for c: WKWebExtensionContext) -> Bool { core.isPrivate }
    func screenFrame(for c: WKWebExtensionContext) -> CGRect { window?.screen?.frame ?? .null }
    func frame(for c: WKWebExtensionContext) -> CGRect { window?.frame ?? .null }
    func setFrame(_ f: CGRect, for c: WKWebExtensionContext) async throws {
        guard let window else { return }
        let now = window.frame
        // What an extension leaves out arrives as not a number.
        func pick(_ new: CGFloat, _ old: CGFloat) -> CGFloat { new.isFinite ? new : old }
        let size = CGSize(width: max(pick(f.width, now.width), window.minSize.width), height: max(pick(f.height, now.height), window.minSize.height))
        window.setFrame(CGRect(origin: CGPoint(x: pick(f.minX, now.minX), y: pick(f.minY, now.minY)), size: size), display: true)
    }
    func focus(for c: WKWebExtensionContext) async throws { (window as? BareWindow)?.bringForward() }
    func close(for c: WKWebExtensionContext) async throws { window?.close() }
}
