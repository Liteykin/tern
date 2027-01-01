import AppKit
import TernCore
import WebKit

extension SelfTest {
    /// Several tabs at once, easels, shortcuts, the toolbar and the Mac's own model.
    func extras() async {
        let (core, win, w, site, _, first) = await stage()
        var tabs = [first]
        for n in 1...3 {
            w.open(URL(string: site + "/second.html?\(n)")!, .background)
            tabs.append(core.state.space(w.spaceID)?.today.first { !tabs.contains($0) } ?? "")
        }
        let order = core.state.space(w.spaceID)?.today ?? []

        // A second copy with the same data steps aside at once
        let twin = Process(), asked = Date()
        twin.executableURL = Bundle.main.executableURL
        try? twin.run()
        await check(
            "one copy at a time: a second one leaves the data alone", !twin.isRunning && twin.terminationStatus == 0 && Date().timeIntervalSince(asked) < 4)
        if twin.isRunning { twin.terminate() }

        // Searching a site with Tab
        func type(_ t: String) async {
            (win.firstResponder as? NSTextView)?.insertText(t, replacementRange: NSRange(location: NSNotFound, length: 0))
            await pause(120)
        }
        func press(_ key: String, _ code: UInt16) async {
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(
                    with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                    context: nil,
                    characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)
                {
                    win.sendEvent(e)
                }
            }
            await pause(150)
        }
        let bar = { (win.firstResponder as? NSTextView)?.string }
        var own = core.state.settings
        own.sites = [OwnSite(name: "Harbour", key: "hb", url: site + "/second.html?find=%s")]
        core.save(own)
        w.overlay = .command(editing: false)
        await pause(400)
        await type("harb")
        await press("\t", 48)
        await check("tab: a site's name and Tab turn the bar over to it", bar() == "")
        await type("low tide")
        await press("\r", 36)
        await check("tab: Return searches on that site", w.page?.web.url?.query == "find=low+tide" && w.overlay == nil)
        w.overlay = .command(editing: false)
        await pause(400)
        await type("hb")
        await press("\t", 48)
        await type("lo")
        for _ in 1...3 { await press("\u{7f}", 51) }
        await check("tab: ⌫ empties the field and then lets go of the site", bar() == "" && w.overlay != nil)
        await type(site + "/second.html?everywhere")
        await press("\r", 36)
        await check("tab: the bar then takes addresses again", w.page?.web.url?.query == "everywhere" && w.overlay == nil)
        if let id = w.selectedID, id != first { core.change { $0.discard(id) } }
        own.sites = []
        core.save(own)
        w.select(first)

        // One tab, one page
        if let fresh = core.change({ $0.openTab(site + "/second.html?once", in: w.spaceID) }), let item = core.state.items[fresh] {
            await check("tabs: asking twice gives the same page", w.tab(item) === w.tab(item))
            core.pool.unload(fresh)
            core.change { $0.discard(fresh) }
        }

        // Several tabs at once
        w.select(order[0])
        w.click(order[2], .command)
        await check("several: ⌘-click adds to the tab on screen", w.marked == [order[0], order[2]] && w.selectedID == order[0])
        w.click(order[2], .command)
        await check("several: ⌘-click again takes it away", w.marked == [order[0]])
        w.click(order[2], .shift)
        await check("several: ⇧-click takes everything between", w.markedInOrder == Array(order[0...2]))
        Drag.shared.begin(order[1], w)
        await pause(50)
        await check("several: dragging one brings the others", Drag.shared.id == order[1] && Drag.shared.others == [order[0], order[2]])
        Drag.shared.end()
        w.copyLinks([order[0], order[1]])
        await check("several: links can be copied", WindowModel.clipboard.string(forType: .string)?.split(separator: "\n").count == 2)
        w.gather([order[0], order[2]])
        let folder = w.renaming ?? ""
        await check("several: they become a folder, in order", core.state.items[folder]?.children == [order[0], order[2]] && w.marked.isEmpty)
        w.renaming = nil
        core.change { $0.add(Space(title: "Harbour", icon: "sailboat", tint: 2)) }
        if let other = core.state.spaces.last, let home = core.state.spaces.first {
            w.show(space: home.id)
            w.move([order[1], order[3]], to: other)
            await check(
                "several: they move to another Space, in order", core.state.space(other.id)?.today.filter { order.contains($0) } == [order[1], order[3]])
        } else {
            await check("several: a second Space exists", false)
        }

        // Dragging
        for id in core.state.space(w.spaceID)?.today ?? [] { core.change { $0.discard(id) } }
        let row = ["Harbour", "Lighthouse", "Rope store", "Ferry"].map { name in
            core.change { $0.openTab("\(site)/second.html?\(name.prefix(4))", title: name, in: w.spaceID) } ?? ""
        }
        // By the names given here, because a page brings its own once it has loaded
        let names = Dictionary(uniqueKeysWithValues: zip(row, ["Harbour", "Lighthouse", "Rope store", "Ferry"]))
        func list() -> [String] { (core.state.space(w.spaceID)?.today ?? []).compactMap { names[$0] ?? core.state.items[$0]?.label } }
        await pause(400)
        let held = TestDrag(win)
        Drag.shared.isPretend = true
        /// Waits until no row has moved for a moment.
        func settle() async {
            var before = held.places, still = 0
            for _ in 0..<60 where still < 4 {
                await pause(40)
                let now = held.places
                still = now == before ? still + 1 : 0
                before = now
            }
        }
        func pick(_ id: String) async {
            Drag.shared.begin(id, w)
            await pause(40)
            await settle()
        }
        /// Moves down the sidebar until the wanted place is reached, then waits for the rows to finish sliding.
        var hand: CGFloat = 60
        func reach(_ id: String, _ e: Drag.Edge, from: CGFloat = 60) async -> Bool {
            for y in stride(from: from, through: 700, by: 4) {
                hand = y
                held.move(80, y)
                guard Drag.shared.target == id, Drag.shared.edge == e else { continue }
                await settle()
                held.move(80, y)
                if Drag.shared.target == id, Drag.shared.edge == e { return true }
            }
            return false
        }
        await check("drag: the list starts in order", list() == ["Ferry", "Rope store", "Lighthouse", "Harbour"])
        let tall = held.places.filter { $0.height == 34 }.count
        await pick(row[3])
        await check("drag: the row being dragged folds away", held.places.filter { $0.height == 34 }.count == tall - 1)
        let steady = await reach(row[1], .after)
        await check("drag: a gap opens and stays put under the pointer", steady && held.places.contains { $0.height == 68 })
        let landed = held.drop()
        await check("drag: the tab lands in the gap", landed && list() == ["Rope store", "Lighthouse", "Ferry", "Harbour"])
        await settle()
        await check(
            "drag: the gap closes and the row returns (\(held.places.map { Int($0.height.rounded()) }))",
            Drag.shared.id == nil && held.places.filter { $0.height == 34 }.count == tall)

        // The middle of a tab takes the dragged one in, and the tab aimed at does not move on the way there
        await pick(row[2])
        _ = await reach(row[3], .before)
        let tops = held.places
        let onto = await reach(row[3], .inside, from: hand)
        await check("drag: the middle of another tab stays under the pointer", onto && held.places == tops)
        let joined = held.drop()
        await settle()
        let pair = core.state.space(w.spaceID)?.today.compactMap { core.state.items[$0] }.first { $0.isSplit }
        await check(
            "drag: dropped there the two become a split", joined && pair?.children == [row[3], row[2]] && w.selectedID == pair?.id && list().count == 3)
        await pick(row[0])
        _ = await reach(pair?.id ?? "", .inside)
        _ = held.drop()
        await settle()
        await check("drag: a third joins the same split", core.state.items[pair?.id ?? ""]?.children.count == 3)
        for id in [row[0], row[2]] { core.change { $0.unsplit(id) } }
        for (n, id) in [row[2], row[1], row[3], row[0]].enumerated() { core.change { $0.move(id, to: .today(space: w.spaceID), at: n) } }
        await settle()
        await check("drag: they come apart again \(list())", list() == ["Rope store", "Lighthouse", "Ferry", "Harbour"])

        w.marked = [row[2], row[0]]
        await pick(row[0])
        _ = await reach(row[3], .before)
        _ = held.drop()
        await check(
            "drag: tabs picked together land together",
            Set(list()[1...2]) == ["Harbour", "Rope store"] && list()[0] == "Lighthouse" && list()[3] == "Ferry" && w.marked.isEmpty)

        await pick(row[1])
        let inside = await reach(folder, .inside)
        _ = held.drop()
        await check("drag: a tab goes into a folder", inside && core.state.items[folder]?.children.last == row[1])
        await pick(row[3])
        _ = await reach(folder, .before)
        _ = held.drop()
        await check("drag: a tab dropped in the pinned part is pinned", core.state.isKept(row[3]) && core.state.space(w.spaceID)?.pinned.first == row[3])

        // Over the page it opens beside it, and over a Space's icon it goes there
        w.select(row[0])
        await pause(300)
        await pick(row[2])
        held.move(900, 400)
        _ = held.drop()
        await check("drag: a tab dropped on the page opens beside it", w.selected?.isSplit == true && Set(w.shown.map(\.id)) == [row[0], row[2]])
        await pause(300)
        let place = w.spaceID, icons = held.places.filter { $0.width == 26 && $0.minY < 60 }.sorted { $0.minX < $1.minX }
        await pick(row[3])
        if let icon = icons.last { held.move(icon.midX, win.frame.height - icon.midY) }
        await pause(700)
        await check("drag: holding a tab over a Space opens it", icons.count == 2 && w.spaceID != place)
        _ = held.drop()
        await check("drag: letting go moves the tab there", core.state.space(w.spaceID)?.pinned.contains(row[3]) == true)
        w.show(space: place)

        // Back and forward with ⌘ and the arrows
        w.select(order[0])
        w.page?.load(URL(string: site + "/second.html?a")!)
        await pause(200)
        await ready(w.page)
        w.page?.load(URL(string: site + "/login.html")!)
        await pause(200)
        await ready(w.page)
        func arrow(_ on: String) async {
            _ = await ask(
                w.page, "\(on).dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowLeft', metaKey: true, bubbles: true, composed: true })); return ''")
            await pause(400)
        }
        await arrow("document.getElementById('user')")
        await check("arrows: ⌘← is left alone while typing", w.page?.url?.path == "/login.html")
        await arrow("document.body")
        await check("arrows: ⌘← goes back", w.page?.url?.query == "a")

        // Toolbar
        let short = w.page?.web.frame.height ?? 0
        var s = core.state.settings
        s.localToolbar = false
        core.save(s)
        await pause(300)
        await check("toolbar: shown on sites from this Mac, until turned off", (w.page?.web.frame.height ?? 0) > short + 20)
        w.command("toggle_toolbar")
        await pause(300)
        await check("toolbar: can be shown everywhere", core.state.settings.toolbar && abs((w.page?.web.frame.height ?? 0) - short) < 2)
        w.command("toggle_toolbar")

        // Shortcuts
        for t in ["⇧⌘E", "⌃⌥↑", "⌘=", "⌃␣"] {
            let (k, m) = Keys.read(t)
            await check("shortcuts: \(t) reads back the same", Keys.text(k, m) == t)
        }
        func key(_ name: String) -> String? {
            MainMenu.each().first { $0.item.representedObject as? String == name }.map { Keys.text($0.item.keyEquivalent, $0.item.keyEquivalentModifierMask) }
        }
        await check(
            "shortcuts: one in use is noticed", MainMenu.user(of: "⌘T", except: "history") == "New Tab…" && MainMenu.user(of: "⌘T", except: "new_tab") == nil)
        s = core.state.settings
        s.shortcuts = ["history": "⌥⌘Y", "print": ""]
        core.save(s)
        await check("shortcuts: the menu follows", key("history") == "⌥⌘Y" && key("print") == "" && key("new_tab") == "⌘T")
        await check(
            "shortcuts: the command bar shows the new one", core.suggest("view history").rows.first { $0.action == .command("history") }?.detail == "⌥⌘Y")
        s.shortcuts = [:]
        core.save(s)
        await check("shortcuts: resetting brings the old ones back", key("history") == "⌘Y" && key("print") == "⌘P")
        let used = MainMenu.each().map { Keys.text($0.item.keyEquivalent, $0.item.keyEquivalentModifierMask) }.filter { !$0.isEmpty }
        await check("shortcuts: no two commands share one", Set(used).count == used.count)

        // Search suggestions
        await check("suggestions: off until asked for", !BrowserSettings().suggestions)
        await check(
            "suggestions: the usual format is read",
            Ideas.read(Data(#"["tide",["tide times","tide table"],[]]"#.utf8)) == ["tide times", "tide table"] && Ideas.read(Data("<html>".utf8)).isEmpty)
        await check("suggestions: each becomes a search", core.search("example.com")?.query == "q=example.com")

        // Easels
        w.command("new_easel")
        await pause(200)
        await ready(w.page)
        await pause(300)
        let easel = w.selectedID ?? ""
        await check("easel: opens as a tab", core.state.items[easel]?.isEasel == true && core.state.items[easel]?.label == "New Easel")
        func drag(_ from: CGPoint, _ to: CGPoint, quick: Bool = false) async {
            guard let web = w.page?.web else { return }
            for (n, t) in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseUp].enumerated() {
                if quick, t == .leftMouseDragged { continue }
                let f = [0, 0.5, 1, 1][n], p = CGPoint(x: from.x + (to.x - from.x) * f, y: from.y + (to.y - from.y) * f)
                let at = web.convert(NSPoint(x: p.x, y: web.isFlipped ? p.y : web.bounds.height - p.y), to: nil)
                guard
                    let e = NSEvent.mouseEvent(
                        with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                        eventNumber: 1, clickCount: 1, pressure: 1)
                else { continue }
                switch t {
                case .leftMouseDown: web.mouseDown(with: e)
                case .leftMouseUp: web.mouseUp(with: e)
                default: web.mouseDragged(with: e)
                }
                await pause(60)
            }
        }
        func tool(_ name: String) async {
            _ = await ask(w.page, "[...document.querySelectorAll('nav button')].find(b => b.title.startsWith('\(name)')).click(); return ''")
        }
        func drawn() async -> String {
            await ask(
                w.page, "return [...document.querySelectorAll('#all > *')].map(g => g.firstChild.tagName + (g.getAttribute('transform') || '')).join(' ')")
        }
        /// Gives the page time to get there, which a busy Mac needs.
        func drawn(_ want: String) async -> String {
            for _ in 0..<30 where await drawn() != want { await pause(100) }
            return await drawn()
        }
        await tool("Pen")
        await drag(CGPoint(x: 100, y: 300), CGPoint(x: 220, y: 340), quick: true)
        let quick = await drawn("path")
        await check("easel: a stroke counts even if only its ends arrive (\(quick))", quick == "path")
        await tool("Undo")
        await tool("Box")
        await drag(CGPoint(x: 100, y: 100), CGPoint(x: 220, y: 180))
        _ = await drawn("rect")
        await pause(100)
        await tool("Pen")
        await drag(CGPoint(x: 260, y: 100), CGPoint(x: 340, y: 160))
        let two = await drawn("rect path")
        await check("easel: a box and a pen line are drawn (\(two))", two == "rect path")
        await tool("Select")
        await drag(CGPoint(x: 100, y: 140), CGPoint(x: 150, y: 170))
        let moved = await drawn("recttranslate(50 30) path")
        await check("easel: things can be moved (\(moved))", moved == "recttranslate(50 30) path")
        await tool("Undo")
        let back = await drawn("rect path")
        await check("easel: undo puts it back", back == "rect path")
        await pause(500)
        await check("easel: it is saved", core.history.note(easel).contains("<rect") && core.history.note(easel).contains("<path"))
        core.pool.unload(easel)
        w.select(order[0])
        w.select(easel)
        await pause(300)
        await ready(w.page)
        await pause(200)
        let again = await drawn("rect path")
        await check("easel: it comes back after sleeping", again == "rect path")

        // Replacing text in notes
        w.command("new_note")
        await pause(200)
        await ready(w.page)
        await pause(200)
        _ = await ask(w.page, "document.body.innerHTML = '<p>Rope (old) and <b>(OLD)</b> twine</p>'; return ''")
        w.findText = "(old)"
        w.replace(with: "$& new")
        await pause(600)
        await check(
            "notes: every match is replaced, exactly as typed", core.history.note(w.selectedID ?? "").contains("Rope $&amp; new and <b>$&amp; new</b> twine"))

        // The Mac's own model
        await check(
            "model: unreadable names are spotted",
            Intelligence.isUnreadable("a8f3c2d9e1b47f60") && Intelligence.isUnreadable("IMG_20261225093011")
                && !Intelligence.isUnreadable("Ferry timetable 2026"))
        await check(
            "model: only a usable name is taken",
            Intelligence.clean("\"Ferry Times.\"\nHope that helps", limit: 32) == "Ferry Times" && Intelligence.clean("a/b:c", limit: 32) == "a-b -c"
                && Intelligence.clean(String(repeating: "x", count: 50), limit: 32) == nil)
        let long =
            (0..<200).map { "Line \($0) is about nothing much at all, and goes on for a while." } + ["The lighthouse opens at dawn."]
            + (0..<200).map { "Row \($0) says little of interest to anyone who might be reading." }
        let part = Intelligence.passages(long.joined(separator: "\n"), for: "When does the lighthouse open?")
        await check("model: the part of a long page that fits the question is kept", part.contains("opens at dawn") && part.count <= 7000)
        if Intelligence.isReady {
            w.select(order[0])
            await ready(w.page)
            _ = await ask(
                w.page,
                "document.body.innerHTML = '<main><p>The ferry to Skerry Island leaves at 7:40 every morning.</p><p>Tickets cost 12 euros.</p></main>'; return ''"
            )
            w.ask("When does the ferry leave?")
            for _ in 0..<150 where w.answer?.busy != false { await pause(100) }
            await check("model: answers from the page (\(w.answer?.text ?? "nothing"))", w.answer?.text.contains("7:40") == true)
            w.finding = false
            await pause(200)
            await check("model: closing find puts the answer away", w.answer == nil)
        }
        leave()
    }
}
