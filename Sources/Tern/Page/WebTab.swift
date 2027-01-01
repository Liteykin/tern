import AppKit
import CryptoKit
import Observation
import TernCore
import WebKit

/// How a link should open.
enum Opening { case here, foreground, background, preview, window }

/// One live page. The sidebar item outlives it: pages are created when shown
/// and put to sleep when they have not been used for a while.
@MainActor @Observable final class WebTab: NSObject, WKNavigationDelegate, WKUIDelegate {
    private(set) var id: String
    let web: WKWebView
    /// Which set of logins it uses. That is settled for good when the page is made.
    let profile: String
    /// Made by another page, as sign-in popups are.
    let isAdopted: Bool
    @ObservationIgnored weak var core: Core?
    @ObservationIgnored weak var window: WindowModel?
    var title = ""
    var url: URL?
    var loading = false
    var progress = 0.0
    var canGoBack = false
    var canGoForward = false
    var failure: String?
    @ObservationIgnored var lastShown = Date()
    @ObservationIgnored private var watchers: [NSKeyValueObservation] = []
    @ObservationIgnored private var titleTask: DispatchWorkItem?
    @ObservationIgnored private var lastCrash = Date.distantPast
    /// A page in the sidebar. Previews and Little Terns are not saved until kept.
    private(set) var isListed: Bool
    /// Set when the page has just come from another window, so that it can make an entrance.
    @ObservationIgnored var arrives = false

    /// The extension whose pages this shows, by the host of their addresses. Those need a web view of their own kind.
    let guest: String?
    /// Takes addresses that a page goes to, for those who wait for one. True means that it was taken.
    @ObservationIgnored var catches: ((URL) -> Bool)?

    init(id: String, core: Core, profile: String, listed: Bool = true, configuration: WKWebViewConfiguration? = nil, for url: URL? = nil) {
        self.id = id
        self.core = core
        isListed = listed
        isAdopted = configuration != nil
        self.profile = profile
        let own = configuration == nil && !core.isPrivate ? url.flatMap(Tern.extensionPages) : nil
        guest = own == nil ? nil : url?.host()
        let c = own ?? configuration ?? Engine.configuration(core: core, profile: profile)
        // A page opened by another page arrives sharing its opener's scripts. Give it its own.
        if configuration != nil {
            c.userContentController = Engine.contentController(core)
            Engine.unlockRefreshRate(on: c.preferences)
        }
        web = PageView(frame: .zero, configuration: c)
        super.init()
        watchSound()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.allowsMagnification = true
        web.isInspectable = true
        Engine.applyStyles(to: web, core.state.styles)
        watchers = [
            web.observe(\.title) { [weak self] w, _ in MainActor.assumeIsolated { self?.titled(w.title ?? "") } },
            web.observe(\.url) { [weak self] w, _ in MainActor.assumeIsolated { self?.moved(w.url) } },
            web.observe(\.isLoading) { [weak self] w, _ in MainActor.assumeIsolated { self?.isLoading(w.isLoading) } },
            web.observe(\.estimatedProgress) { [weak self] w, _ in MainActor.assumeIsolated { self?.progress = w.estimatedProgress } },
            web.observe(\.canGoBack) { [weak self] w, _ in MainActor.assumeIsolated { self?.canGoBack = w.canGoBack } },
            web.observe(\.canGoForward) { [weak self] w, _ in MainActor.assumeIsolated { self?.canGoForward = w.canGoForward } },
        ]
    }

    /// Gives a page from a preview or a Little Tern its place in the sidebar. The page itself carries on undisturbed.
    func list(as new: String) {
        guard let core, !isListed else { return }
        let sounds = core.pool.playing.contains(id)
        if sounds { core.pool.sound(id, on: false) }
        Media.shared.gone(id)
        (id, isListed, arrives) = (new, true, true)
        core.pool.adopt(self)
        if sounds { core.pool.sound(id, on: true) }
    }

    var isNote: Bool { core?.state.items[id]?.isNote ?? false }

    func loadNote(_ item: Item) {
        NoteEditor.attach(to: self)
        let text = core?.history.note(item.id) ?? ""
        web.loadHTMLString(item.isEasel ? Board.page(text) : NoteEditor.page(text), baseURL: nil)
    }

    private func isLoading(_ on: Bool) {
        loading = on
        if #available(macOS 15.4, *), core?.isPrivate == false { Extensions.shared.changed(id, .loading) }
    }

    /// Whether an address is for another kind of web view than this one.
    private func isForeign(_ url: URL) -> Bool { guest != (Tern.isExtension(url) && core?.isPrivate == false ? url.host() : nil) }

    func load(_ url: URL) {
        if isForeign(url), url.scheme != "about" { return replace(with: url) }
        failure = nil
        self.url = url
        if url.isFileURL {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            web.load(URLRequest(url: url))
        }
    }

    /// Pages of an extension and websites cannot follow each other in one web view, so the tab gets a new one.
    private func replace(with url: URL) {
        guard let core else { return }
        if isListed {
            core.pool.renew(id, at: url)
        } else {
            let little = LittleTern.holding(id, in: core)?.window
            LittleTern.show(WebTab(id: UUID().uuidString, core: core, profile: profile, listed: false, for: url), popup: web.bounds.size).tab.load(url)
            little?.close()
        }
    }

    func reload(fromOrigin: Bool = false) {
        if failure != nil || web.url == nil, let url { return load(url) }
        _ = fromOrigin ? web.reloadFromOrigin() : web.reload()
    }

    /// The process drawing this page, and what it holds in megabytes.
    var process: pid_t {
        web.responds(to: Selector(("_webProcessIdentifier"))) ? (web.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0 : 0
    }
    var footprint: Double { Self.footprint(of: process) }
    static func footprint(of process: pid_t) -> Double {
        var r = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &r) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(process, RUSAGE_INFO_V4, $0) }
        }
        return ok == 0 ? Double(r.ri_phys_footprint) / 1e6 : 100
    }
    /// WebKit keeps whole pages, each with its own process, so that going back is instant. Out of sight they are not worth it.
    @ObservationIgnored private(set) var hasBackPages = true
    func dropBackPages() {
        let drop = Selector(("_clearBackForwardCache"))
        if hasBackPages, web.responds(to: drop) { web.perform(drop) }
        hasBackPages = false
    }
    func shown() {
        lastShown = Date()
        hasBackPages = true
    }

    func stop() {
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        watchers = []
        web.removeFromSuperview()
    }

    private func titled(_ t: String) {
        guard !t.isEmpty, t != title, !isNote else { return }
        title = t
        // Some pages change their title many times a second.
        titleTask?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let core = self.core else { return }
            if self.isListed { core.change { $0.items[self.id]?.tab?.title = t } }
            Media.shared.refresh(self.id)
            if !core.isPrivate, let u = self.web.url?.absoluteString {
                core.history.retitle(u, t)
                if core === Core.shared { ICloudSync.shared.scheduleHistorySync() }
            }
        }
        titleTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func moved(_ u: URL?) {
        guard !isNote, let u, u != url || failure == nil else { return }
        // Until the new page reports a title, the old one still fits if the site is the same.
        let known = core?.state.items[id]
        let old = known?.url?.host == u.host ? known?.tab?.title ?? "" : ""
        url = u
        let t = web.title ?? ""
        if isListed {
            core?.change {
                $0.items[id]?.tab?.url = u.absoluteString
                $0.items[id]?.tab?.title = t.isEmpty ? old : t
            }
        }
    }

    // MARK: Navigation

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        func decide(_ policy: WKNavigationActionPolicy) { decisionHandler(policy, preferences) }
        guard let to = action.request.url else { return decide(.cancel) }
        if action.shouldPerformDownload { return decide(.download) }
        let scheme = to.scheme?.lowercased() ?? ""
        if action.targetFrame?.isMainFrame ?? true {
            if catches?(to) == true { return decide(.cancel) }
            if core?.isPrivate == false { Tern.quiet(preferences, for: to) }
            if isForeign(to), ["http", "https"].contains(scheme) || Tern.isExtension(to) {
                decide(.cancel)
                // Websites only get to the pages an extension shows to them. Its own pages go where they like.
                if guest != nil || Tern.isShown(to, by: web.url) { replace(with: to) }
                return
            }
        }
        guard ["http", "https", "about", "blob", "data", "file"].contains(scheme) || Tern.isExtension(to) else {
            decide(.cancel)
            // Only a click may leave the browser, so a page cannot launch apps by itself.
            if action.navigationType == .linkActivated { Engine.openElsewhere(to, from: webView.window) }
            return
        }
        if action.navigationType == .linkActivated {
            let how = opening(for: action, to: to)
            if how != .here {
                decide(.cancel)
                window?.open(to, how, from: self)
                return
            }
        }
        decide(.allow)
    }

    private func opening(for action: WKNavigationAction, to: URL) -> Opening {
        let keys = action.modifierFlags
        if keys.contains(.command) { return keys.contains(.shift) ? .foreground : .background }
        if action.buttonNumber == 4 { return .background }
        if keys.contains(.shift) { return .preview }
        // Kept tabs stay on their own site. Links elsewhere open on top of them.
        if isListed, action.targetFrame?.isMainFrame ?? true, core?.state.isKept(id) == true,
            let home = core?.state.items[id]?.tab?.home.flatMap({ URL(string: $0) }),
            Engine.site(home) != Engine.site(to)
        {
            return core?.state.settings.linkPreviews == false ? .foreground : .preview
        }
        return .here
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
    ) {
        let attached =
            (response.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") ?? false
        decisionHandler(attached || !response.canShowMIMEType ? .download : .allow)
    }

    func webView(_ w: WKWebView, navigationAction: WKNavigationAction, didBecome d: WKDownload) { downloaded(d) }
    func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse, didBecome d: WKDownload) { downloaded(d) }

    /// A tab opened only to fetch a file has nothing to show, so it goes away again.
    private func downloaded(_ d: WKDownload) {
        Downloads.shared.add(d)
        if web.backForwardList.currentItem == nil { DispatchQueue.main.async { self.window?.discard(self) } }
    }

    // These two WebKit calls are not in its public headers. Without them a page simply has no speaker icon.
    private static let soundKey = "_isPlayingAudio", muteCall = Selector(("_setPageMuted:"))
    @ObservationIgnored nonisolated(unsafe) private var tellsSound = false

    /// Silences the whole page, embedded players included.
    func applyMute() {
        guard web.responds(to: Self.muteCall), let on = core?.pool.muted.contains(id) else { return }
        typealias Call = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(web.method(for: Self.muteCall), to: Call.self)(web, Self.muteCall, on ? 1 : 0)
    }

    private func watchSound() {
        tellsSound = web.responds(to: Selector((Self.soundKey)))
        if tellsSound { web.addObserver(self, forKeyPath: Self.soundKey, context: nil) }
    }
    deinit { if tellsSound { web.removeObserver(self, forKeyPath: "_isPlayingAudio") } }

    override nonisolated func observeValue(forKeyPath key: String?, of: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        MainActor.assumeIsolated { core?.pool.sound(id, on: web.value(forKey: Self.soundKey) as? Bool == true) }
    }

    func webView(_ w: WKWebView, didStartProvisionalNavigation n: WKNavigation!) { failure = nil }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        if isNote {
            let board = core?.state.items[id]?.isEasel == true
            return w.evaluateJavaScript(board ? Board.script : NoteEditor.script, in: nil, in: .defaultClient) { _ in }
        }
        guard let core, let u = w.url, ["http", "https"].contains(u.scheme ?? "") else { return }
        if !core.isPrivate {
            core.history.visit(u.absoluteString, title: w.title ?? "")
            if core === Core.shared { ICloudSync.shared.scheduleHistorySync() }
            if #available(macOS 15.4, *) { Extensions.shared.visited(u, title: w.title ?? "") }
            PageMemory.shown(self)
        }
        Icons.shared.find(in: w, isPrivate: core.isPrivate)
        Passwords.shared.loaded(self)
        if window?.page === self { window?.pageShown() }
    }

    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError error: any Error) {
        let e = error as NSError
        // Cancelled loads and pages that turned into downloads are not failures.
        if e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && [102, 204].contains(e.code)) { return }
        if let failed = e.userInfo[NSURLErrorFailingURLErrorKey] as? URL { url = failed }
        failure = e.localizedDescription
    }

    func webViewWebContentProcessDidTerminate(_ w: WKWebView) {
        if Date().timeIntervalSince(lastCrash) > 10 { w.reload() } else { failure = "This page keeps crashing." }
        lastCrash = Date()
    }

    func webView(_ w: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?)
    {
        let space = challenge.protectionSpace
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest].contains(space.authenticationMethod),
            challenge.previousFailureCount < 3
        else { return (.performDefaultHandling, nil) }
        let alert = NSAlert()
        alert.messageText = "Sign in to \(space.host)"
        alert.informativeText = space.realm ?? ""
        let user = NSTextField(frame: NSRect(x: 0, y: 32, width: 240, height: 24))
        user.placeholderString = "Name"
        let pass = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        pass.placeholderString = "Password"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 56))
        box.subviews = [user, pass]
        alert.accessoryView = box
        alert.addButton(withTitle: "Sign In")
        alert.addButton(withTitle: "Cancel")
        guard await alert.show(on: w.window) == .alertFirstButtonReturn else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(user: user.stringValue, password: pass.stringValue, persistence: .forSession))
    }

    // MARK: Page requests

    func webView(
        _ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for action: WKNavigationAction,
        windowFeatures f: WKWindowFeatures
    ) -> WKWebView? {
        guard let window else { return nil }
        // Sized popups, such as sign-in windows, need a link back to this page.
        if f.width != nil || f.height != nil || action.request.url == nil || action.request.url?.absoluteString == "about:blank" {
            return window.popup(configuration: c, features: f, from: self)
        }
        let how: Opening = action.modifierFlags.contains(.command) ? .background : .foreground
        return window.adopt(configuration: c, how, from: self)
    }

    /// Set when an assistant has run its own script here, until another page loads.
    @ObservationIgnored var isScripted = false
    /// The frame Tern put a password into.
    @ObservationIgnored var filledIn: WKFrameInfo?
    /// Whether a password is in a field here, where a script could read it.
    func holdsPassword() async -> Bool {
        let look = "return [...(window.ternFilled || []), ...document.querySelectorAll('input[type=password]')].some(e => e.isConnected && e.value)"
        for f in filledIn.map({ [$0, nil] }) ?? [nil] {
            if (try? await web.callAsyncJavaScript(look, arguments: [:], in: f, contentWorld: .defaultClient)) as? Bool == true { return true }
        }
        filledIn = nil
        return false
    }
    func webView(_ w: WKWebView, didCommit n: WKNavigation!) {
        isScripted = false
        filledIn = nil
    }

    /// Whether the user has typed something here that would be lost if the page went to sleep.
    func holdsUnsentText() async -> Bool {
        if isNote { return false }
        let r =
            try? await web.callAsyncJavaScript(
                """
                return [...document.querySelectorAll('input, textarea')].some(e => !['hidden', 'submit', 'button', 'checkbox', 'radio'].includes(e.type) && e.value !== e.defaultValue)
                  || [...document.querySelectorAll('[contenteditable=""], [contenteditable=true]')].some(e => e.innerText.trim())
                """, arguments: [:], in: nil, contentWorld: .defaultClient) as? Bool
        return r ?? false
    }

    /// Opens WebKit's own inspector. It has no public call, so nothing happens if it is ever missing.
    func inspect() {
        let find = Selector(("_inspector"))
        guard web.responds(to: find), let tool = web.perform(find)?.takeUnretainedValue() as? NSObject, tool.responds(to: Selector(("show"))) else { return }
        tool.perform(Selector(("show")))
    }

    /// A small picture of the page for the sidebar's hover preview.
    func takeThumbnail() {
        guard web.window != nil, web.bounds.width > 0, !loading, failure == nil else { return }
        let c = WKSnapshotConfiguration()
        c.snapshotWidth = 280
        c.afterScreenUpdates = false
        web.takeSnapshot(with: c) { [weak self] image, _ in
            guard let self, let image = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let id = self.id, pool = self.core?.pool
            Task.detached(priority: .utility) {
                let small = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.7])
                await MainActor.run { pool?.thumbnails[id] = small }
            }
        }
    }

    func webViewDidClose(_ w: WKWebView) { window?.pageClosed(self) }

    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo) async {
        _ = await dialog(m, f).show(on: w.window)
    }

    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo) async -> Bool {
        let a = dialog(m, f)
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        return await a.show(on: w.window) == .alertFirstButtonReturn
    }

    func webView(
        _ w: WKWebView, runJavaScriptTextInputPanelWithPrompt m: String, defaultText: String?,
        initiatedByFrame f: WKFrameInfo
    ) async -> String? {
        let a = dialog(m, f)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultText ?? ""
        a.accessoryView = field
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        return await a.show(on: w.window) == .alertFirstButtonReturn ? field.stringValue : nil
    }

    private func dialog(_ message: String, _ frame: WKFrameInfo) -> NSAlert {
        let a = NSAlert()
        a.messageText = frame.securityOrigin.host.isEmpty ? "This page says" : "\(frame.securityOrigin.host) says"
        a.informativeText = String(message.prefix(2000))
        return a
    }

    func webView(_ w: WKWebView, runOpenPanelWith p: WKOpenPanelParameters, initiatedByFrame f: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = p.allowsMultipleSelection
        panel.canChooseDirectories = p.allowsDirectories
        guard let host = w.window else { return nil }
        return await panel.beginSheetModal(for: host) == .OK ? panel.urls : nil
    }

    func webView(
        _ w: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy f: WKFrameInfo,
        type: WKMediaCaptureType
    ) async -> WKPermissionDecision { .prompt }
}

/// A web view that takes the first click even when its window is in the background pane,
/// and glides mouse-wheel scrolling smoothly at the display's native refresh rate.
final class PageView: WKWebView {
    var onFocus: (() -> Void)?
    /// Where the menu was opened, in the page.
    private var clicked = NSPoint.zero
    private lazy var scroller = SmoothScroll(view: self) { [weak self] event in
        self?.forwardScroll(event)
    }
    private func forwardScroll(_ event: NSEvent) { super.scrollWheel(with: event) }
    override func scrollWheel(with event: NSEvent) {
        if !scroller.handle(event) { super.scrollWheel(with: event) }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { scroller.stop() }
    }
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        scroller.stop()
        super.willOpenMenu(menu, with: event)
        clicked = convert(event.locationInWindow, from: nil)
        // WebKit offers to copy a picture only where there is one.
        guard Intelligence.seesPictures, let n = menu.items.firstIndex(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierCopyImage" }) else { return }
        let i = NSMenuItem(title: "Describe Picture", action: #selector(describePicture), keyEquivalent: "")
        i.target = self
        menu.insertItem(i, at: n + 1)
    }
    @objc private func describePicture() { (navigationDelegate as? WebTab)?.window?.describePicture(at: clicked) }
    override func becomeFirstResponder() -> Bool {
        onFocus?()
        return super.becomeFirstResponder()
    }
    override func mouseDown(with event: NSEvent) {
        scroller.stop()
        onFocus?()
        super.mouseDown(with: event)
    }
    override func rightMouseDown(with event: NSEvent) {
        scroller.stop()
        super.rightMouseDown(with: event)
    }
    override func otherMouseDown(with event: NSEvent) {
        scroller.stop()
        super.otherMouseDown(with: event)
    }
    override func keyDown(with event: NSEvent) {
        scroller.stop()
        super.keyDown(with: event)
    }
}
