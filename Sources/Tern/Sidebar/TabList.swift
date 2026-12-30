import SwiftUI
import TernCore
import UniformTypeIdentifiers

struct SpaceBody: View {
    let win: WindowModel
    let core: Core
    let space: Space
    @State private var hoverTitle = false
    nonisolated static let space = "list"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                // Lazy, so that a hundred tabs cost no more than the ones in view.
                LazyVStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        SpaceIcon(name: core.isPrivate ? "eye.slash" : space.icon).font(.system(size: 12))
                        Text(core.isPrivate ? "Private" : space.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Spacer()
                        if hoverTitle && !core.isPrivate {
                            Menu {
                                SpaceMenu(win: win, core: core, space: space)
                            } label: {
                                Image(systemName: "ellipsis")
                            }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        }
                    }
                    .opacity(0.8).padding(.horizontal, 8).frame(height: 28)
                    .contentShape(Rectangle()).onHover { hoverTitle = $0 }
                    .contextMenu { SpaceMenu(win: win, core: core, space: space) }

                    Rows(win: win, core: core, ids: space.pinned, place: .pinned(space: space.id), depth: 0)
                    DropGap(win: win, name: "pinned-end", place: .pinned(space: space.id), index: space.pinned.count)

                    HStack(spacing: 8) {
                        Rectangle().fill(.primary.opacity(0.18)).frame(height: 1)
                        if win.isTidying {
                            ProgressView().controlSize(.mini)
                        } else if win.untidy != nil {
                            word("Undo Sort", "Put the tabs back where they were") { withAnimation(.snappy(duration: 0.25)) { win.untidyTabs() } }
                        } else if win.canTidy {
                            word("Sort", "Sort these tabs into folders by subject") { win.tidyTabs() }
                        }
                        if !space.today.isEmpty {
                            word("Clear", "Archive all unpinned tabs") { win.clearToday() }
                        }
                    }.padding(.horizontal, 8).frame(height: 18)

                    Button {
                        win.overlay = .command(editing: false)
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "plus").font(.system(size: 12, weight: .medium)).frame(width: 16)
                            Text("New Tab").font(.system(size: 13))
                            Spacer()
                        }.opacity(0.65).padding(.horizontal, 9).frame(height: 34).contentShape(Rectangle())
                    }.buttonStyle(.plain)

                    Rows(win: win, core: core, ids: space.today, place: .today(space: space.id), depth: 0)
                    DropGap(win: win, name: "today-end", place: .today(space: space.id), index: space.today.count, tall: true)
                }
            }
            .coordinateSpace(.named(Self.space))
            .onChange(of: win.reveal) { if let id = win.selectedID { withAnimation(.snappy) { proxy.scrollTo(id, anchor: .center) } } }
        }
    }
    private func word(_ title: String, _ help: String, _ act: @escaping () -> Void) -> some View {
        Button(title, action: act).buttonStyle(.plain).font(.system(size: 11, weight: .medium)).opacity(0.65).fixedSize().help(help)
    }
}

private struct DropGap: View {
    let win: WindowModel
    let name: String
    let place: Place
    let index: Int
    var tall = false
    private let drag = Drag.shared
    var body: some View {
        Color.clear.frame(height: tall ? 80 : 8).contentShape(Rectangle())
            .padding(.top, drag.target == name && drag.id != nil ? 34 : 0)
            .onDrop(of: [.text, .url], delegate: RowDrop(win: win, id: name, place: place, index: index, height: 0))
    }
}

struct Rows: View {
    let win: WindowModel
    let core: Core
    let ids: [String]
    let place: Place
    let depth: Int
    private let drag = Drag.shared
    var body: some View {
        let pool = core.pool
        ForEach(Array(ids.enumerated()), id: \.element) { n, id in
            if let item = core.state.items[id] {
                TabRow(
                    win: win, core: core, item: item, panes: item.isSplit ? item.children.compactMap { core.state.items[$0] } : [], place: place, index: n,
                    depth: depth,
                    selected: win.selectedID == id, focused: item.isSplit ? win.focusedItem?.id : nil, marked: win.marked.contains(id),
                    renaming: win.renaming == id,
                    sound: pool.muted.contains(id) ? .muted : pool.playing.contains(id) ? .playing : .none,
                    lifted: drag.id == id || (drag.id != nil && drag.others.contains(id)), gap: drag.gap?.id == id ? drag.gap?.edge : nil,
                    joins: drag.target == id && drag.edge == .inside
                ).equatable()
                if item.isFolder, item.folder?.open == true {
                    AnyView(Rows(win: win, core: core, ids: item.children, place: .folder(id), depth: depth + 1))
                }
            }
        }
    }
}
