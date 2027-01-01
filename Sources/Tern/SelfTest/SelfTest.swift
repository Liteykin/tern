import AppKit
import TernCore
import WebKit

/// Drives a private window through the main flows and exits with 0 if all pass.
/// `swift run dev test` runs it against pages served from this Mac.
@MainActor final class SelfTest {
    let base: String
    private var failed = 0
    /// Leaves windows opaque, for pictures.
    var posing = false
    private let starter = DispatchSource.makeProcessSource(identifier: getppid(), eventMask: .exit, queue: .main)
    init(_ base: String) { self.base = base }

    func check(_ what: String, _ ok: @autoclosure @MainActor () -> Bool) async {
        for _ in 0..<40 where !ok() { try? await Task.sleep(for: .milliseconds(100)) }
        let pass = ok()
        if !pass { failed += 1 }
        print(pass ? "ok   " : "FAIL ", what)
    }
    /// A real mouse click, in points from the window's top left.
    func press(_ win: NSWindow, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1) async {
        for n in 1...clicks { for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { await mouse(win, type, x, y, clicks: n) } }
    }
    func mouse(_ win: NSWindow, _ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 0) async {
        if let e = NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: win.frame.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)
        {
            NSApp.postEvent(e, atStart: false)
        }
        try? await Task.sleep(for: .milliseconds(60))
    }
    func click(_ w: WindowModel, _ id: String) async {
        _ = try? await w.page?.web.evaluateJavaScript("document.getElementById('\(id)').click(); 0")
    }

    func run() async {
        // Results show up as they happen, even when written to a file.
        setvbuf(stdout, nil, _IOLBF, 0)
        // Never outlives the script that started it, and never runs on for long.
        starter.setEventHandler { exit(1) }
        starter.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 900) { exit(1) }
        // macOS stops drawing covered windows, so keep these on top. They are almost clear and let
        // clicks through, so whoever is using the Mac is not disturbed.
        NSApp.setActivationPolicy(.accessory)
        for name in [NSWindow.didUpdateNotification, NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { n in
                nonisolated(unsafe) let n = n
                MainActor.assumeIsolated {
                    guard let w = n.object as? NSWindow, w.alphaValue > 0.02, !self.posing else { return }
                    w.alphaValue = 0.02
                    w.level = .floating
                    w.ignoresMouseEvents = true
                    (w as? BareWindow)?.actsAsKey = true
                }
            }
        }
        switch ProcessInfo.processInfo.environment["TERN_SUITE"] {
        case "web": return await web()
        case "pointer": return await pointer()
        case "windows": return await windows()
        case "services": return await services()
        case "extras": return await extras()
        case "extensions": if #available(macOS 15.4, *) { return await extensions() }
        case "assistants": return await assistants()
        case "model": return await model()
        case "motion": return await motion()
        case "look": return await look()
        case "update": return await update()
        case let part? where ["one-site", "many-sites", "going-back", "own-memory"].contains(part): return await resources(part)
        case "speed": return speed()
        default: break
        }
        let core = Core()
        let win = AppDelegate.shared.browserWindow(for: core)
        let w = win.model
        let home = URL(string: "http://localhost:\(base)/index.html")!

        await plainSidebar(core)
        w.open(home, .foreground)
        let first = w.selectedID ?? ""
        await check("a page loads and names its tab", core.state.items[first]?.tab?.title == "Tern test page")
        await check("the page fills its card", (w.page?.web.frame.width ?? 0) > 300 && w.page?.web.window === win)
        await check("high refresh rate is unlocked", w.page.map { !Engine.prefersNear60FPS(on: $0.web.configuration.preferences) } == true)
        if let web = w.page?.web {
            _ = try? await web.evaluateJavaScript(
                "document.body.style.height = '4000px'; window.scrollSteps = 0; addEventListener('scroll', () => window.scrollSteps++); 0")
            let pt = web.convert(NSPoint(x: web.bounds.midX, y: web.bounds.midY), to: nil)
            if let base = NSEvent.mouseEvent(
                with: .mouseMoved, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                context: nil, eventNumber: 0, clickCount: 0, pressure: 0),
                let cg = base.cgEvent?.copy()
            {
                cg.type = .scrollWheel
                cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
                cg.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -3)
                if let ev = NSEvent(cgEvent: cg) { web.scrollWheel(with: ev) }
            }
            var steps = 0, offset = 0
            for _ in 0..<25 where !(steps > 3 && offset >= 80) {
                try? await Task.sleep(for: .milliseconds(40))
                steps = (try? await web.evaluateJavaScript("window.scrollSteps")) as? Int ?? 0
                offset = (try? await web.evaluateJavaScript("Math.round(window.scrollY)")) as? Int ?? 0
            }
            await check("mouse wheel scrolls smoothly across frames (\(steps) steps, \(offset) px)", steps > 3 && offset >= 80)
            _ = try? await web.evaluateJavaScript("window.scrollTo(0, 0); document.body.style.height = ''; 0")
        }

        await click(w, "same")
        await check("a link opens in the same tab", w.selectedID == first && w.page?.url?.lastPathComponent == "second.html")
        w.page?.web.goBack()
        await check("back returns", w.page?.url?.lastPathComponent == "index.html" && w.page?.loading == false)

        await click(w, "blank")
        await check("a new-tab link opens a tab", w.space.today.count == 2 && w.selectedID != first)
        w.closeCurrent()
        await check("closing goes back to the last tab", w.selectedID == first && core.state.archive.count == 1)
        w.restore()
        await check("restore brings the tab back", w.space.today.count == 2 && core.state.archive.isEmpty)
        w.closeCurrent()

        w.togglePin()
        await check("the tab is pinned", w.space.pinned == [first])
        await check("the pinned page is ready", w.page?.loading == false)
        await click(w, "other")
        await check("a pinned tab opens other sites in a preview", w.preview?.url?.host == "127.0.0.1" && w.selectedID == first)
        await check("the preview is on screen", w.preview?.web.window === win)
        w.keepPreview(split: true)
        await check("a preview can join a split", w.selected?.isSplit == true && w.shown.count == 2)
        await check("both panes are laid out", w.shown.allSatisfy { (core.pool.existing($0.id)?.web.frame.width ?? 0) > 100 })
        if let last = w.shown.last?.id { core.change { $0.unsplit(last) } }
        await check("separating leaves two tabs", w.space.pinned == [first] && w.space.today.count == 1)

        // Rows are 34 points tall with 2 between them, and the first pinned row starts at 124.
        let folder = core.change { $0.newFolder("Folder", in: w.spaceID) } ?? ""
        try? await Task.sleep(for: .milliseconds(300))
        await press(win, 60, 177)
        await check("clicking a folder closes it", core.state.items[folder]?.folder?.open == false)
        try? await Task.sleep(for: .milliseconds(600))
        await press(win, 60, 177)
        await check("clicking again opens it", core.state.items[folder]?.folder?.open == true)
        await press(win, 60, 141)
        await check("clicking a tab selects it", w.selectedID == first)
        core.change { $0.archive(folder) }

        w.toggleSidebar()
        await check("hiding the sidebar hides the window buttons", win.standardWindowButton(.closeButton)?.isHidden == true)
        w.toggleSidebar()
        await check("they return with it", win.standardWindowButton(.closeButton)?.isHidden == false)

        w.select(first)
        await check("the pinned tab is showing", w.page?.id == first && w.page?.loading == false)
        w.findText = "harbour"
        w.findMissed = true
        w.find()
        await check("find locates text", !w.findMissed)
        w.findText = "not on this page"
        w.find()
        await check("find reports a miss", w.findMissed)

        let second = core.change { $0.add(Space(title: "Work", icon: "briefcase", tint: 3)) }
        w.show(space: second)
        await check("a new Space starts empty", w.spaceID == second && w.shown.isEmpty)
        w.step(space: -1)
        await check("going back shows the old tab", w.selectedID == first)

        core.change { $0.select(first, in: w.spaceID) }
        w.command("new_note_split")
        await check("a note opens beside the page", w.shown.count == 2 && w.focusedItem?.isNote == true && w.page?.loading == false)
        let note = w.focusedItem?.id ?? ""
        try? await Task.sleep(for: .milliseconds(300))
        _ = try? await w.page?.web.evaluateJavaScript(
            "document.execCommand('insertText', false, 'Tide times'); document.body.dispatchEvent(new Event('input')); 0")
        await check("typing names and saves the note", core.state.items[note]?.label == "Tide times" && core.history.note(note).contains("Tide times"))
        core.pool.unload(note)
        w.select(note)
        await check("the note reloads", w.page?.id == note && w.page?.loading == false)
        let body = (try? await w.page?.web.evaluateJavaScript("document.body.innerText")) as? String ?? ""
        await check("its text is still there", body.contains("Tide times"))
        core.change { $0.archive(note) }
        w.select(first)
        await check("the page is alone again", w.shown.map(\.id) == [first] && w.page?.loading == false)

        core.save(SiteStyle(host: "localhost", css: "p { color: rgb(1, 2, 3) !important; }", on: true))
        var colour = (try? await w.page?.web.evaluateJavaScript("getComputedStyle(document.querySelector('p')).color")) as? String ?? ""
        await check("a site style changes an open page", colour == "rgb(1, 2, 3)")
        w.page?.reload()
        await check("the page reloads", w.page?.loading == false && w.page?.progress == 1)
        colour = (try? await w.page?.web.evaluateJavaScript("getComputedStyle(document.querySelector('p')).color")) as? String ?? ""
        await check("the style survives a reload", colour == "rgb(1, 2, 3)")
        core.save(SiteStyle(host: "localhost", css: "", on: true))

        w.drag(by: -40)
        w.endSwipe(speed: 0)
        await check("a short swipe springs back", w.swipe == 0 && w.spaceID != second)
        w.drag(by: -w.sidebarWidth * 0.6)
        await check("a swipe shows the next Space", w.swipeTarget?.id == second)
        w.endSwipe(speed: 0)
        await check("a long swipe changes Space", w.swipe == 0 && w.spaceID == second)
        w.drag(by: -200)
        await check("there is a stop at the last Space", w.swipe == -28)
        w.endSwipe(speed: 0)
        w.step(space: -1)

        w.open(URL(string: "http://localhost:1/")!, .foreground)
        await check("an unreachable page says so", w.page?.failure != nil)
        await check("private browsing keeps no history", core.history.find("").isEmpty)

        for n in 0..<6 { w.open(URL(string: "http://localhost:\(base)/second.html?\(n)")!, .foreground) }
        await check("the last tab loads", w.page?.loading == false)
        let awake = core.pool.live.count
        core.pool.trim()
        await check("pages just left stay awake", awake > 5 && core.pool.live.count == awake)
        for t in core.pool.live.values { t.lastShown = .distantPast }
        core.pool.trim()
        await check("pages long unseen are put to sleep", core.pool.live.count == 1)
        w.open(URL(string: "http://localhost:\(base)/second.html?old")!, .foreground)
        let old = w.selectedID ?? ""
        for _ in 0..<40 where core.pool.existing(old)?.title.isEmpty != false { try? await Task.sleep(for: .milliseconds(100)) }
        w.select(first)
        let stayed = core.pool.existing(old) != nil
        core.change { $0.archive(old) }
        await check("an archived tab gives up its page", stayed && core.pool.existing(old) == nil)
        w.select(first)
        await check("a sleeping page wakes up", w.page?.url == home && w.page?.title == "Tern test page")

        finish()
    }

    func finish() {
        print(failed == 0 ? "All checks passed" : "\(failed) failed")
        fflush(stdout)
        exit(failed == 0 ? 0 : 1)
    }
}
