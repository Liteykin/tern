import SwiftUI
import TernCore
import UniformTypeIdentifiers

struct SpaceSwitcher: View {
    let win: WindowModel
    let core: Core
    private let downloads = Downloads.shared
    var body: some View {
        HStack(spacing: 4) {
            IconButton(symbol: downloads.entries.contains { !$0.done } ? "arrow.down.circle" : "archivebox", help: "Library") {
                if win.library != nil {
                    win.library = nil
                    win.focusPage()
                } else {
                    win.turnLibrary(downloads.entries.contains { !$0.done } ? .downloads : .history)
                }
            }
            Spacer(minLength: 0)
            if !core.isPrivate {
                ForEach(core.state.spaces) { s in
                    Button {
                        win.show(space: s.id)
                    } label: {
                        SpaceIcon(name: s.icon).font(.system(size: 13)).frame(width: 26, height: 26)
                            .background(.primary.opacity(s.id == win.spaceID ? 0.2 : 0), in: RoundedRectangle(cornerRadius: 7))
                            .opacity(s.id == win.spaceID ? 1 : 0.55).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(s.title).accessibilityLabel(s.title)
                    .contextMenu { SpaceMenu(win: win, core: core, space: s) }
                    .onDrop(of: [.text], delegate: SpaceDrop(win: win, space: s))
                }
            }
            Spacer(minLength: 0)
            IconButton(symbol: "plus", help: core.isPrivate ? "New Tab" : "New Space") {
                win.overlay = core.isPrivate ? .command(editing: false) : .newSpace
            }
        }
    }
}
