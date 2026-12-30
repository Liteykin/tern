import SwiftUI
import TernCore

struct Blur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

/// The surface behind panels. Mostly solid, so text stays readable over any page.
struct Surface: View {
    var radius: CGFloat = 16
    var body: some View {
        RoundedRectangle(cornerRadius: radius).fill(.thickMaterial)
            .overlay { RoundedRectangle(cornerRadius: radius).fill(Color(nsColor: .windowBackgroundColor).opacity(0.75)) }
            .overlay { RoundedRectangle(cornerRadius: radius).stroke(.primary.opacity(0.08)) }
    }
}

/// The window's background. The colours blend on the graphics chip, so changing them costs the app nothing.
struct Backdrop: View {
    var tint: Tint
    var isPrivate: Bool
    /// A second tint fading in while Spaces are swiped.
    var next: Tint?
    var blend = 0.0
    var body: some View {
        ZStack {
            Blur()
            Wash(
                top: isPrivate ? 0x26262B : tint.top.hex, bottom: isPrivate ? 0x141417 : tint.bottom.hex, next: next.map { ($0.top.hex, $0.bottom.hex) },
                blend: blend)
            if tint.grain > 0, !isPrivate {
                Image(nsImage: Tint.noise).resizable(resizingMode: .tile).blendMode(.overlay).opacity(tint.grain * 0.4)
            }
        }.ignoresSafeArea()
    }
}

private struct Wash: NSViewRepresentable {
    var top: Int, bottom: Int
    var next: (top: Int, bottom: Int)?
    var blend: Double
    func makeNSView(context: Context) -> Layers { Layers() }
    func updateNSView(_ v: Layers, context: Context) { v.show(self) }

    final class Layers: NSView {
        private let base = CAGradientLayer(), over = CAGradientLayer()
        private var shown: (Int, Int)?
        init() {
            super.init(frame: .zero)
            wantsLayer = true
            for l in [base, over] {
                l.opacity = 0.86
                layer?.addSublayer(l)
            }
            over.opacity = 0
        }
        required init?(coder: NSCoder) { fatalError("not used") }
        override var isFlipped: Bool { true }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for l in [base, over] { l.frame = bounds }
            CATransaction.commit()
        }
        private func colours(_ a: Int, _ b: Int) -> [CGColor] { [NSColor(Color(hex: a)).cgColor, NSColor(Color(hex: b)).cgColor] }
        func show(_ w: Wash) {
            CATransaction.begin()
            CATransaction.setAnimationTimingFunction(.init(name: .easeOut))
            // Under a finger the colours follow it. Otherwise they blend.
            CATransaction.setAnimationDuration(shown == nil || w.next != nil ? 0 : 0.28)
            if shown == nil || shown! != (w.top, w.bottom) {
                base.colors = colours(w.top, w.bottom)
                shown = (w.top, w.bottom)
            }
            if let n = w.next { over.colors = colours(n.top, n.bottom) }
            over.opacity = w.next == nil ? 0 : 0.86 * Float(w.blend)
            CATransaction.commit()
        }
    }
}

struct Card<Content: View>: View {
    var width: CGFloat
    @ViewBuilder var content: Content
    var body: some View {
        content.frame(width: width).background(Surface())
            .shadow(color: .black.opacity(0.32), radius: 34, y: 14)
    }
}
