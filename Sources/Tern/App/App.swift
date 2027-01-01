import AppKit
import AuthenticationServices
import CoreSpotlight
import Observation
import SwiftUI
import TernCore
import WebKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    static var shared: AppDelegate { NSApp.delegate as! AppDelegate }
    private var windows: [BrowserWindow] = []
    private var settings: NSWindow?
    private var waiting: [URL] = []
    private var ready = false
    private var sideways: Bool?
    private var speed: CGFloat = 0
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.mainMenu = MainMenu.build()
        NSApp.servicesProvider = Apple.shared
        Task {
            async let blocker: Void = Engine.prepareBlocker()
            if #available(macOS 15.4, *) { await Extensions.shared.loadAll() }
            await blocker
            if let base = ProcessInfo.processInfo.environment["TERN_SELF_TEST"] { return await SelfTest(base).run() }
            Core.shared.change { $0.sweep() }
            applySettings()
            Feeds.shared.start()
            if #available(macOS 15.4, *) { Extensions.shared.updateDaily() }
            Passkeys.ask()
            ready = true
            if waiting.isEmpty || windows.isEmpty { newWindow(nil) }
            waiting.forEach(openFromOutside)
            waiting = []
            if Core.shared.state.items.isEmpty, !Core.browserSources.isEmpty { windows.first?.model.overlay = .welcome }
        }
        // A loose schedule lets macOS wake the processor for several things at once.
        Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { _ in
            MainActor.assumeIsolated {
                Core.shared.change { $0.sweep() }
                if #available(macOS 15.4, *) { Extensions.shared.updateDaily() }
            }
        }.tolerance = 120
        // When memory runs short, every page out of sight goes to sleep.
        pressure.setEventHandler {
            MainActor.assumeIsolated {
                for window in AppDelegate.shared.windows { window.model.core.pool.trim(short: true) }
                for little in LittleTern.open { little.tab.dropBackPages() }
            }
        }
        pressure.activate()
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .scrollWheel, .mouseMoved, .leftMouseDown]) { [weak self] e in
            self?.intercept(e) ?? e
        }
    }

    /// Puts settings into effect that reach beyond the page.
    private var shortcuts = Core.shared.state.settings.shortcuts
    /// Set while Settings waits for a new shortcut to be pressed.
    var recorder: ((NSEvent) -> Void)?

    func applySettings() {
        let s = Core.shared.state.settings
        let look: NSAppearance? = s.appearance == "system" ? nil : NSAppearance(named: s.appearance == "dark" ? .darkAqua : .aqua)
        if NSApp.appearance?.name != look?.name { NSApp.appearance = look }
        if s.shortcuts != shortcuts {
            shortcuts = s.shortcuts
            NSApp.mainMenu = MainMenu.build()
        }
        Assistant.shared.listen(s.assistants != "off")
        Updates.shared.follow(s.updates)
        ICloudSync.shared.applySettings()
        Media.shared.listen(s.musicApps)
        for little in LittleTern.open { little.waitToClose() }
        if s.calendar { Task { _ = await Agenda.shared.start() } } else { Agenda.shared.stop() }
    }

    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        guard Core.shared.state.settings.confirmQuit, !windows.isEmpty, !Updates.shared.isRestarting else { return .terminateNow }
        let q = NSAlert()
        q.messageText = "Quit Tern?"
        q.informativeText = "Your tabs will be here when you come back."
        q.addButton(withTitle: "Quit")
        q.addButton(withTitle: "Cancel")
        return q.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ n: Notification) {
        for little in LittleTern.open { little.putAway(auto: false) }
        ICloudSync.shared.flushOnQuit()
        Core.shared.quit()
        if #available(macOS 15.4, *), !Extensions.shared.all.isEmpty { Extensions.shared.save() }
        Servers.shared.quit()
        Assistant.shared.listen(false)
        Updates.shared.settle()
    }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows v: Bool) -> Bool {
        // A Little Tern alone does not count: the Dock icon stands for the browser.
        if windows.isEmpty {
            newWindow(nil)
            return false
        }
        return true
    }
    func application(_ a: NSApplication, open urls: [URL]) {
        let web = urls.filter { ["http", "https", "file"].contains($0.scheme ?? "") }
        if ready { web.forEach(openFromOutside) } else { waiting += web }
    }

    /// Pages handed over from another device, tabs found with Spotlight, and macOS 26+ Credential Exchange imports.
    func application(_ a: NSApplication, continue activity: NSUserActivity, restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        if #available(macOS 26.0, *), activity.activityType == ASCredentialExchangeActivity {
            Task {
                do {
                    let count = try await Passwords.shared.importFromCredentialExchange(activity)
                    browserWindow(for: .shared).model.say(count == 0 ? "No passwords were imported." : "Imported \(count) logins from Apple Passwords.")
                } catch {
                    browserWindow(for: .shared).model.say("Credential import failed: \(error.localizedDescription)")
                }
            }
            return true
        }
        if activity.activityType == CSSearchableItemActionType, let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
            let space = Core.shared.state.space(showing: id)
        {
            let w = browserWindow(for: .shared)
            w.model.show(space: space.id)
            w.model.select(id)
            w.makeKeyAndOrderFront(nil)
            return true
        }
        guard let u = activity.webpageURL else { return false }
        application(a, open: [u])
        return true
    }
    func windowDidBecomeKey(_ n: Notification) {
        guard let w = (n.object as? BrowserWindow)?.model else { return }
        w.pageShown()
        if #available(macOS 15.4, *) { Extensions.shared.focused(w) }
    }

    /// Links from other apps follow the user's rules, or open in a Little Tern.
    func openFromOutside(_ url: URL) {
        let space = Core.shared.state.route(url.absoluteString)
        if space == nil, Core.shared.state.settings.outsideLinks == "mini" {
            LittleTern.open(url, core: .shared)
            return
        }
        let w = browserWindow(for: .shared)
        if let space { w.model.show(space: space) }
        w.model.open(url, .foreground)
        w.makeKeyAndOrderFront(nil)
    }

    // MARK: Windows

    var current: WindowModel? { (NSApp.keyWindow as? BrowserWindow ?? NSApp.mainWindow as? BrowserWindow)?.model }
    func model(for core: Core) -> WindowModel? { windows.last { $0.model.core === core }?.model }
    func browserWindow(for core: Core) -> BrowserWindow { windows.last { $0.model.core === core } ?? add(core) }

    @discardableResult private func add(_ core: Core) -> BrowserWindow {
        let w = BrowserWindow(core: core)
        w.delegate = self
        if let last = windows.last {
            w.setFrameOrigin(NSPoint(x: last.frame.minX + 26, y: last.frame.minY - 26))
        } else if !core.isPrivate {
            w.setFrameAutosaveName("Browser")
        }
        windows.append(w)
        if #available(macOS 15.4, *) { Extensions.shared.opened(w.model) }
        w.makeKeyAndOrderFront(nil)
        return w
    }
    /// The window that tabs belong to while no window shows them.
    var main: WindowModel? { windows.first { !$0.model.core.isPrivate }?.model }
    func openWindow() -> WindowModel { add(.shared).model }
    func windowWillClose(_ n: Notification) {
        if n.object as? NSWindow === settings {
            settings = nil
            return Memory.giveBack()
        }
        guard let w = n.object as? BrowserWindow else { return }
        windows.removeAll { $0 === w }
        if #available(macOS 15.4, *) { Extensions.shared.closed(w.model) }
        let core = w.model.core
        for t in w.model.shown { core.pool.existing(t.id)?.shown() }
        w.contentView = nil
        core.windows.remove(w.model)
        core.pool.trim()
        if core.isPrivate {
            for id in core.pool.live.keys { core.pool.unload(id) }
            Engine.forget(core)
        }
    }

    @objc func newWindow(_ s: Any?) { add(.shared) }
    @objc func newPrivateWindow(_ s: Any?) { add(Core()).model.overlay = .command(editing: false) }
    @objc func newLittleTern(_ s: Any?) { LittleTern.open(nil, core: little?.tab.core ?? current?.core ?? .shared) }
    @objc func checkForUpdates(_ s: Any?) { Updates.shared.ask() }
    var settingsTabs: SettingsTabs? { settings?.contentViewController as? SettingsTabs }
    @objc func showSettings(_ s: Any?) {
        if settings == nil {
            let w = NSWindow(contentViewController: SettingsTabs())
            w.toolbarStyle = .preference
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            settings = w
        }
        settings?.makeKeyAndOrderFront(nil)
    }

    // MARK: Menu actions

    private var little: LittleTern? { LittleTern.of(NSApp.keyWindow) }

    @objc func run(_ m: NSMenuItem) {
        if let name = m.representedObject as? String {
            let w = little?.model ?? current
            run(name, in: w, page: w?.page)
        }
    }
    func run(_ name: String, in current: WindowModel?, page: WebTab?) {
        switch name {
        case "back":
            page?.web.goBack()
            return
        case "forward":
            page?.web.goForward()
            return
        case "reload":
            page?.reload()
            return
        case "reload_origin":
            page?.reload(fromOrigin: true)
            return
        case "stop":
            page?.web.stopLoading()
            return
        case "zoom_in":
            if let w = page?.web { w.pageZoom = min(w.pageZoom + 0.1, 3) }
            return
        case "zoom_out":
            if let w = page?.web { w.pageZoom = max(w.pageZoom - 0.1, 0.4) }
            return
        case "zoom_reset":
            page?.web.pageZoom = 1
            return
        case "close":
            if let w = current, w.window?.isKeyWindow == true { w.closeCurrent() } else { NSApp.keyWindow?.performClose(nil) }
            return
        case "keep":
            if let l = LittleTern.of(current?.window) { l.keep() } else { current?.keepPreview() }
            return
        default: break
        }
        guard let w = current else {
            if ["new_tab", "address", "restore"].contains(name) {
                newWindow(nil)
                current?.overlay = .command(editing: false)
            }
            return
        }
        switch name {
        case "new_tab":
            w.splitTarget = nil
            w.overlay = w.overlay == .command(editing: false) && !w.isBlank ? nil : .command(editing: false)
        case "address":
            w.splitTarget = nil
            w.overlay = .command(editing: w.selected != nil || (w.lone != nil && !w.isBlank))
        case "copy_markdown": w.copyURL(markdown: true)
        case "find_next": w.find()
        case "find_previous": w.find(back: true)
        case "next_tab": w.step(tab: 1)
        case "previous_tab": w.step(tab: -1)
        case "next_space": w.step(space: 1)
        case "previous_space": w.step(space: -1)
        case "close_pane": if let i = w.focusedItem, w.selected?.isSplit == true { w.core.change { $0.unsplit(i.id) } }
        default: w.command(name)
        }
    }

    func validateMenuItem(_ m: NSMenuItem) -> Bool {
        let w = little?.model ?? current, page = w?.page, name = m.representedObject as? String
        if little != nil, let name, LittleTern.without.contains(name) { return false }
        switch name {
        case "back": return page?.canGoBack ?? false
        case "forward": return page?.canGoForward ?? false
        case "keep": return little.map { !$0.model.isBlank } ?? (current?.preview != nil)
        case "close_pane": return current?.selected?.isSplit ?? false
        case "copy_url", "copy_markdown", "print", "find", "reload": return page != nil
        default: return true
        }
    }

    /// Shortcuts a menu cannot express: ⌘1–9, ⌃1–9, holding ⌃ with Tab, and swiping between Spaces.
    private func intercept(_ e: NSEvent) -> NSEvent? {
        // No moves or clicks arrive during a drag, so one means the last drag is over.
        if e.type == .mouseMoved || e.type == .leftMouseDown {
            if e.type == .leftMouseDown { ChromeScroller.shared.stop() }
            if Drag.shared.id != nil, !Drag.shared.isPretend { withAnimation(.snappy(duration: 0.2)) { Drag.shared.end() } }
            return e
        }
        if e.type == .scrollWheel, !(e.window is BrowserWindow) {
            return ChromeScroller.shared.handle(e) ? nil : e
        }
        if e.type == .keyDown, let recorder {
            recorder(e)
            return nil
        }
        guard let w = (e.window as? BrowserWindow)?.model else { return e }
        let keys = e.modifierFlags.intersection([.command, .control, .option, .shift])
        switch e.type {
        case .flagsChanged:
            if !keys.contains(.control) { w.finishCycle() }
        case .keyDown:
            if e.keyCode == 48, keys.subtracting(.shift) == .control {
                w.cycleRecent(back: keys.contains(.shift))
                return nil
            }
            if let n = e.charactersIgnoringModifiers.flatMap({ Int($0) }), (1...9).contains(n) {
                if keys == .command {
                    w.select(number: n)
                    return nil
                }
                if keys == .control, w.core.state.spaces.indices.contains(n - 1) {
                    w.show(space: w.core.state.spaces[n - 1].id)
                    return nil
                }
            }
            if #available(macOS 15.4, *), !keys.subtracting(.shift).isEmpty, Extensions.shared.handles(e, in: w) { return nil }
            if e.keyCode == 53, keys.isEmpty, w.overlay == nil, w.preview != nil {
                w.closePreview()
                return nil
            }
            if e.keyCode == 53, keys.isEmpty, !w.marked.isEmpty {
                w.marked = []
                return nil
            }
            if e.keyCode == 53, keys.isEmpty, w.overlay == nil, w.library != nil, !(w.window?.firstResponder is WKWebView) {
                w.library = nil
                w.focusPage()
                return nil
            }
        case .scrollWheel:
            if w.sidebarShown || w.peeking || w.library != nil, (w.sidebarStart..<w.sidebarStart + w.sidebarWidth).contains(e.locationInWindow.x) {
                // The first movement decides whether this gesture scrolls the list or changes Space.
                if e.phase == .began {
                    sideways = nil
                    speed = 0
                }
                if e.phase == .ended || e.phase == .cancelled {
                    if sideways == true { w.endSwipe(speed: e.phase == .ended ? speed : 0) }
                    return sideways == true ? nil : e
                }
                if e.phase == .changed {
                    if sideways == nil { sideways = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) }
                    guard sideways == true else { return e }
                    speed = e.scrollingDeltaX
                    w.drag(by: e.scrollingDeltaX)
                    return nil
                }
                if !e.momentumPhase.isEmpty, sideways == true { return nil }
            }
            if ChromeScroller.shared.handle(e) { return nil }
        default: break
        }
        return e
    }
}

@main enum Main {
    @MainActor static func main() {
        // Agents start this same program with a command, and then nothing of the browser is set up.
        CommandLineTool()?.start()
        guard Core.claim() else { exit(0) }
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        NSApplication.shared.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { NSApplication.shared.run() }
    }
}
