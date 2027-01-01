import AppKit
import CoreGraphics
import QuartzCore
import TernCore

/// Drives silky native-refresh-rate mouse-wheel scrolling for a view using `CADisplayLink`.
/// Trackpad and Magic Mouse gestures pass through untouched so native finger tracking, rubber-banding, and swipes stay 1:1.
@MainActor final class SmoothScroll: NSObject {
    private weak var view: NSView?
    private let forward: (NSEvent) -> Void
    private var glide = ScrollGlide()
    private var link: CADisplayLink?
    private var lastFrameTime: CFTimeInterval = 0
    private var anchorWindow = NSPoint.zero
    private var anchorScreen = NSPoint.zero
    private var isDispatching = false

    init(view: NSView, forward: @escaping (NSEvent) -> Void) {
        self.view = view
        self.forward = forward
        super.init()
    }

    /// Returns true if the wheel event was absorbed into the smooth glide, false when the caller should forward it directly.
    func handle(_ event: NSEvent) -> Bool {
        guard !isDispatching else { return false }
        // Trackpad and Magic Mouse always deliver phased touch or momentum events; let macOS handle them natively.
        if !event.phase.isEmpty || !event.momentumPhase.isEmpty {
            stop()
            return false
        }
        // Respect Reduce Motion and keep modified gestures (zoom, app bindings) untouched.
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            stop()
            return false
        }
        let held = event.modifierFlags.intersection([.command, .control, .option])
        if !held.isEmpty {
            stop()
            return false
        }
        var dx = Double(event.scrollingDeltaX)
        var dy = Double(event.scrollingDeltaY)
        // Shift + vertical wheel scrolls horizontally when macOS has not already swapped the axes.
        if event.modifierFlags.contains(.shift), dx == 0, dy != 0 {
            dx = dy
            dy = 0
        }
        guard dx != 0 || dy != 0 else { return false }

        anchorWindow = event.locationInWindow
        anchorScreen = NSEvent.mouseLocation
        glide.add(deltaX: dx, deltaY: dy, precise: event.hasPreciseScrollingDeltas, at: CACurrentMediaTime())
        startLinkIfNeeded()
        return true
    }

    func stop() {
        glide.reset()
        link?.invalidate()
        link = nil
        lastFrameTime = 0
    }

    private func startLinkIfNeeded() {
        guard link == nil, let view else { return }
        let dl = view.displayLink(target: self, selector: #selector(tick(_:)))
        dl.preferredFrameRateRange = Glide.frameRateRange(for: view)
        dl.add(to: .main, forMode: .common)
        link = dl
        lastFrameTime = 0
    }

    @objc private func tick(_ dl: CADisplayLink) {
        guard let view, let window = view.window else {
            stop()
            return
        }
        let now = dl.timestamp
        let dt = lastFrameTime > 0 ? (now - lastFrameTime) : (dl.targetTimestamp - dl.timestamp)
        lastFrameTime = now

        let step = glide.step(dt: dt)
        if step.dx != 0 || step.dy != 0 {
            dispatch(dx: step.dx, dy: step.dy, in: window)
        }
        if !glide.isActive { stop() }
    }

    private func dispatch(dx: Int, dy: Int, in window: NSWindow) {
        // Track live pointer movement mid-glide so nested scrollable panes under the cursor scroll accurately,
        // while preserving synthetic event locations when the real cursor did not move.
        let screenNow = NSEvent.mouseLocation
        let winPt = screenNow != anchorScreen ? window.convertPoint(fromScreen: screenNow) : anchorWindow
        guard let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first else { return }

        guard
            let cg = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 2,
                wheel1: Int32(clamping: dy),
                wheel2: Int32(clamping: dx),
                wheel3: 0)
        else { return }
        cg.location = CGPoint(x: winPt.x, y: primary.frame.maxY - winPt.y)
        guard let event = NSEvent(cgEvent: cg) else { return }

        isDispatching = true
        forward(event)
        isDispatching = false
    }
}
