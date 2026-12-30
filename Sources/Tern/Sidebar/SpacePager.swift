import AppKit
import Observation
import SwiftUI
import TernCore
import UniformTypeIdentifiers

/// The Spaces side by side, of which one is in view. Those beside it are kept ready, so that changing Space only moves them.
struct Pager: NSViewRepresentable {
    let win: WindowModel
    let core: Core
    func makeNSView(context: Context) -> SpacePager { SpacePager(win, core) }
    func updateNSView(_ v: SpacePager, context: Context) {}
    func sizeThatFits(_ p: ProposedViewSize, nsView: SpacePager, context: Context) -> CGSize? { p.replacingUnspecifiedDimensions() }
}

final class SpacePager: NSView {
    private let win: WindowModel, core: Core
    private let strip = LayerView()
    private var pages: [String: NSView] = [:]
    private var here: String
    /// A Space leaving the view that does not lie next to the new one, and the side it leaves on.
    private var leaving: (id: String, slot: Int)?
    private var shift: CGFloat = 0
    private var resting: Task<Void, Never>?

    init(_ win: WindowModel, _ core: Core) {
        (self.win, self.core, here) = (win, core, win.spaceID)
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        addSubview(strip)
        rest(after: 1.2)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { win.pager = self }
    }
    override var isFlipped: Bool { true }
    /// The list in view.
    var list: NSView? { pages[here] }
    override func layout() {
        super.layout()
        place()
    }
    private var ids: [String] { core.isPrivate ? [here] : core.state.spaces.map(\.id) }

    @discardableResult private func page(_ id: String) -> NSView {
        if let p = pages[id] { return p }
        let p = hosted(SpacePage(win: win, core: core, id: id))
        pages[id] = p
        strip.addSubview(p)
        return p
    }
    private func place() {
        let ids = ids, at = ids.firstIndex(of: here) ?? 0, w = bounds.width
        page(here)
        for (id, p) in pages {
            guard let n = ids.firstIndex(of: id) else {
                p.removeFromSuperview()
                pages[id] = nil
                continue
            }
            let slot = leaving?.id == id ? leaving!.slot : n - at
            // At rest only one Space is there for the pointer and for VoiceOver.
            p.isHidden = id != here && (resting == nil || (leaving != nil && leaving!.id != id))
            p.frame = NSRect(x: CGFloat(slot) * w + 10, y: 0, width: max(0, w - 20), height: bounds.height)
        }
        strip.frame = NSRect(x: shift, y: 0, width: w, height: bounds.height)
    }
    /// Follows the model after something else changed it, such as a Space that was removed.
    func follow(_ id: String) {
        guard shift == 0, resting == nil || id != here else { return }
        here = id
        place()
    }

    func drag(to x: CGFloat) {
        if shift == 0 || (x < 0) != (shift < 0) {
            resting?.cancel()
            resting = Task {}
            let ids = ids, n = (ids.firstIndex(of: here) ?? 0) + (x < 0 ? 1 : -1)
            if ids.indices.contains(n) { page(ids[n]) }
            place()
        }
        shift = x
        strip.setFrameOrigin(NSPoint(x: x, y: 0))
    }
    func letGo() {
        let from = shift
        shift = 0
        strip.setFrameOrigin(.zero)
        Glide.move(strip, from: from, bounce: 0.15)
        Glide.start()
        rest()
    }
    /// Call this before changing the model, so that the movement starts ahead of the redrawing that follows.
    func turn(to id: String, animated: Bool = true) {
        let ids = ids
        guard id != here, let a = ids.firstIndex(of: here), let b = ids.firstIndex(of: id) else { return }
        let side = b > a ? 1 : -1, from = shift + CGFloat(side) * bounds.width
        leaving = abs(b - a) == 1 ? nil : (here, -side)
        here = id
        shift = 0
        resting?.cancel()
        resting = Task {}
        place()
        if animated {
            Glide.move(strip, from: from)
            Glide.start()
        }
        rest()
    }
    /// Tidies up once nothing moves, and then gets the neighbours ready one at a time.
    private func rest(after: Double = 0.5) {
        resting?.cancel()
        resting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(after))
            guard !Task.isCancelled, let self else { return }
            self.leaving = nil
            self.resting = nil
            let ids = self.ids, at = ids.firstIndex(of: self.here) ?? 0, near = [at - 1, at, at + 1].filter(ids.indices.contains).map { ids[$0] }
            for (id, p) in self.pages where !near.contains(id) {
                p.removeFromSuperview()
                self.pages[id] = nil
            }
            self.place()
            for id in near where self.pages[id] == nil {
                try? await Task.sleep(for: .milliseconds(150))
                guard self.resting == nil, self.ids.contains(id) else { return }
                self.page(id)
                self.place()
                self.pages[id]?.layoutSubtreeIfNeeded()
            }
            self.win.isWarm = true
        }
    }
}

/// One Space's list of tabs.
struct SpacePage: View {
    let win: WindowModel
    let core: Core
    let id: String
    var body: some View {
        if let space = core.state.space(id) {
            SpaceBody(win: win, core: core, space: space).environment(\.colorScheme, win.space.palette.isPale && !core.isPrivate ? .light : .dark)
        }
    }
}
