import SwiftUI
import TernCore
import UniformTypeIdentifiers

struct SpaceSwitcher: View {
    let win: WindowModel
    let core: Core
    private let downloads = Downloads.shared
    @Namespace private var activeSpace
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
                ViewThatFits(in: .horizontal) {
                    spaceButtons
                    ScrollView(.horizontal, showsIndicators: false) { spaceButtons }
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            IconButton(symbol: "plus", help: core.isPrivate ? "New Tab" : "New Space") {
                win.overlay = core.isPrivate ? .command(editing: false) : .newSpace
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .animation(.snappy(duration: 0.22), value: win.spaceID)
    }

    private var spaceButtons: some View {
        HStack(spacing: 4) {
            ForEach(core.state.spaces) { s in
                SpaceButton(win: win, space: s, active: s.id == win.spaceID, namespace: activeSpace)
            }
        }
    }
}

private struct SpaceButton: View {
    let win: WindowModel
    let space: Space
    let active: Bool
    let namespace: Namespace.ID
    @State private var hover = false
    var body: some View {
        Button {
            win.show(space: space.id)
        } label: {
            SpaceIcon(name: space.icon).font(.system(size: 13)).frame(width: 26, height: 26)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 7).fill(.primary.opacity(0.2))
                            .matchedGeometryEffect(id: "spacePill", in: namespace)
                    } else if hover {
                        RoundedRectangle(cornerRadius: 7).fill(.primary.opacity(0.09))
                    }
                }
                .opacity(active ? 1 : hover ? 0.85 : 0.55)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactileButtonStyle())
        .onHover { hover = $0 }
        .animation(.snappy(duration: 0.14), value: hover)
        .help(space.title).accessibilityLabel(space.title)
        .contextMenu { SpaceMenu(win: win, core: win.core, space: space) }
        .onDrop(of: [.text], delegate: SpaceDrop(win: win, space: space))
    }
}
