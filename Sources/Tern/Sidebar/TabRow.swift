import SwiftUI
import TernCore
import UniformTypeIdentifiers

/// One line in the sidebar. It is given plain values, so it is only drawn again when one of them changes.
struct TabRow: View, Equatable {
    nonisolated enum Sound { case none, playing, muted }
    static let height: CGFloat = 34
    let win: WindowModel
    let core: Core
    let item: Item
    let panes: [Item]
    let place: Place
    let index: Int
    let depth: Int
    let selected: Bool
    let focused: String?
    let marked: Bool
    let renaming: Bool
    let sound: Sound
    let lifted: Bool
    let gap: Drag.Edge?
    /// Whether letting go now puts the dragged tab into this folder, or beside this tab in a split.
    let joins: Bool
    @State private var hover = false
    @State private var onClose = false

    nonisolated static func == (a: TabRow, b: TabRow) -> Bool {
        a.item == b.item && a.panes == b.panes && a.place == b.place && a.index == b.index && a.depth == b.depth && a.selected == b.selected
            && a.focused == b.focused
            && a.marked == b.marked && a.renaming == b.renaming && a.sound == b.sound && a.lifted == b.lifted && a.gap == b.gap && a.joins == b.joins
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            label
            // Beside what can be clicked and dragged, not inside it. Pressing one is then neither a click on the tab nor the start of a drag.
            controls.padding(.trailing, 4)
        }
        .background(.primary.opacity(selected ? 0.24 : marked ? 0.18 : hover ? 0.11 : 0), in: RoundedRectangle(cornerRadius: 9))
        .animation(.snappy(duration: 0.13), value: hover)
        .animation(.snappy(duration: 0.16), value: selected)
        .overlay(alignment: .trailing) {
            if joins {
                RoundedRectangle(cornerRadius: 9).stroke(.primary.opacity(0.85), lineWidth: 2)
                if !item.isFolder {
                    Image(systemName: "rectangle.split.2x1").font(.system(size: 13, weight: .medium)).padding(.trailing, 10).transition(.opacity)
                }
            }
        }
        .contentShape(Rectangle())
        .onHover { point($0) }
        // Rows also move under a pointer that rests, as when the tab above is closed or the list scrolls.
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(SpaceBody.space))
        } action: { frame in
            point(win.pointer.map(frame.contains) ?? false)
        }
        .contextMenu { if marked, win.marked.count > 1 { MarkedMenu(win: win, core: core) } else { ItemMenu(win: win, core: core, item: item) } }
        // The row being dragged folds away, and the others slide apart where it would land.
        .frame(height: lifted ? 0 : TabRow.height).opacity(lifted ? 0 : 1).clipped()
        .padding(.top, gap == .before ? TabRow.height : 0).padding(.bottom, gap == .after ? TabRow.height : 0)
        .contentShape(Rectangle())
        .onDrop(of: [.text, .url], delegate: RowDrop(win: win, id: item.id, place: place, index: index, height: TabRow.height, item: item, gap: gap))
        .accessibilityElement(children: .combine).accessibilityAddTraits(selected || marked ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { win.select(item.id) }
        .accessibilityAction(named: Text("Rename")) { startRename() }
        .accessibilityAction(named: Text("Close")) { if !item.isFolder { win.close(item.id) } }
    }

    private func point(_ on: Bool) {
        guard hover != on else { return }
        hover = on
        if on, item.isTab, !selected { win.point(at: item.id) } else if !on { win.point(awayFrom: item.id) }
    }

    /// What is clicked, renamed and dragged.
    private var label: some View {
        HStack(spacing: 9) {
            if item.isSplit { splitLabel } else { plainLabel }
        }
        .padding(.leading, 9 + CGFloat(depth) * 14).padding(.trailing, 7 + (closes ? 24 : 0) + (sound == .none ? 0 : 24)).frame(height: TabRow.height)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { startRename() }
        // Without waiting to see whether a second click follows. In a split, each pane takes its own clicks.
        .simultaneousGesture(TapGesture().onEnded { if !renaming { win.click(item.id, NSEvent.modifierFlags) } }, including: item.isSplit ? .subviews : .all)
        .onDrag {
            Drag.shared.begin(item.id, win)
            return NSItemProvider(object: (item.tab?.url ?? item.label) as NSString)
        }
    }

    private var closes: Bool { hover && !renaming && !item.isFolder }
    private var controls: some View {
        HStack(spacing: 0) {
            if sound != .none {
                let off = sound == .muted
                Button {
                    core.pool.toggleMute(item.id)
                } label: {
                    Image(systemName: off ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 10)).frame(width: 24, height: 26)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).opacity(0.8).help(off ? "Unmute this page" : "Mute this page")
            }
            if closes {
                let kept = place != .today(space: win.spaceID)
                Button {
                    win.close(item.id)
                } label: {
                    Image(systemName: kept ? "minus" : "xmark").font(.system(size: 10, weight: .bold)).frame(width: 24, height: 26)
                        .background(.primary.opacity(onClose ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
                }.buttonStyle(TactileButtonStyle()).opacity(onClose ? 1 : 0.7).onHover { onClose = $0 }.help(kept ? "Put this tab away" : "Archive this tab")
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
    }

    @ViewBuilder private var plainLabel: some View {
        if item.isFolder {
            if let e = item.icon, !e.isEmpty {
                SpaceIcon(name: e).font(.system(size: 13)).frame(width: 16)
            } else if let f = item.folder?.feed {
                Image(systemName: f.source.hasPrefix("github:") ? "arrow.triangle.pull" : "dot.radiowaves.up.forward").font(.system(size: 13)).frame(width: 16)
            } else {
                Image(systemName: item.folder?.open == true ? "folder" : "folder.fill").font(.system(size: 13)).frame(width: 16)
            }
        } else {
            SiteIcon(item: item)
                .onTapGesture { if item.hasDrifted { goHome() } else { win.select(item.id) } }
                .help(item.hasDrifted ? "Back to the pinned page" : "")
        }
        if item.hasDrifted, item.isTab { Text("/").opacity(0.5) }
        if renaming {
            NameField(text: item.label) { finishRename($0) }
        } else {
            Text(item.label).font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
        }
        Spacer(minLength: 0)
        if item.folder?.feed != nil { FeedNote(id: item.id) }
    }

    private var splitLabel: some View {
        HStack(spacing: 4) {
            ForEach(panes) { pane in
                HStack(spacing: 6) {
                    SiteIcon(item: pane, size: 14)
                    Text(pane.label).font(.system(size: 12)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6).frame(height: 24)
                .background(.primary.opacity(selected && focused == pane.id ? 0.2 : 0.08), in: RoundedRectangle(cornerRadius: 6))
                .onTapGesture { win.select(pane.id) }
            }
        }
    }

    private func startRename() { if !item.isSplit { win.renaming = item.id } }
    private func finishRename(_ name: String?) {
        guard win.renaming == item.id else { return }
        win.renaming = nil
        if let name, name != item.label { core.change { $0.rename(item.id, to: name) } }
        win.focusPage()
    }
    private func goHome() {
        guard let home = item.tab?.home.flatMap({ URL(string: $0) }) else { return }
        win.select(item.id)
        win.tab(item).load(home)
    }
}

/// A name being edited in place. Starts with the old name selected, and reports `nil` for Escape.
private struct NameField: NSViewRepresentable {
    let text: String
    let done: (String?) -> Void
    func makeCoordinator() -> Keys { Keys(done) }
    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField(string: text)
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: 13)
        f.cell?.isScrollable = true
        f.delegate = context.coordinator
        DispatchQueue.main.async { f.window?.makeFirstResponder(f) }
        return f
    }
    func updateNSView(_ f: NSTextField, context: Context) {}

    final class Keys: NSObject, NSTextFieldDelegate {
        private var done: ((String?) -> Void)?
        init(_ done: @escaping (String?) -> Void) { self.done = done }
        private func finish(_ name: String?) {
            let d = done
            done = nil
            d?(name)
        }
        func controlTextDidEndEditing(_ n: Notification) { finish((n.object as? NSTextField)?.stringValue) }
        func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
            guard s == #selector(NSResponder.cancelOperation(_:)) else { return false }
            finish(nil)
            return true
        }
    }
}

struct TabPreview: View {
    let item: Item
    let image: NSImage?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let image {
                Image(nsImage: image).resizable().scaledToFill().frame(width: 256, height: 150, alignment: .top)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
            }
            Text(item.label).font(.system(size: 12, weight: .semibold)).lineLimit(2)
            Text(item.url?.host ?? "").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }.padding(12).frame(width: 280, alignment: .leading)
    }
}

/// Says why a self-filling folder is empty.
private struct FeedNote: View {
    let id: String
    private let feeds = Feeds.shared
    var body: some View {
        if let t = feeds.trouble[id] { Image(systemName: "exclamationmark.circle").font(.system(size: 11)).opacity(0.7).help(t).accessibilityLabel(t) }
    }
}
