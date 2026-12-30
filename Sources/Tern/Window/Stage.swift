import AppKit
import Observation
import SwiftUI
import TernCore
import WebKit

/// Page, sidebar and Library. Each is built once; showing, hiding and peeking only move them.
struct StageView: NSViewRepresentable {
    let win: WindowModel
    let core: Core
    func makeNSView(context: Context) -> Stage { Stage(win, core) }
    func updateNSView(_ v: Stage, context: Context) {}
    func sizeThatFits(_ p: ProposedViewSize, nsView: Stage, context: Context) -> CGSize? { p.replacingUnspecifiedDimensions() }
}

final class Stage: NSView {
    private let win: WindowModel, core: Core
    private let page: NSView, card: NSView, side: NSView, shelf = LayerView()
    /// The Library comes in at the far left and moves everything else aside. The sidebar stays out for as long as it is open.
    private var column: NSView?
    private var open = false
    static let columnWidth: CGFloat = 300
    private var shown: Bool, peeking = false
    /// The left edge the page is sized for. It changes size once per movement, while that cannot be seen.
    private var inset: CGFloat = 8
    private var turn = 0

    init(_ win: WindowModel, _ core: Core) {
        (self.win, self.core) = (win, core)
        shown = win.sidebarShown
        page = hosted(PageArea(win: win, core: core))
        card = hosted(ShelfCard(win: win, core: core))
        side = hosted(Shelf(win: win, core: core))
        super.init(frame: .zero)
        wantsLayer = true
        card.alphaValue = 0
        for v in [card, side] { shelf.addSubview(v) }
        for v in [page, shelf] { addSubview(v) }
        inset = edge
        showLibrary(win.library != nil)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { win.stage = self }
    }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        if !isMoving { inset = edge }
        place()
    }
    private var isMoving = false
    /// Where the page begins.
    private var edge: CGFloat { (isOut ? win.sidebarWidth : 8) + (open ? Self.columnWidth : 0) }
    private var isOut: Bool { shown || open }
    private func place() {
        let w = win.sidebarWidth, h = bounds.height
        page.frame = NSRect(x: edge, y: 8, width: max(260, bounds.width - inset - 8), height: max(0, h - 16))
        column?.frame = NSRect(x: open ? 0 : -Self.columnWidth, y: 0, width: Self.columnWidth, height: h)
        shelf.frame = NSRect(x: open ? Self.columnWidth : shown || peeking ? 0 : -w - 40, y: 0, width: w, height: h)
        side.frame = shelf.bounds
        card.frame = NSRect(x: 4, y: 4, width: w, height: max(0, h - 8))
        (window as? BrowserWindow)?.moveButtons(to: buttons)
    }
    /// The window buttons sit on whatever is furthest left.
    private var buttons: CGFloat { open ? 0 : shelf.frame.minX }

    /// Call this before changing the model, so that the movement starts ahead of the redrawing that follows.
    func settle(shown: Bool, peeking: Bool, from old: (page: CGFloat, shelf: CGFloat, column: CGFloat, buttons: CGFloat)? = nil) {
        turn += 1
        isMoving = true
        let mine = turn, (page, shelf, column, buttons) = old ?? (page.frame.minX, shelf.frame.minX, column?.frame.minX ?? 0, buttons)
        self.shown = shown
        self.peeking = peeking
        self.shelf.isHidden = false
        if peeking { card.alphaValue = 1 }
        place()
        Glide.move(self.page, from: page - self.page.frame.minX)
        Glide.move(self.shelf, from: shelf - self.shelf.frame.minX)
        if let c = self.column { Glide.move(c, from: column - c.frame.minX) }
        (window as? BrowserWindow)?.glideButtons(from: buttons - self.buttons)
        if isOut { Glide.fade(card, to: 0) }
        Glide.start()
        if edge < inset {
            DispatchQueue.main.async {
                if mine == self.turn {
                    self.inset = self.edge
                    self.place()
                }
            }
        }
        Glide.after {
            guard mine == self.turn else { return }
            self.isMoving = false
            self.inset = self.edge
            self.shelf.isHidden = !self.isOut && !peeking
            (self.window as? BrowserWindow)?.hideButtons(self.shelf.isHidden)
            if !self.open {
                self.column?.removeFromSuperview()
                self.column = nil
            }
            self.place()
        }
    }

    /// Opens or closes the Library.
    func showLibrary(_ on: Bool) {
        guard on != open else { return }
        if on, column == nil {
            let c = hosted(LibraryColumn(win: win, core: core))
            addSubview(c, positioned: .below, relativeTo: page)
            column = c
        }
        guard window != nil else {
            open = on
            inset = edge
            return place()
        }
        place()
        // Where things were is read before the change, so that they glide from there.
        let page = page.frame.minX, shelf = shelf.frame.minX, side = column?.frame.minX ?? 0, buttons = buttons
        open = on
        settle(shown: shown, peeking: false, from: (page, shelf, side, buttons))
    }
    var libraryFrame: NSRect? { open ? column?.frame : nil }
    var sidebarFrame: NSRect { shelf.frame }
}

struct Shelf: View {
    let win: WindowModel
    let core: Core
    var body: some View {
        Sidebar(win: win, core: core).overlay(alignment: .trailing) { if win.sidebarShown || win.library != nil { ResizeHandle(win: win) } }
    }
}

/// What lies behind the sidebar while it is over the page.
struct ShelfCard: View {
    let win: WindowModel
    let core: Core
    var body: some View {
        Backdrop(tint: win.space.palette, isPrivate: core.isPrivate).clipShape(RoundedRectangle(cornerRadius: 12))
            .background { RoundedRectangle(cornerRadius: 12).fill(.black.opacity(0.3)).shadow(color: .black.opacity(0.35), radius: 22) }
    }
}

private struct ResizeHandle: View {
    let win: WindowModel
    @State private var start: CGFloat?
    var body: some View {
        Color.clear.frame(width: 8).contentShape(Rectangle())
            .onHover { $0 ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
            .gesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { g in
                        let from = start ?? win.sidebarWidth
                        start = from
                        win.sidebarWidth = min(max(from + g.translation.width, 190), 420)
                    }
                    .onEnded { _ in
                        start = nil
                        Core.defaults.set(win.sidebarWidth, forKey: "sidebarWidth")
                    })
    }
}
