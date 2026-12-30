import SwiftUI
import TernCore
import UniformTypeIdentifiers

/// Actions for several selected tabs.
struct MarkedMenu: View {
    let win: WindowModel
    let core: Core
    var body: some View {
        let ids = win.markedInOrder, n = ids.count
        Button("New Folder with \(n) Tabs") { win.gather(ids) }
        Button("Pin or Unpin \(n) Tabs") {
            core.change { state in for id in ids { state.togglePin(id) } }
            win.marked = []
        }
        Button("Copy \(n) Links") { win.copyLinks(ids) }
        if core.state.spaces.count > 1 {
            Menu("Move to Space") { ForEach(core.state.spaces.filter { $0.id != win.spaceID }) { s in Button(s.title) { win.move(ids, to: s) } } }
        }
        Divider()
        Button("Archive \(n) Tabs") {
            core.change { state in for id in ids { state.archive(id) } }
            win.marked = []
            win.say("\(n) tabs archived")
        }
    }
}

struct ItemMenu: View {
    let win: WindowModel
    let core: Core
    let item: Item
    var body: some View {
        let kept = core.state.isKept(item.id)
        if item.isTab {
            Button("Copy Link") {
                WindowModel.clipboard.clearContents()
                WindowModel.clipboard.setString(item.tab?.url ?? "", forType: .string)
                win.say("Link copied")
            }
            Button("Duplicate") { if let u = item.url { win.open(u, .foreground) } }
            Button("Open in Little Tern") { win.openLittle(item) }
            if let current = win.focusedItem, current.id != item.id {
                Button("Open Beside Current Tab") { win.join(current.id, item.id) }
            }
            Divider()
            if !win.favorites.contains(item.id) {
                Button("Add to Favourites") {
                    core.change { $0.move(item.id, to: .favorites(profile: win.space.profile), at: win.favorites.count) }
                }
            }
            if item.hasDrifted {
                Button("Use Current Page as Pinned Page") {
                    // Moving a tab out and back in again records its present address.
                    let list = win.space.pinned, at = list.firstIndex(of: item.id) ?? list.count
                    core.change { $0.move(item.id, to: .today(space: win.spaceID), at: 0) }
                    core.change { $0.move(item.id, to: .pinned(space: win.spaceID), at: at) }
                }
            }
        }
        if item.folder?.feed != nil { Button("Refresh Now") { Task { await Feeds.shared.refresh(item.id, in: core) } } }
        if item.isFolder { Button("New Folder Inside") { win.newFolder(in: item.id) } }
        if item.isSplit {
            Button(item.split?.stacked == true ? "Place Side by Side" : "Stack Vertically") {
                core.change { $0.items[item.id]?.split?.stacked = !(item.split?.stacked ?? false) }
            }
            Button("Separate Tabs") { core.change { state in for child in item.children.dropFirst() { state.unsplit(child) } } }
        }
        if !item.isFolder { Button(kept ? "Unpin" : "Pin") { core.change { $0.togglePin(item.id) } } }
        if !item.isSplit {
            Button("Rename…") { win.renaming = item.id }
            Button("Change Icon…") { win.overlay = .icon(item.id) }
        }
        if #available(macOS 15.4, *), item.isTab, !core.isPrivate { ExtensionTabItems(win: win, item: item) }
        let others = core.state.spaces.filter { $0.id != win.spaceID }
        if !others.isEmpty {
            Menu("Move to Space") {
                ForEach(others) { s in
                    Button(s.title) {
                        let to: Place = kept || item.isFolder ? .pinned(space: s.id) : .today(space: s.id)
                        core.change { $0.move(item.id, to: to, at: 0) }
                    }
                }
            }
        }
        Divider()
        if kept || item.isFolder {
            Button(item.isFolder ? "Delete Folder" : "Remove") { win.remove(item.id) }
        } else {
            Button("Archive") { win.close(item.id) }
        }
    }
}

struct SpaceMenu: View {
    let win: WindowModel
    let core: Core
    let space: Space
    var body: some View {
        Button("Edit Space…") { win.overlay = .editSpace(space.id) }
        Button("New Folder") { win.newFolder() }
        Button("New Self-Filling Folder…") { win.overlay = .feed }
        Button("New Space…") { win.overlay = .newSpace }
        Divider()
        Button("Delete Space…") {
            let a = NSAlert()
            a.messageText = "Delete “\(space.title)”?"
            a.informativeText = "Its tabs and folders move to the archive, where you can restore them."
            a.addButton(withTitle: "Delete")
            a.addButton(withTitle: "Cancel")
            Task { if await a.show(on: win.window) == .alertFirstButtonReturn { core.change { $0.removeSpace(space.id) } } }
        }.disabled(core.state.spaces.count < 2)
    }
}
