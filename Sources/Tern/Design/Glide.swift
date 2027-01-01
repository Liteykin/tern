import AppKit
import Observation
import SwiftUI

/// Calls back with a value now and after every change, for code that is not a view. It ends when nothing holds it any more.
@MainActor final class Watching<Value> {
    private let value: @MainActor () -> Value, act: @MainActor (Value) -> Void
    init(_ value: @escaping @MainActor () -> Value, _ act: @escaping @MainActor (Value) -> Void) {
        self.value = value
        self.act = act
        look()
    }
    private func look() {
        act(withObservationTracking(value) { [weak self] in DispatchQueue.main.async { self?.look() } })
    }
}

/// Movements played by the window server. A view is put in its final place at once and then drawn on its way there,
/// so nothing the app does meanwhile can make it stutter, and a new movement joins one that is still under way.
@MainActor enum Glide {
    nonisolated static let time = 0.22
    private static var isOn: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Targets the screen's native refresh rate so animations stay smooth on 120 Hz ProMotion and 144 Hz+ displays.
    static func frameRateRange(for view: NSView? = nil) -> CAFrameRateRange {
        let hz = Float(max(60, view?.window?.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? 120))
        return CAFrameRateRange(minimum: min(60, hz), maximum: hz, preferred: hz)
    }

    static func spring(_ path: String, from: CGFloat, bounce: CGFloat = 0, for view: NSView? = nil) -> CASpringAnimation {
        let a = CASpringAnimation(perceptualDuration: time, bounce: bounce)
        a.keyPath = path
        a.isAdditive = true
        a.fromValue = from
        a.toValue = 0
        a.duration = a.settlingDuration
        a.preferredFrameRateRange = frameRateRange(for: view)
        return a
    }
    static func move(_ v: NSView?, from d: CGFloat, bounce: CGFloat = 0.04) {
        guard d != 0, isOn, let layer = v?.layer else { return }
        layer.add(spring("position.x", from: d, bounce: bounce, for: v), forKey: nil)
    }
    static func fade(_ v: NSView, to alpha: CGFloat) {
        let was = v.alphaValue
        guard was != alpha else { return }
        v.alphaValue = alpha
        guard isOn else { return }
        v.layer?.add(spring("opacity", from: was - alpha, bounce: 0, for: v), forKey: nil)
    }
    /// Grows a view to its size from a little less, about its middle.
    static func grow(_ v: NSView, from k: CGFloat = 0.96, bounce: CGFloat = 0.06) {
        guard isOn, let layer = v.layer else { return }
        let a = spring("transform", from: 0, bounce: bounce, for: v), x = layer.bounds.midX * (1 - k), y = layer.bounds.midY * (1 - k)
        a.isAdditive = false
        a.fromValue = CATransform3DScale(CATransform3DMakeTranslation(x, y, 0), k, k, 1)
        a.toValue = CATransform3DIdentity
        layer.add(a, forKey: "grow")
    }
    /// Subtle Spotlight-style rise and scale on the WindowServer for the command bar.
    static func barPop(_ v: NSView, on: Bool) {
        guard isOn, let layer = v.layer else { return }
        let dy: CGFloat = layer.isGeometryFlipped ? 10 : -10
        if on {
            let k: CGFloat = 0.975
            let x = layer.bounds.midX * (1 - k), y = layer.bounds.midY * (1 - k)
            let a = spring("transform", from: 0, bounce: 0.06, for: v)
            a.isAdditive = false
            a.fromValue = CATransform3DScale(CATransform3DMakeTranslation(x, y + dy, 0), k, k, 1)
            a.toValue = CATransform3DIdentity
            layer.add(a, forKey: "barPop")
        } else {
            let k: CGFloat = 0.98
            let x = layer.bounds.midX * (1 - k), y = layer.bounds.midY * (1 - k)
            let a = spring("transform", from: 0, bounce: 0, for: v)
            a.isAdditive = false
            a.fromValue = CATransform3DIdentity
            a.toValue = CATransform3DScale(CATransform3DMakeTranslation(x, y + dy * 0.6, 0), k, k, 1)
            layer.add(a, forKey: "barPop")
        }
    }
    /// Sends what was set up to the window server now, before the app turns to anything slower.
    static func start() { CATransaction.flush() }
    static func after(_ seconds: Double = time, _ act: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { act() }
    }
}

class LayerView: NSView {
    override var isFlipped: Bool { true }
    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    /// Empty areas let clicks through to what lies behind.
    override func hitTest(_ p: NSPoint) -> NSView? {
        let v = super.hitTest(p)
        return v === self ? nil : v
    }
}

@MainActor func hosted<V: View>(_ view: V) -> NSHostingView<V> {
    let h = NSHostingView(rootView: view)
    h.sizingOptions = []
    h.safeAreaRegions = []
    return h
}
