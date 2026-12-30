import SwiftUI
import WebKit

/// Drag to copy part of the page, or click to copy all that is visible.
struct CaptureArea: NSViewRepresentable {
    let win: WindowModel
    func makeNSView(context: Context) -> Layer { Layer(win) }
    func updateNSView(_ v: Layer, context: Context) {}

    struct Hint: View {
        var body: some View {
            Text("Drag to copy an area. Click to copy the whole view. Esc to cancel.").font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 14).padding(.vertical, 8).background(Surface(radius: 15)).fixedSize()
        }
    }

    final class Layer: NSView {
        private weak var win: WindowModel?
        private var from: NSPoint?
        private var area: NSRect?
        private let hint = NSHostingView(rootView: Hint())

        init(_ win: WindowModel) {
            self.win = win
            super.init(frame: .zero)
            addSubview(hint)
        }
        required init?(coder: NSCoder) { fatalError("not used") }

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
        override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
        override func hitTest(_ p: NSPoint) -> NSView? { super.hitTest(p) == nil ? nil : self }
        override func cancelOperation(_ sender: Any?) {
            win?.capturing = false
            win?.focusPage()
        }
        override func layout() {
            super.layout()
            hint.setFrameSize(hint.fittingSize)
            hint.setFrameOrigin(NSPoint(x: (bounds.width - hint.frame.width) / 2, y: 22))
        }
        override func draw(_ dirty: NSRect) {
            let shade = NSBezierPath(rect: bounds)
            if let area { shade.append(NSBezierPath(rect: area).reversed) }
            NSColor.black.withAlphaComponent(0.28).setFill()
            shade.fill()
            guard let area else { return }
            NSColor.white.setStroke()
            let line = NSBezierPath(rect: area)
            line.lineWidth = 1.5
            line.stroke()
        }
        override func mouseDown(with e: NSEvent) { from = convert(e.locationInWindow, from: nil) }
        override func mouseDragged(with e: NSEvent) {
            guard let from else { return }
            let to = convert(e.locationInWindow, from: nil)
            area = NSRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y))
            hint.isHidden = true
            needsDisplay = true
        }
        override func mouseUp(with e: NSEvent) {
            guard from != nil else { return }
            from = nil
            win?.capture(area.flatMap { $0.width > 4 && $0.height > 4 ? $0 : nil })
            win?.focusPage()
        }
    }
}
