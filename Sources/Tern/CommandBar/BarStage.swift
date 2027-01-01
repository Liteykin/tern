import AppKit
import Observation
import SwiftUI
import TernCore

/// The command bar over a dimmed window. It stays around while it is not shown, so that it can appear at once.
struct BarView: NSViewRepresentable {
    let win: WindowModel
    let core: Core
    func makeNSView(context: Context) -> BarStage { BarStage(win, core) }
    func updateNSView(_ v: BarStage, context: Context) {}
    func sizeThatFits(_ p: ProposedViewSize, nsView: BarStage, context: Context) -> CGSize? { p.replacingUnspecifiedDimensions() }
}

final class BarStage: NSView {
    private let win: WindowModel
    private let bar: NSView
    private var on = false
    init(_ win: WindowModel, _ core: Core) {
        self.win = win
        bar = hosted(CommandBar(win: win, core: core))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.12).cgColor
        alphaValue = 0
        isHidden = true
        addSubview(bar)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    /// SwiftUI may make a view it never shows, so only the one that reaches the window answers for the bar.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        win.bar = self
        show(win.isCommanding)
    }
    override func layout() {
        super.layout()
        bar.frame = bounds
    }
    override func hitTest(_ p: NSPoint) -> NSView? { on ? super.hitTest(p) : nil }
    override func mouseDown(with e: NSEvent) { if win.isBlank { window?.performDrag(with: e) } else { win.dismiss() } }

    func show(_ on: Bool) {
        guard on != self.on else { return }
        self.on = on
        if on { isHidden = false }
        Glide.fade(self, to: on ? 1 : 0)
        if on, let l = bar.layer { l.add(Glide.spring("transform.translation.y", from: l.isGeometryFlipped ? 10 : -10, for: bar), forKey: nil) }
        Glide.start()
        if !on { Glide.after { if !self.on { self.isHidden = true } } }
    }
}
