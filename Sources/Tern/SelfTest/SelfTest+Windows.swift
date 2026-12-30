import AppKit
import TernCore
import WebKit

extension SelfTest {
    /// Commands, Little Terns, link rules, Spaces and the inspector.
    func windows() async {
        let (core, win, w, site, page, first) = await stage()
        let side = w.sidebarWidth, clip = WindowModel.clipboard
        w.togglePin()

        // Colours and icons
        core.change { $0.edit(space: w.spaceID) { ($0.icon, $0.tint, $0.custom) = ("🐦", 1, Theme(top: 0xF6E7C1, bottom: 0xF2C9A0, grain: 0.5)) } }
        await check("colours: a Space can use its own", w.space.custom?.top == 0xF6E7C1 && w.space.palette.isPale && w.space.icon == "🐦")
        await pause(500)
        let pale = colour(win)
        await check("colours: they are drawn", pale.count == 3 && pale[0] > 0.8 && pale[2] < pale[0])
        core.change { $0.edit(space: w.spaceID) { ($0.icon, $0.tint, $0.custom) = ("house", 0, nil) } }
        await check("colours: a preset clears them", w.space.custom == nil)
        core.change { $0.items[first]?.icon = "🌊" }
        await check("icons: a tab can have an emoji", core.state.items[first]?.icon == "🌊")
        core.change { $0.items[first]?.icon = nil }

        // What the pointer and VoiceOver reach, with the command bar closed, open, and closed again
        func reach() -> (mouse: String, voice: String) {
            let p = NSPoint(x: win.frame.width / 2, y: win.frame.height - 240)
            func holder(_ v: NSView?) -> String {
                var v = v
                while let now = v {
                    if now is BarStage { return "bar" }
                    if now is Stage { return "page" }
                    v = now.superview
                }
                return "none"
            }
            var e = win.accessibilityHitTest(win.convertPoint(toScreen: p)) as AnyObject?, voice = "none"
            while let now = e {
                if let v = now as? NSView {
                    voice = holder(v)
                    break
                }
                e = (now as? any NSAccessibilityProtocol)?.accessibilityParent() as AnyObject?
            }
            return (holder(win.contentView?.hitTest(p)), voice)
        }
        w.overlay = nil
        await pause(500)
        let closed = reach()
        w.overlay = .command(editing: false)
        await pause(500)
        let open = reach()
        w.dismiss()
        await pause(500)
        let again = reach()
        func bars(_ v: NSView?) -> [BarStage] { (v as? BarStage).map { [$0] } ?? v?.subviews.flatMap(bars) ?? [] }
        await check(
            "command bar: closing it leaves none behind", bars(win.contentView).allSatisfy(\.isHidden) && bars(win.contentView).contains { $0 === w.bar })
        print("      reach", closed, open, again)
        await check("command bar: clicks go to it only while it is open", closed.mouse == "page" && open.mouse == "bar" && again.mouse == "page")
        await check("command bar: VoiceOver goes to it only while it is open", closed.voice != "bar" && open.voice == "bar" && again.voice != "bar")

        // Commands, through the command bar
        func command(_ title: String) {
            w.overlay = .command(editing: false)
            if let s = core.suggest(title).rows.first(where: { if case .command = $0.action { $0.title == title } else { false } }) { w.run(s) }
        }
        command("Copy URL")
        await check("commands: Copy URL", clip.string(forType: .string) == page.absoluteString && w.overlay == nil)
        command("Toggle Sidebar")
        await check("commands: Toggle Sidebar", !w.sidebarShown)
        command("Toggle Sidebar")
        command("Pin or Unpin Tab")
        await check("commands: Pin or Unpin Tab", w.space.pinned.isEmpty)
        command("Pin or Unpin Tab")
        command("New Folder")
        await check("commands: New Folder", w.space.pinned.count == 2 && w.renaming != nil)
        if let f = w.renaming {
            w.renaming = nil
            core.change { $0.archive(f) }
        }
        command("Find in Page")
        await check("commands: Find in Page", w.finding)
        w.finding = false
        let pageAt = { win.contentView.flatMap { v in w.page?.web.convert(NSPoint.zero, to: v).x } ?? 0 }, before = pageAt()
        for (title, want) in [("View History", LibraryTab.history), ("View Archive", .archive), ("View Downloads", .downloads)] {
            command(title)
            await check("commands: \(title)", w.library == want && w.overlay == nil)
        }
        await pause(500)
        await check(
            "library: it opens at the far left, and the sidebar and page make room",
            abs(pageAt() - before - Stage.columnWidth) < 1 && w.stage?.libraryFrame?.minX == 0 && w.stage?.sidebarFrame.minX == Stage.columnWidth)
        let corner = win.standardWindowButton(.closeButton).map { $0.convert($0.bounds, to: nil).minX } ?? 999
        await check("library: the window buttons stay in the corner", corner < 40)
        w.turnLibrary(.downloads)
        await pause(500)
        await check("library: asking again closes it and the page returns", w.library == nil && abs(pageAt() - before) < 1)
        w.toggleSidebar()
        await pause(400)
        w.turnLibrary(.history)
        await pause(500)
        await check(
            "library: a hidden sidebar comes out with it",
            !w.sidebarShown && w.stage?.sidebarFrame.minX == Stage.columnWidth && win.standardWindowButton(.closeButton)?.isHidden == false)
        w.library = nil
        await pause(500)
        await check("library: and goes away with it", (w.stage?.sidebarFrame.maxX ?? 0) <= 0 && win.standardWindowButton(.closeButton)?.isHidden == true)
        w.toggleSidebar()
        await pause(400)
        command("New Space")
        await check("commands: New Space", w.overlay == .newSpace)
        w.overlay = nil
        command("Capture Page")
        await check("capture: it asks for an area first", w.capturing)
        w.capture()
        await check("capture: the page is copied as an image", (NSImage(pasteboard: clip)?.size.width ?? 0) > 200)

        await littleTerns(core, w, site)

        // Link rules
        let home = w.spaceID
        let work = core.change { $0.add(Space(title: "Work", icon: "briefcase", tint: 6, profile: "self-test-profile")) }
        w.show(space: home)
        core.change { $0.rules = [LinkRule(text: "second.html?work", space: work)] }
        AppDelegate.shared.openFromOutside(URL(string: site + "/second.html?work")!)
        await check("rules: a matching link opens in its Space", w.spaceID == work && w.selected?.url?.query == "work" && LittleTern.open.isEmpty)
        core.change { $0.rules = [] }

        // Spaces
        core.change { $0.edit(space: work) { ($0.title, $0.icon, $0.tint) = ("Boatyard", "hammer", 8) } }
        await check("spaces: name, icon and colour change", w.space.title == "Boatyard" && w.space.icon == "hammer" && w.space.tint == 8)
        w.open(URL(string: site + "/login?boatyard")!, .foreground)
        await ready(w.page)
        w.open(URL(string: site + "/whoami")!, .foreground)
        await check("logins: a Space remembers its own", w.page?.title == "boatyard")
        w.show(space: home)
        w.open(URL(string: site + "/whoami")!, .foreground)
        await check("logins: the other Space does not see it", w.page?.title == "nobody")
        await pause(500)
        let here = colour(win)
        w.drag(by: -side * 0.5)
        await pause(500)
        let between = colour(win)
        w.endSwipe(speed: -20)
        await check("swipe: it lands on the next Space", w.spaceID == work && w.swipe == 0)
        await pause(600)
        let there = colour(win)
        print("      colours", here, between, there)
        await check(
            "swipe: the background blends on the way",
            here.count == 3 && between.count == 3 && there.count == 3
                && abs(here[0] - there[0]) > 0.08 && between[0] > min(here[0], there[0]) + 0.02 && between[0] < max(here[0], there[0]) - 0.02)

        // Inspector
        w.show(space: home)
        w.select(first)
        await ready(w.page)
        if let web = w.page?.web, let tool = web.perform(Selector(("_inspector")))?.takeUnretainedValue() as? NSObject {
            _ = tool.perform(Selector(("show")))
            await check("inspector: it opens", tool.value(forKey: "isVisible") as? Bool == true)
            _ = tool.perform(#selector(NSWindow.close))
        } else {
            await check("inspector: it opens", false)
        }
        // Leave nothing behind: only the profile this test made goes.
        for t in core.pool.live.keys { core.pool.unload(t) }
        if let id = Core.defaults.string(forKey: "profile.self-test-profile").flatMap(UUID.init) {
            await pause(300)
            try? await WKWebsiteDataStore.remove(forIdentifier: id)
            Core.defaults.removeObject(forKey: "profile.self-test-profile")
        }
        leave()
    }

    /// Small windows with one page each.
    private func littleTerns(_ core: Core, _ w: WindowModel, _ site: String) async {
        var little: LittleTern? { LittleTern.open.last }
        let outside = AppDelegate.shared.openFromOutside, menu = AppDelegate.shared.run(_:in:page:)
        outside(URL(string: site + "/second.html?mail")!)
        await check("little: a link from outside gets a Little Tern", LittleTern.open.count == 1 && little?.tab.title == "Second page")
        await check("little: its page fills the window", (little?.tab.web.frame.width ?? 0) > 700)
        let bar = little?.window.standardWindowButton(.closeButton).map { b in b.superview!.bounds.height - b.frame.midY } ?? 0
        await check("little: the window buttons line up with its bar", abs(bar - 20) < 1)
        await check("little: the window is named after the page", little?.window.title == "Second page")

        // The page moves over as it is
        await ready(little?.tab)
        let page = little?.tab.web
        _ = await ask(little?.tab, "window.kept = 'yes'; document.body.style.height = '4000px'; scrollTo(0, 900); return ''")
        await pause(200)
        let count = w.space.today.count
        menu("keep", little?.model, little?.tab)
        await check("little: ⌘O makes it a tab", LittleTern.open.isEmpty && w.selected?.url?.query == "mail" && w.space.today.count == count + 1)
        await check("little: the page was moved, not loaded again", w.page?.web === page && page?.window === w.window)
        let same = await ask(w.page, "return window.kept + ' ' + scrollY")
        await check("little: it is where it was (\(same))", same == "yes 900")
        let kept = w.selectedID ?? ""
        w.page?.load(URL(string: site + "/second.html?later")!)
        await check("little: as a tab it is followed and saved", core.state.items[kept]?.url?.query == "later")
        await ready(w.page)

        // Another Space
        let other = core.change { $0.add(Space(title: "Reading", icon: "book", tint: 2)) }, here = w.spaceID
        outside(URL(string: site + "/second.html?read")!)
        await ready(little?.tab)
        little?.keep(in: other)
        await check("little: it can go to another Space", w.spaceID == other && w.selected?.url?.query == "read" && core.state.space(here)?.today.first == kept)
        w.show(space: here)
        core.change { $0.removeSpace(other) }

        // Without an address
        menu("new_mini", w, w.page)
        await check(
            "little: a new one asks where to go",
            little?.model.isBlank == true && little?.model.overlay == .command(editing: false) && little?.window.isVisible == true)
        await pause(300)
        let field = little?.window.firstResponder as? NSTextView
        await check("little: it is ready for typing", field != nil)
        field?.insertText(site + "/second.html?typed", replacementRange: NSRange(location: NSNotFound, length: 0))
        await pause(100)
        field?.insertNewline(nil)
        await check(
            "little: Return goes there, in the same window", little?.tab.web.url?.query == "typed" && little?.model.overlay == nil && LittleTern.open.count == 1
        )
        await ready(little?.tab)
        menu("address", little?.model, little?.tab)
        await check("little: ⌘L edits its address", little?.model.overlay == .command(editing: true) && w.overlay == nil)
        menu("close", little?.model, little?.tab)
        await check("little: ⌘W closes the address first", LittleTern.open.count == 1 && little?.model.overlay == nil)
        menu("find", little?.model, little?.tab)
        little?.model.findText = "nothing like this"
        little?.model.find()
        await check("little: ⌘F searches its page", little?.model.finding == true && little?.model.findMissed == true && !w.finding)
        little?.model.finding = false
        menu("copy_url", little?.model, little?.tab)
        await check("little: its address can be copied", WindowModel.clipboard.string(forType: .string)?.hasSuffix("?typed") == true)
        menu("history", little?.model, little?.tab)
        await check("little: what needs the browser opens there", w.library == .history && little?.model.overlay == nil && little?.model.library == nil)
        w.library = nil

        // Links in it
        _ = await ask(
            little?.tab,
            "const a = document.createElement('a'); a.href = '/second.html?blank'; a.target = '_blank'; a.id = 'new'; document.body.append(a); a.click(); return ''"
        )
        await check("little: a link to a new window opens another one", LittleTern.open.count == 2 && little?.tab.web.url?.query == "blank")
        let (a, b) = (LittleTern.open.first?.window.frame ?? .zero, little?.window.frame ?? .zero)
        await check("little: they do not cover each other", b.minX == a.minX + 26 && b.maxY == a.maxY - 26)
        little?.window.close()
        await check(
            "little: closing one puts it in the archive", LittleTern.open.count == 1 && core.state.archive.first?.item.tab?.url.hasSuffix("?blank") == true)
        w.restore()
        await check("little: ⇧⌘T brings it back as a tab", w.selected?.url?.query == "blank")
        if let id = w.selectedID { core.change { $0.discard(id) } }

        // Closing by itself
        var s = core.state.settings
        let hours = s.littleHours
        s.littleHours = 0.4 / 3600
        core.save(s)
        await check("little: one nobody uses closes itself", LittleTern.open.isEmpty)
        await check(
            "little: and is in the archive", core.state.archive.first?.auto == true && core.state.archive.first?.item.tab?.url.hasSuffix("?typed") == true)
        outside(URL(string: site + "/login.html")!)
        await ready(little?.tab)
        _ = await ask(little?.tab, "document.querySelector('input').value = 'half written'; return ''")
        await pause(1200)
        await check("little: one with something typed in it stays", LittleTern.open.count == 1)
        s.littleHours = hours
        core.save(s)
        little?.window.close()

        // ⌥⌘-click on a tab
        w.select(kept)
        await ready(w.page)
        w.click(kept, [.command, .option])
        await check("little: ⌥⌘-click opens a tab in one", little?.tab.web.url?.query == "later" && w.marked.isEmpty && core.state.items[kept] != nil)
        await check("little: with its history", little?.tab.canGoBack == true)
        little?.window.close()

        // Previews move over the same way
        w.showPreview(URL(string: site + "/second.html?peek")!)
        await check("preview: it opens", w.preview?.title == "Second page")
        await ready(w.preview)
        _ = await ask(w.preview, "window.kept = 'yes'; return ''")
        let looked = w.preview?.web
        w.keepPreview()
        await check("preview: as a tab it is the same page", w.preview == nil && w.page?.web === looked && w.selected?.url?.query == "peek")
        let still = await ask(w.page, "return String(window.kept)")
        await check("preview: nothing is lost on the way", still == "yes")
        for id in [w.selectedID, kept].compactMap({ $0 }) { core.change { $0.discard(id) } }

        // Popups that pages open
        w.open(URL(string: site + "/second.html?opener")!, .foreground)
        await ready(w.page)
        let before = core.state.archive.count
        _ = await ask(w.page, "window.pop = window.open('/second.html?popup', 'x', 'width=420,height=360'); return ''")
        await check("popup: a sign-in style popup opens", little?.tab.url?.query == "popup")
        await ready(little?.tab)
        let linked = await ask(little?.tab, "return String(window.opener !== null)")
        await check("popup: it can answer the page that opened it", linked == "true")
        await check("popup: it has the size the page asked for", abs((little?.tab.web.frame.height ?? 0) - 354) < 3)
        _ = await ask(w.page, "window.pop.close(); return ''")
        await check("popup: the page can close it", LittleTern.open.isEmpty)
        await check("popup: it leaves nothing in the archive", core.state.archive.count == before)
    }
}
