import SwiftUI
import TernCore
import UniformTypeIdentifiers

/// The row being dragged, and where it would land.
@MainActor @Observable final class Drag {
    static let shared = Drag()
    /// Set by the self-test, which the real pointer must not interrupt.
    @ObservationIgnored var isPretend = false
    /// The tab under the pointer, and any others selected with it.
    var id: String?
    @ObservationIgnored var others: [String] = []
    private(set) var target: String?
    private(set) var edge: Edge = .before
    /// The space held open for the tab. It stays while the pointer is on a tab or folder to go into, so that what is aimed at does not slide away.
    private(set) var gap: (id: String, edge: Edge)?
    /// Inside a folder it is put away there. Inside a tab the two become a split.
    nonisolated enum Edge { case before, after, inside }

    func begin(_ id: String, _ win: WindowModel) {
        others = win.marked.contains(id) ? win.markedInOrder.filter { $0 != id } : []
        // The row is still being picked up, so it folds away a moment later.
        DispatchQueue.main.async { withAnimation(.snappy(duration: 0.2)) { self.id = id } }
    }
    func over(_ id: String?, _ e: Edge = .before) {
        guard id != target || e != edge else { return }
        if id != nil { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .drawCompleted) }
        guard let id else {
            // Leaving one row for the next comes as two steps, and the space must not close in between.
            target = nil
            DispatchQueue.main.async { if self.target == nil { withAnimation(.snappy(duration: 0.2)) { self.gap = nil } } }
            return
        }
        withAnimation(.snappy(duration: 0.2)) {
            target = id
            edge = e
            if e != .inside { gap = (id, e) }
        }
    }
    func end() {
        id = nil
        others = []
        target = nil
        gap = nil
    }
    /// Ends a completed drop: clears the lifted tab immediately and closes the drop-target gap
    /// on the next turn so AppKit finishes concluding the drag session before resizing the drop view.
    func finishDrop(animateGap: Bool) {
        id = nil
        others = []
        target = nil
        DispatchQueue.main.async {
            guard self.id == nil else { return }
            if animateGap {
                withAnimation(.snappy(duration: 0.2)) { self.gap = nil }
            } else {
                self.gap = nil
            }
        }
    }
}

struct RowDrop: DropDelegate {
    let win: WindowModel
    let id: String
    let place: Place
    let index: Int
    let height: CGFloat
    /// The tab or folder of this row, if it is one that can take others in.
    var item: Item?
    /// The space already opened beside this row, which shifts where its own content starts.
    var gap: Drag.Edge?

    private func edge(_ at: CGFloat) -> Drag.Edge {
        guard height > 0 else { return .before }
        let y = gap == .before ? at - height : at
        if let item, y > height * 0.25, y < height * 0.75, item.isFolder || canJoin(item) { return .inside }
        return y < height / 2 ? .before : .after
    }
    /// Tabs held over the middle of another tab join it, as long as they all fit in one split.
    private func canJoin(_ item: Item) -> Bool {
        guard let moving = Drag.shared.id else { return false }
        let all = [moving] + Drag.shared.others
        return !all.contains(id) && max(1, item.children.count) + all.count <= 4
            && all.allSatisfy { win.core.state.items[$0].map { !$0.isFolder && !$0.isSplit } == true }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        MainActor.assumeIsolated {
            Drag.shared.over(id, edge(info.location.y))
        }
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) { MainActor.assumeIsolated { if Drag.shared.target == id { Drag.shared.over(nil) } } }
    func performDrop(info: DropInfo) -> Bool {
        MainActor.assumeIsolated {
            let e = edge(info.location.y)
            if let moving = Drag.shared.id {
                let others = Drag.shared.others
                guard moving != id, !others.contains(id) else {
                    Drag.shared.end()
                    return false
                }
                if e == .inside, item?.isFolder == false {
                    withAnimation(.snappy(duration: 0.2)) {
                        Drag.shared.end()
                        win.marked = []
                        win.join(id, ([moving] + others))
                    }
                    return true
                }
                let to: Place = e == .inside ? .folder(id) : place
                let at = e == .inside ? win.core.state.items[id]?.children.count ?? 0 : index + (e == .after ? 1 : 0)
                let inPlace = e != .inside && others.isEmpty && Drag.shared.gap != nil
                let finishDrop = {
                    win.core.change { $0.move(moving, to: to, at: at) }
                    // The rest follow the tab that was held, in the order they had.
                    var last = moving
                    for o in others {
                        if let n = win.core.state.list(at: to)?.firstIndex(of: last) {
                            win.core.change { $0.move(o, to: to, at: n + 1) }
                            last = o
                        }
                    }
                    Drag.shared.finishDrop(animateGap: !inPlace)
                    win.marked = []
                    if case .pinned = to { ([moving] + others).forEach(win.core.tidy) }
                }
                // A single tab dropping into an open gap replaces equal padding in place without competing spring curves.
                if inPlace {
                    finishDrop()
                } else {
                    withAnimation(.snappy(duration: 0.2)) { finishDrop() }
                }
                return true
            }
            Drag.shared.end()
            // A link dragged in from a page or another app opens as a tab.
            guard let p = info.itemProviders(for: [.url]).first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url, ["http", "https"].contains(url.scheme ?? "") else { return }
                DispatchQueue.main.async { win.open(url, .foreground) }
            }
            return true
        }
    }
}

/// Holding a tab over a Space's icon opens that Space. Letting go there moves the tab into it.
struct SpaceDrop: DropDelegate {
    let win: WindowModel
    let space: Space
    func dropEntered(info: DropInfo) {
        MainActor.assumeIsolated {
            Drag.shared.over("space " + space.id)
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                if Drag.shared.id != nil, Drag.shared.target == "space " + space.id { win.show(space: space.id) }
            }
        }
    }
    func dropExited(info: DropInfo) { MainActor.assumeIsolated { if Drag.shared.target == "space " + space.id { Drag.shared.over(nil) } } }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        MainActor.assumeIsolated {
            guard let id = Drag.shared.id else { return false }
            win.move([id] + Drag.shared.others, to: space)
            Drag.shared.end()
            return true
        }
    }
}
