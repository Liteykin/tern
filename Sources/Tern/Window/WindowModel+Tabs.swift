import AppKit
import SwiftUI
import TernCore

/// What can be done with tabs: closing them, moving between them, splitting and picking several.
extension WindowModel {
    // MARK: Closing

    func closeCurrent() {
        if overlay != nil, !isBlank {
            overlay = nil
            return
        }
        if finding {
            finding = false
            return
        }
        if preview != nil { return closePreview() }
        guard let s = selected else {
            window?.performClose(nil)
            return
        }
        close(s.isSplit && !core.state.isKept(s.id) ? (focusedItem?.id ?? s.id) : s.id)
    }

    func close(_ id: String) {
        let kept = core.state.isKept(id)
        let pages = [id] + (core.state.items[id]?.children ?? [])
        if selection[spaceID] == id { selection[spaceID] = nil }
        core.change { $0.close(id) }
        if selection[spaceID] == nil, let next = space.selected, next != id { select(next) }
        for id in pages { core.pool.unload(id) }
        if !kept { say("Archived · ⇧⌘T brings it back") }
    }

    /// Takes a kept tab out of the sidebar for good.
    func remove(_ id: String) {
        core.change { $0.archive(id) }
        core.pool.trim()
    }

    func restore(_ id: String? = nil) {
        overlay = nil
        guard let back = core.change({ $0.restore(id) }) else { return say("Nothing to restore") }
        if let home = core.state.spaces.first(where: { $0.today.contains(back) || $0.pinned.contains(back) }) { show(space: home.id) }
        select(back)
    }

    func clearToday() {
        let n = space.today.count
        guard n > 0 else { return }
        core.change { $0.clearToday(in: spaceID) }
        core.pool.trim()
        say(n == 1 ? "1 tab archived" : "\(n) tabs archived")
    }

    // MARK: Moving between tabs

    /// Selectable rows in the order the sidebar shows them.
    var order: [String] {
        func flat(_ ids: [String]) -> [String] {
            ids.flatMap { id -> [String] in
                guard let i = core.state.items[id] else { return [] }
                return i.isFolder ? ((i.folder?.open ?? false) ? flat(i.children) : []) : [id]
            }
        }
        return favorites + flat(space.pinned) + flat(space.today)
    }

    func step(tab by: Int) {
        let o = order
        guard !o.isEmpty else { return }
        let at = selectedID.flatMap { o.firstIndex(of: $0) }
        select(o[at.map { ($0 + by + o.count) % o.count } ?? (by > 0 ? 0 : o.count - 1)])
    }

    func select(number n: Int) {
        let o = order
        if n == 9, let last = o.last { select(last) } else if o.indices.contains(n - 1) { select(o[n - 1]) }
    }

    func cycleRecent(back: Bool) {
        if switcher.isEmpty {
            let here = Set(order)
            switcher = core.state.items.values.filter { here.contains($0.id) }
                .sorted { $0.active > $1.active }.prefix(6).map(\.id)
            switcherIndex = 0
        }
        guard switcher.count > 1 else {
            switcher = []
            return
        }
        switcherIndex = (switcherIndex + (back ? -1 : 1) + switcher.count) % switcher.count
    }

    func finishCycle() {
        guard !switcher.isEmpty else { return }
        let id = switcher[switcherIndex]
        switcher = []
        select(id)
    }

    // MARK: Splits

    func join(_ id: String, _ other: String, stacked: Bool = false) {
        guard let split = core.change({ $0.split(id, with: other, stacked: stacked) }) else {
            return say(
                core.state.favorites.values.contains { $0.contains(id) }
                    ? "Favourites open on their own" : "A split holds up to four tabs")
        }
        selection[spaceID] = split
        focusedPane = other
        core.change { $0.select(split, in: spaceID) }
    }

    /// Puts several tabs beside one, in the order given.
    func join(_ id: String, _ others: [String]) {
        var last = id
        for o in others {
            join(last, o)
            last = o
        }
    }

    func addSplit() {
        guard let i = focusedItem else { return }
        splitTarget = i.id
        overlay = .command(editing: false)
    }

    // MARK: Several tabs at once

    /// Every row in this Space from top to bottom, open folders included.
    private var rows: [String] {
        func flat(_ ids: [String]) -> [String] {
            ids.flatMap { id in [id] + (core.state.items[id].map { $0.isFolder && $0.folder?.open == true ? flat($0.children) : [] } ?? []) }
        }
        return flat(space.pinned) + flat(space.today)
    }
    var markedInOrder: [String] { rows.filter(marked.contains) }

    func click(_ id: String, _ keys: NSEvent.ModifierFlags) {
        let folder = core.state.items[id]?.isFolder == true
        if keys.contains([.command, .option]), let i = core.state.items[id], i.isTab { return openLittle(i) }
        if keys.contains(.command), !folder {
            if marked.isEmpty, let s = selectedID, s != id { marked.insert(s) }
            if marked.remove(id) == nil { marked.insert(id) }
        } else if keys.contains(.shift), !folder, let from = selectedID.flatMap({ rows.firstIndex(of: $0) }), let to = rows.firstIndex(of: id) {
            marked = Set(rows[min(from, to)...max(from, to)].filter { core.state.items[$0]?.isFolder != true })
        } else {
            marked = []
            withAnimation(.snappy(duration: 0.18)) { select(id) }
        }
    }

    /// Opens a second copy of a tab in a Little Tern, with its history and where it was scrolled to.
    func openLittle(_ i: Item) {
        guard let url = i.url else { return }
        LittleTern.open(url, core: core, like: core.pool.existing(i.id), profile: space.profile)
    }

    func gather(_ ids: [String]) {
        guard let f = core.change({ $0.newFolder("New Folder", in: spaceID) }) else { return }
        for (n, id) in ids.enumerated() { core.change { $0.move(id, to: .folder(f), at: n) } }
        marked = []
        renaming = f
    }

    func move(_ ids: [String], to s: Space) {
        for id in ids.reversed() {
            let keep = core.state.isKept(id) || core.state.items[id]?.isFolder == true
            core.change { $0.move(id, to: (keep ? .pinned(space: s.id) : .today(space: s.id)), at: 0) }
        }
        marked = []
        say(ids.count == 1 ? "Moved to \(s.title)" : "\(ids.count) tabs moved to \(s.title)")
    }

    func copyLinks(_ ids: [String]) {
        Self.clipboard.clearContents()
        Self.clipboard.setString(ids.compactMap { core.state.items[$0]?.tab?.url }.joined(separator: "\n"), forType: .string)
        marked = []
        say("Links copied")
    }

    func togglePin() {
        guard let i = selected else { return }
        let kept = core.state.isKept(i.id)
        withAnimation(.snappy(duration: 0.2)) { core.change { $0.togglePin(i.id) } }
        core.tidy(i.id)
        say(kept ? "Unpinned" : "Pinned")
    }

    func newFolder(in parent: String? = nil) {
        renaming = core.change { $0.newFolder("New Folder", in: spaceID, inside: parent) }
    }
}
