import AppKit
import TernCore
import WebKit

extension SelfTest {
    /// Renaming, clearing, hovering and panes.
    func pointer() async {
        let (core, win, w, site, page, first) = await stage()
        await plainSidebar(core)
        let side = w.sidebarWidth

        // Tabs and the sidebar
        w.togglePin()
        w.page?.load(URL(string: site + "/second.html")!)
        await check("pinned: the tab notices it has moved on", core.state.items[first]?.hasDrifted == true && w.page?.loading == false)
        // The row has to have drawn itself again, which can take a while on a busy Mac.
        await pause(900)
        let row = 141 + pinnedOffset(w)
        await press(win, 27, row)
        await check("pinned: clicking its icon goes back", w.page?.url == page && core.state.items[first]?.hasDrifted == false)
        await pause(600)
        await press(win, 90, row, clicks: 2)
        await check("rename: a double click starts it", w.renaming == first)
        await pause(200)
        (win.firstResponder as? NSTextView)?.selectAll(nil)
        (win.firstResponder as? NSTextView)?.insertText("Harbour log", replacementRange: NSRange(location: NSNotFound, length: 0))
        await pause(100)
        (win.firstResponder as? NSTextView)?.insertNewline(nil)
        await check("rename: Return saves the name", core.state.items[first]?.label == "Harbour log" && w.renaming == nil)
        core.change { $0.rename(first, to: "") }
        await check("rename: an empty name brings the title back", core.state.items[first]?.label == "Details page")

        for n in 1...3 { w.open(URL(string: site + "/second.html?\(n)")!, .background) }
        w.command("clear_today")
        await check("clear: unpinned tabs go, pinned ones stay", w.space.today.isEmpty && w.space.pinned == [first] && core.state.archive.count >= 3)

        w.select(first)
        w.toggleSidebar()
        await pause(400)
        await hover(win, 300, 300)
        await hover(win, 3, 300)
        await check("edge: the pointer brings the sidebar out", w.peeking)
        await check("edge: the window buttons come with it", win.standardWindowButton(.closeButton)?.isHidden == false)
        await pause(300)
        for y in stride(from: 320, to: win.frame.height - 10, by: 40) { await hover(win, side - 20 + CGFloat(y.truncatingRemainder(dividingBy: 3)) * 12, y) }
        await hover(win, side - 23, win.frame.height - 22)
        await pause(500)
        await check("edge: it stays while the pointer goes down to its last button", w.peeking)
        await hover(win, side + 34, win.frame.height - 22)
        await pause(500)
        await check("edge: slipping off its side a little does not close it", w.peeking)
        await hover(win, 120, win.frame.height + 20)
        await pause(500)
        await check("edge: nor does slipping out of the window under it", w.peeking)
        await hover(win, side + 200, 300)
        await pause(50)
        await hover(win, side - 30, 300)
        await pause(500)
        await check("edge: coming straight back keeps it open", w.peeking)
        w.renaming = first
        await hover(win, side + 200, 300)
        await pause(600)
        await check("edge: it stays while a tab is being renamed", w.peeking)
        w.renaming = nil
        await pause(600)
        await check("edge: moving away hides it", !w.peeking)
        await check("edge: the window buttons leave with it", win.standardWindowButton(.closeButton)?.isHidden == true)
        w.toggleSidebar()
        await pause(400)

        // Panes
        let more = (1...4).compactMap { n in core.change { $0.openTab("\(site)/second.html?p\(n)", in: w.spaceID) } }
        w.join(first, more[0])
        await pause(400)
        let area = win.frame.width - side - 8, middle = side + area / 2
        await mouse(win, .leftMouseDown, middle, 300, clicks: 1)
        for step in 1...4 { await mouse(win, .leftMouseDragged, middle + CGFloat(step) * 30, 300) }
        await mouse(win, .leftMouseUp, middle + 120, 300, clicks: 1)
        let wide = 0.5 + 120 / Double(area)
        await check("panes: dragging the gap resizes them", abs((w.selected?.split?.weights.first ?? 0) - wide) < 0.02)
        w.join(first, more[1])
        w.join(first, more[2])
        await check("panes: four fit", w.shown.count == 4 && w.shown.allSatisfy { (core.pool.existing($0.id)?.web.frame.width ?? 0) > 100 })
        w.join(first, more[3])
        await check("panes: a fifth is refused", w.shown.count == 4 && core.state.items[more[3]] != nil)
        if let id = w.selectedID { core.change { $0.items[id]?.split?.stacked = true } }
        await check("panes: stacking uses the full width", w.shown.allSatisfy { abs((core.pool.existing($0.id)?.web.frame.width ?? 0) - area) < 3 })
        for id in more { core.change { $0.archive(id) } }
        w.select(first)
        await check("panes: the first tab is left alone", w.shown.map(\.id) == [first])

        // Capturing an area with the pointer
        w.command("capture")
        await pause(200)
        await mouse(win, .leftMouseDown, side + 60, 200, clicks: 1)
        for step in 1...4 { await mouse(win, .leftMouseDragged, side + 60 + CGFloat(step) * 60, 200 + CGFloat(step) * 30) }
        await mouse(win, .leftMouseUp, side + 300, 320, clicks: 1)
        await check(
            "capture: a dragged area is copied at its size", NSImage(pasteboard: WindowModel.clipboard)?.size == NSSize(width: 240, height: 120) && !w.capturing
        )

        // Hover preview: the row must not be the selected one.
        w.open(URL(string: site + "/second.html?hover")!, .background)
        w.select(first)
        await ready(w.page)
        await pause(500)
        if let other = w.space.today.first {
            w.select(other)
            await check("hover: a picture of the page is kept", core.pool.thumbnails[first] != nil)
            await pause(500)
            // SwiftUI ignores made-up pointer moves inside a scrolling list, so this starts where a row would.
            w.point(at: first)
            await check("hover: the preview appears", w.hoverCard?.id == first)
            w.point(at: nil)
            await check("hover: it goes when the pointer leaves", w.hoverCard == nil)
        }
        await resizing(win, w)
        await closing(core, win, w, site)
        leave()
    }

    /// Resizing the sidebar wider, slimmer, and double-clicking to reset from the middle of the tab list.
    private func resizing(_ win: BrowserWindow, _ w: WindowModel) async {
        let midY = win.frame.height / 2
        let startX = w.sidebarWidth
        func dragEvent(_ type: NSEvent.EventType, x: CGFloat, clicks: Int = 1) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: midY), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: win.windowNumber, context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)
        }
        let handle = win.contentView?.hitTest(NSPoint(x: startX, y: midY))
        if let down = dragEvent(.leftMouseDown, x: startX), let wider = dragEvent(.leftMouseDragged, x: 340) {
            handle?.mouseDown(with: down)
            handle?.mouseDragged(with: wider)
        }
        let grew = w.sidebarWidth
        if let slimmer = dragEvent(.leftMouseDragged, x: 185), let up = dragEvent(.leftMouseUp, x: 185) {
            handle?.mouseDragged(with: slimmer)
            handle?.mouseUp(with: up)
        }
        let shrank = w.sidebarWidth
        await pause(100)
        let listBox = w.pager?.list.map { $0.convert($0.bounds, to: nil) } ?? .zero
        let sideBox = w.stage?.sidebarFrame ?? .zero
        let leftGap = listBox.minX - sideBox.minX
        let rightGap = sideBox.maxX - listBox.maxX
        if let dbl = dragEvent(.leftMouseDown, x: shrank, clicks: 2) {
            win.contentView?.hitTest(NSPoint(x: shrank, y: midY))?.mouseDown(with: dbl)
        }
        await check(
            "sidebar: resizes wider (\(Int(grew))), slimmer (\(Int(shrank)), gaps \(Int(leftGap))/\(Int(rightGap))), and resets (\(Int(w.sidebarWidth)))",
            grew >= 335 && shrank <= 190 && abs(leftGap - rightGap) <= 1 && w.sidebarWidth == WindowModel.defaultSidebarWidth)
    }

    /// Closing tabs with the button in their row, pressed with the mouse.
    private func closing(_ core: Core, _ win: BrowserWindow, _ w: WindowModel, _ site: String) async {
        for id in w.space.today { core.change { $0.archive(id) } }
        let kept = w.space.pinned[0], tabs = (1...4).compactMap { n in core.change { $0.openTab("\(site)/second.html?close\(n)", in: w.spaceID) } }
        for id in tabs { w.select(id) }
        await ready(w.page)
        await pause(700)
        // The middle of a row, from the top of the window.
        func row(_ id: String) -> CGFloat {
            let pinned = w.space.pinned.firstIndex(of: id), above = pinned ?? w.space.pinned.count + (w.space.today.firstIndex(of: id) ?? 0)
            let y = 30 + 36 * CGFloat(above) + (pinned == nil ? 66 : 0) + 17
            return win.frame.height - (w.pager?.list?.convert(NSPoint(x: 0, y: y), to: nil).y ?? 0)
        }
        let x = w.sidebarWidth - 10 - 4 - 12
        /// Rests the pointer on ✕. Rows look for it when they move, so a folder comes and goes above them.
        func point(_ y: CGFloat) async {
            win.pretendPointer = NSPoint(x: x, y: win.frame.height - y)
            let above = core.change { $0.newFolder("Above", in: w.spaceID) } ?? ""
            core.change { $0.move(above, to: .pinned(space: w.spaceID), at: 0) }
            await pause(250)
            core.change { $0.discard(above) }
            await pause(250)
        }
        func shows(_ id: String) -> Bool { w.selectedID == id && w.page?.id == id && w.page?.web.window === win }

        // The one on screen, and then whatever slides under the pointer, without moving it.
        let order = w.space.today, at = row(order[0])
        w.select(order[0])
        await pause(400)
        await point(at)
        await press(win, x, at)
        await check("close: ✕ closes the tab on screen", core.state.items[order[0]] == nil && w.selectedID != order[0])
        await check("close: another takes its place on screen", w.selectedID.map(shows) == true)
        await pause(500)
        let next = w.space.today.first ?? "", stays = w.selectedID
        await press(win, x, at)
        await check("close: pressing again closes the one that slid under the pointer", core.state.items[next] == nil && w.space.today.count == 2)
        await check("close: there is always a page on screen", w.selectedID.map(shows) == true)
        await pause(500)

        // One in the background closes without ever being shown.
        let behind = w.space.today.first { $0 != w.selectedID } ?? "", front = w.selectedID ?? ""
        var visited = false
        core.pool.unload(behind)
        await point(row(behind))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            await mouse(win, type, x, row(behind), clicks: 1)
            visited = visited || w.selectedID == behind || core.pool.existing(behind) != nil
        }
        await check("close: a tab in the background closes unseen", core.state.items[behind] == nil && !visited && shows(front))
        await pause(500)

        // A kept tab is put away, and stays that way.
        w.select(kept)
        await ready(w.page)
        await pause(400)
        await point(row(kept))
        await press(win, x, row(kept))
        await pause(400)
        await check("close: a kept tab is put away", core.state.items[kept] != nil && w.selectedID != kept && core.pool.existing(kept) == nil)

        // The pointer slips while the button is down.
        let slip = w.space.today.first ?? ""
        await point(row(slip))
        await mouse(win, .leftMouseDown, x, row(slip), clicks: 1)
        for step in 1...3 { await mouse(win, .leftMouseDragged, x - CGFloat(step) * 2, row(slip) + CGFloat(step)) }
        await check("close: a slip of the hand does not start a drag", Drag.shared.id == nil)
        await mouse(win, .leftMouseUp, x - 6, row(slip) + 3, clicks: 1)
        await check("close: and the tab still closes", core.state.items[slip] == nil && stays != nil)
        win.pretendPointer = nil
        w.select(kept)
        await ready(w.page)
    }
}
