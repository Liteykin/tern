import AppKit
import TernCore
import WebKit

/// Measures how smoothly things move: `swift run dev test motion`. Not one of the usual suites, because a busy Mac changes the numbers.
extension SelfTest {
    /// Watches the main thread and the screen's refreshes while something moves.
    @MainActor private final class Watch: NSObject {
        private var link: CADisplayLink?, observer: CFRunLoopObserver?
        private var woke = CACurrentMediaTime(), last = 0.0
        private(set) var blocks: [Double] = [], missed = 0, frames = 0, period = 1.0 / 60
        var tick: (() -> Void)?
        init(_ win: NSWindow) {
            super.init()
            observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity([.afterWaiting, .beforeWaiting]).rawValue, true, 0) { [weak self] _, a in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if a == .afterWaiting { self.woke = CACurrentMediaTime() } else { self.blocks.append((CACurrentMediaTime() - self.woke) * 1000) }
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            link = win.contentView?.displayLink(target: self, selector: #selector(frame))
            link?.preferredFrameRateRange = Glide.frameRateRange(for: win.contentView)
            link?.add(to: .main, forMode: .common)
        }
        @objc private func frame(_ l: CADisplayLink) {
            period = l.targetTimestamp - l.timestamp
            if last > 0 { missed += max(0, Int(((l.timestamp - last) / period).rounded()) - 1) }
            last = l.timestamp
            frames += 1
            tick?()
        }
        func stop() {
            link?.invalidate()
            CFRunLoopObserverInvalidate(observer)
        }
    }

    /// Pictures of the window as the screen shows it, taken in the background while something moves.
    private nonisolated final class Camera: @unchecked Sendable {
        private typealias Shoot = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        private static let shoot = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage").map { unsafeBitCast($0, to: Shoot.self) }
        private let window: UInt32, band: CGRect
        private(set) var frames: [(at: Double, light: [Float])] = []
        private let done = DispatchSemaphore(value: 0)
        private var on = true
        @MainActor init(_ win: NSWindow, _ band: CGRect) {
            window = UInt32(win.windowNumber)
            self.band = band
        }
        func start() {
            DispatchQueue.global(qos: .userInteractive).async { [self] in
                while on {
                    let at = CACurrentMediaTime()
                    guard let image = Self.shoot?(.null, 8, window, 1 | 16)?.takeRetainedValue(), let part = image.cropping(to: band) else { break }
                    frames.append((at, Self.columns(part)))
                }
                done.signal()
            }
        }
        func stop() {
            on = false
            done.wait()
        }
        /// The brightness of each column.
        private static func columns(_ i: CGImage) -> [Float] {
            let w = i.width, h = i.height
            var grey = [UInt8](repeating: 0, count: w * h)
            CGContext(data: &grey, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?
                .draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
            return (0..<w).map { x in (0..<h).reduce(Float(0)) { $0 + Float(grey[$1 * w + x]) } / Float(h) }
        }
        /// How many different pictures there were, the longest one stood still, and the time until the first change.
        func report(since t0: Double, lasting: Double) -> String {
            var changes: [Double] = [], last: [Float]?
            for f in frames {
                if let l = last, zip(l, f.light).contains(where: { abs($0 - $1) > 0.05 }) { changes.append(f.at) }
                last = f.light
            }
            let moving = changes.filter { $0 >= t0 && $0 <= t0 + lasting }, seen = frames.filter { $0.at >= t0 && $0.at <= t0 + lasting }.count
            let still = zip(moving, moving.dropFirst()).map { $1 - $0 }.max() ?? 0
            return String(
                format: "%3d of %3d pictures differ, first after %4.0f ms, longest pause %4.0f ms", moving.count, seen, ((moving.first ?? t0) - t0) * 1000,
                still * 1000)
        }
    }

    func motion() async {
        let (core, win, w, site, _, _) = await stage()
        win.setFrame(NSRect(x: 80, y: 80, width: 1280, height: 820), display: true)
        win.orderFrontRegardless()
        // A sidebar with plenty in it, and two Spaces.
        let other = core.change { $0.add(Space(title: "Other", icon: "star", tint: 3)) }
        for s in [w.spaceID, other] { for n in 0..<30 { _ = core.change { $0.openTab(site + "/second.html?\(s.prefix(3))\(n)", in: s) } } }
        let folder = core.change { $0.newFolder("Folder", in: w.spaceID) } ?? "", home = w.spaceID, rows = core.state.space(home)?.today ?? []
        for id in rows.suffix(8) { core.change { $0.move(id, to: .folder(folder), at: 0) } }
        w.open(URL(string: site + "/assistant.html")!, .foreground)
        for _ in 0..<50 where w.page?.loading != false { try? await Task.sleep(for: .milliseconds(100)) }
        if let e = core.state.items[rows[0]] { _ = w.tab(e) }
        try? await Task.sleep(for: .seconds(1))
        _ = try? await w.page?.web.callAsyncJavaScript(
            "window.sizes = 0; addEventListener('resize', () => sizes++)", arguments: [:], in: nil, contentWorld: .page)
        print("window on screen: \(win.occlusionState.contains(.visible)), \(win.screen?.maximumFramesPerSecond ?? 0) Hz")
        print("what".padding(toLength: 26, withPad: " ", startingAt: 0), "longest block  blocks over budget  missed frames  page resizes")

        func measure(_ what: String, _ settle: Int = 450, _ go: (Watch) -> Void) async {
            let before = try? await w.page?.web.callAsyncJavaScript("return window.sizes ?? 0", arguments: [:], in: nil, contentWorld: .page) as? Int
            let watch = Watch(win)
            try? await Task.sleep(for: .milliseconds(60))
            go(watch)
            try? await Task.sleep(for: .milliseconds(settle))
            watch.stop()
            let after = try? await w.page?.web.callAsyncJavaScript("return window.sizes ?? 0", arguments: [:], in: nil, contentWorld: .page) as? Int
            let budget = watch.period * 1000
            print(
                what.padding(toLength: 26, withPad: " ", startingAt: 0),
                String(
                    format: "%8.1f ms %12d of %d %12d of %d %10d", watch.blocks.max() ?? 0, watch.blocks.filter { $0 > budget }.count, watch.blocks.count,
                    watch.missed, watch.frames + watch.missed, (after ?? 0) - (before ?? 0)))
            try? await Task.sleep(for: .milliseconds(120))
        }
        if let what = ProcessInfo.processInfo.environment["TERN_MOTION"] {
            // One movement over and over, for a profiler to look at.
            print("ready")
            let end = Date().addingTimeInterval(7)
            while Date() < end {
                switch what {
                case "space": w.show(space: w.spaceID == home ? other : home)
                case "bar": w.overlay = w.overlay == nil ? .command(editing: false) : nil
                case "preview": if w.preview == nil { w.showPreview(URL(string: site + "/second.html?preview")!) } else { w.closePreview() }
                default: w.toggleSidebar()
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
            return leave()
        }
        // What reaches the screen, whatever the app itself is busy with.
        let strip = CGRect(x: 0, y: 200, width: 700, height: 300)
        func film(_ what: String, _ go: () -> Void) async {
            let camera = Camera(win, strip)
            camera.start()
            try? await Task.sleep(for: .milliseconds(120))
            let t0 = CACurrentMediaTime()
            go()
            let busy = (CACurrentMediaTime() - t0) * 1000
            try? await Task.sleep(for: .milliseconds(500))
            camera.stop()
            print(
                "on screen:", what.padding(toLength: 20, withPad: " ", startingAt: 0), camera.report(since: t0, lasting: 0.24),
                String(format: "(call took %.0f ms)", busy))
            try? await Task.sleep(for: .milliseconds(700))
        }
        await film("nothing") {}
        await film("hide sidebar") { w.toggleSidebar() }
        await film("peek") { w.peek(true) }
        await film("stop peeking") { w.peek(false) }
        await film("show sidebar") { w.toggleSidebar() }
        await film("next Space") { w.show(space: other) }
        await film("Space back") { w.show(space: home) }
        await film("command bar") { w.overlay = .command(editing: false) }
        await film("close bar") { w.dismiss() }
        await film("next Space, app busy") {
            w.show(space: other)
            Thread.sleep(forTimeInterval: 0.25)
        }
        await film("back, app busy") {
            w.show(space: home)
            Thread.sleep(forTimeInterval: 0.25)
        }
        await film("preview") { w.showPreview(URL(string: site + "/second.html?film")!) }
        await film("close preview") { w.closePreview() }
        await film("open folder") { w.select(folder) }
        await film("close folder") { w.select(folder) }
        await film("hide, app busy") {
            w.toggleSidebar()
            Thread.sleep(forTimeInterval: 0.25)
        }
        await film("show, app busy") {
            w.toggleSidebar()
            Thread.sleep(forTimeInterval: 0.25)
        }
        let hz = max(60, win.screen?.maximumFramesPerSecond ?? 60)
        for round in 1...2 {
            print(String(format: "round %d, budget at %d Hz is %.1f ms", round, hz, 1000.0 / Double(hz)))
            await measure("nothing") { _ in }
            await measure("hide sidebar") { _ in w.toggleSidebar() }
            await measure("peek at sidebar") { _ in w.peek(true) }
            await measure("stop peeking") { _ in w.peek(false) }
            await measure("show sidebar") { _ in w.toggleSidebar() }
            await measure("change tab") { _ in w.select(rows[0]) }
            await measure("change tab back") { _ in w.select(core.state.space(home)?.today.first ?? "") }
            for asleep in [false, true] {
                let next = core.change { $0.openTab(site + "/assistant.html?next", in: home) } ?? ""
                w.select(next)
                for _ in 0..<50 where w.page?.loading != false { try? await Task.sleep(for: .milliseconds(100)) }
                w.open(URL(string: site + "/details.html?close")!, .foreground)
                for _ in 0..<50 where w.page?.loading != false { try? await Task.sleep(for: .milliseconds(100)) }
                if asleep { core.pool.unload(next) }
                try? await Task.sleep(for: .milliseconds(500))
                await measure(asleep ? "close, next one asleep" : "close this tab", 900) { _ in w.closeCurrent() }
                w.close(next)
                try? await Task.sleep(for: .milliseconds(500))
            }
            await measure("open folder") { _ in w.select(folder) }
            await measure("close folder") { _ in w.select(folder) }
            await measure("command bar") { _ in w.overlay = .command(editing: false) }
            await measure("close command bar") { _ in w.overlay = nil }
            await measure("hover card", 900) { _ in w.point(at: rows[1]) }
            w.point(at: nil)
            await measure("preview") { _ in w.showPreview(URL(string: site + "/second.html?preview")!) }
            await measure("close preview") { _ in w.closePreview() }
            await measure("drag over rows", 600) { watch in
                Drag.shared.begin(rows[1], w)
                var n = 0
                watch.tick = {
                    n += 1
                    if n % 6 == 0, n / 6 + 2 < 12 { Drag.shared.over(rows[n / 6 + 2], .before) }
                }
            }
            Drag.shared.end()
            for back in [false, true] {
                await measure(back ? "swipe back" : "swipe to next Space", 900) { watch in
                    var n = 0
                    watch.tick = {
                        n += 1
                        if n <= 20 { w.drag(by: back ? 8 : -8) } else if n == 21 { w.endSwipe(speed: back ? 12 : -12) }
                    }
                }
            }
            await measure("jump to next Space") { _ in w.show(space: other) }
            await measure("jump back") { _ in w.show(space: home) }
        }
        leave()
    }

    /// Saves pictures of windows to $TERN_PICTURES, for looking at by eye. Only the edge of each window is on the screen meanwhile.
    func look() async {
        typealias Shoot = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let folder = ProcessInfo.processInfo.environment["TERN_PICTURES"],
            let shoot = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage").map({ unsafeBitCast($0, to: Shoot.self) })
        else { return finish() }
        posing = true
        func picture(_ w: NSWindow?, _ name: String) async {
            guard let w else { return print("no window for", name) }
            w.level = .floating
            w.ignoresMouseEvents = true
            (w as? BareWindow)?.actsAsKey = true
            if let s = NSScreen.main?.frame { w.setFrameOrigin(NSPoint(x: s.maxX - 3, y: s.midY - w.frame.height / 2)) }
            w.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(900))
            if let i = shoot(.null, 8, UInt32(w.windowNumber), 1)?.takeRetainedValue() {
                try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/\(name).png"))
            }
        }
        let (core, win, w, site, _, _) = await stage()
        _ = core.change { $0.add(Space(title: "Reading", icon: "book", tint: 2)) }
        w.show(space: core.state.spaces[0].id)
        w.overlay = .command(editing: false)
        try? await Task.sleep(for: .milliseconds(400))
        func type(_ t: String) { (win.firstResponder as? NSTextView)?.insertText(t, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        await picture(win, "bar-empty")
        type("youtu")
        await picture(win, "bar-offer")
        if let e = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
            characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)
        {
            win.sendEvent(e)
        }
        try? await Task.sleep(for: .milliseconds(300))
        type("lighthouse at night")
        await picture(win, "bar-site")
        w.dismiss()
        w.library = .history
        await picture(win, "library")
        w.library = nil
        win.orderOut(nil)
        AppDelegate.shared.showSettings(nil)
        if let tabs = NSApp.windows.compactMap({ $0.contentViewController as? SettingsTabs }).first {
            for t in ["Passwords", "Assistants", "General"] {
                tabs.selectedTabViewItemIndex = tabs.tabViewItems.firstIndex { $0.label == t } ?? 0
                await picture(tabs.view.window, "settings-" + t.lowercased())
            }
            // Made-up logins, so that no real ones are ever read here
            struct Pretend: Vault {
                func all() -> [Login] { (1...30).map { Login(site: "site\($0).example", user: "mira\($0)@example.com") } }
                func password(_ l: Login) -> String? { "test-only" }
                func save(_ l: Login, _ password: String) -> Bool { false }
                func remove(_ l: Login) {}
            }
            Passwords.shared.vault = Pretend()
            Passwords.shared.unlock = { _ in true }
            tabs.selectedTabViewItemIndex = tabs.tabViewItems.firstIndex { $0.label == "Passwords" } ?? 0
            await Passwords.shared.open()
            await picture(tabs.view.window, "settings-passwords-open")
            tabs.view.window?.close()
        }
        var little: LittleTern? { LittleTern.open.last }
        LittleTern.open(URL(string: site + "/details.html")!, core: core)
        await picture(little?.window, "little")
        little?.model.overlay = .command(editing: true)
        await picture(little?.window, "little-address")
        little?.model.overlay = nil
        little?.model.finding = true
        little?.window.setContentSize(NSSize(width: 480, height: 420))
        await picture(little?.window, "little-narrow")
        LittleTern.open(nil, core: core)
        await picture(little?.window, "little-new")

        if #available(macOS 15.4, *) {
            let all = Extensions.shared, own = ProcessInfo.processInfo.environment
            all.answers = { _ in true }
            let folders = ["TERN_TEST_EXTENSIONS", "TERN_MORE_EXTENSIONS"].compactMap { own[$0] }.flatMap {
                (try? FileManager.default.contentsOfDirectory(at: URL(filePath: $0), includingPropertiesForKeys: nil)) ?? []
            }
            for f in folders { _ = try? await all.add(f) }
            try? await Task.sleep(for: .seconds(2))
            w.open(URL(string: site + "/details.html")!, .foreground)
            await picture(win, "extensions-sidebar")
            if let a = all.running.first(where: { $0.manifest?.panel != nil && $0.record.listing == nil }) {
                w.toggle(panelOf: a)
                await picture(win, "extensions-panel")
                w.panel = nil
            }
            w.open(ExtensionShop.Listing(.firefox, "ublock-origin").page, .foreground)
            await picture(win, "extensions-store")
            win.orderOut(nil)
            SettingsTabs.show("Extensions")
            await picture(NSApp.windows.first { $0.contentViewController is SettingsTabs }, "settings-extensions")
        }
        posing = false
        leave()
    }
}
