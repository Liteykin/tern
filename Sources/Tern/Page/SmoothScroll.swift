import AppKit
import CoreGraphics
import QuartzCore
import TernCore
import WebKit

/// Drives silky native-refresh-rate mouse-wheel scrolling for a view using `CADisplayLink`,
/// with an automatic timer fallback for headless or virtual displays where `CADisplayLink` does not tick.
/// Trackpad and Magic Mouse gestures pass through untouched so native finger tracking, rubber-banding, and swipes stay 1:1.
@MainActor final class SmoothScroll: NSObject {
    private weak var view: NSView?
    private let forward: (NSEvent) -> Void
    private var glide = ScrollGlide()
    private var link: CADisplayLink?
    private var fallback: Timer?
    private var hasDisplayTick = false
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
        startDriverIfNeeded()
        return true
    }

    func stop() {
        glide.reset()
        link?.invalidate()
        link = nil
        fallback?.invalidate()
        fallback = nil
        hasDisplayTick = false
        lastFrameTime = 0
    }

    private func startDriverIfNeeded() {
        guard link == nil, fallback == nil, let view else { return }
        hasDisplayTick = false
        lastFrameTime = 0
        let dl = view.displayLink(target: self, selector: #selector(tick(_:)))
        dl.preferredFrameRateRange = Glide.frameRateRange(for: view)
        dl.add(to: .main, forMode: .common)
        link = dl
        // Headless virtual displays may not deliver VSync ticks; fall back cleanly to a 60 Hz timer only if needed.
        fallback = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.hasDisplayTick, self.glide.isActive else { return }
                self.link?.invalidate()
                self.link = nil
                self.lastFrameTime = CACurrentMediaTime()
                self.fallback = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stepTimer() }
                }
            }
        }
    }

    @objc private func tick(_ dl: CADisplayLink) {
        if !hasDisplayTick {
            hasDisplayTick = true
            fallback?.invalidate()
            fallback = nil
        }
        let now = dl.timestamp
        let dt = lastFrameTime > 0 ? (now - lastFrameTime) : (dl.targetTimestamp - dl.timestamp)
        lastFrameTime = now
        advance(dt: dt)
    }

    private func stepTimer() {
        let now = CACurrentMediaTime()
        let dt = lastFrameTime > 0 ? (now - lastFrameTime) : (1.0 / 60.0)
        lastFrameTime = now
        advance(dt: dt)
    }

    private func advance(dt: Double) {
        guard let view, let window = view.window else {
            stop()
            return
        }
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
        guard
            let base = NSEvent.mouseEvent(
                with: .mouseMoved,
                location: winPt,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 0,
                pressure: 0),
            let cg = base.cgEvent?.copy()
        else { return }
        cg.type = .scrollWheel
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(dy))
        cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(dx))
        cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(dy))
        cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(dx))
        guard let event = NSEvent(cgEvent: cg) else { return }

        isDispatching = true
        forward(event)
        isDispatching = false
    }
}

/// Smooths mouse-wheel scrolling on AppKit `NSScrollView` panels (sidebar, Library, settings) at the display's native refresh rate.
/// Trackpad gestures and `WKWebView` panes are left untouched.
@MainActor final class ChromeScroller: NSObject {
    static let shared = ChromeScroller()
    private weak var target: NSScrollView?
    private var glide = ScrollGlide()
    private var link: CADisplayLink?
    private var fallback: Timer?
    private var hasDisplayTick = false
    private var lastFrameTime: CFTimeInterval = 0

    func handle(_ event: NSEvent) -> Bool {
        if !event.phase.isEmpty || !event.momentumPhase.isEmpty {
            stop()
            return false
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            stop()
            return false
        }
        if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            stop()
            return false
        }
        guard let window = event.window, let hit = window.contentView?.hitTest(event.locationInWindow) else { return false }
        // Web content uses `PageView`'s own `SmoothScroll` so nested DOM scrollers and wheel events work natively.
        guard !isInsideWebView(hit), let scrollView = enclosingScrollView(of: hit), let document = scrollView.documentView else { return false }

        var dx = Double(event.scrollingDeltaX)
        var dy = Double(event.scrollingDeltaY)
        if event.modifierFlags.contains(.shift), dx == 0, dy != 0 {
            dx = dy
            dy = 0
        }
        let canScrollY = document.frame.height > scrollView.contentSize.height + 1
        let canScrollX = document.frame.width > scrollView.contentSize.width + 1
        if !canScrollY { dy = 0 }
        if !canScrollX { dx = 0 }
        guard dx != 0 || dy != 0 else { return false }

        if target !== scrollView {
            stop()
            target = scrollView
        }
        glide.add(deltaX: dx, deltaY: dy, precise: event.hasPreciseScrollingDeltas, at: CACurrentMediaTime())
        startDriverIfNeeded(on: scrollView)
        return true
    }

    func stop() {
        glide.reset()
        link?.invalidate()
        link = nil
        fallback?.invalidate()
        fallback = nil
        hasDisplayTick = false
        target = nil
        lastFrameTime = 0
    }

    private func startDriverIfNeeded(on scrollView: NSScrollView) {
        guard link == nil, fallback == nil else { return }
        hasDisplayTick = false
        lastFrameTime = 0
        let dl = scrollView.displayLink(target: self, selector: #selector(tick(_:)))
        dl.preferredFrameRateRange = Glide.frameRateRange(for: scrollView)
        dl.add(to: .main, forMode: .common)
        link = dl
        fallback = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.hasDisplayTick, self.glide.isActive else { return }
                self.link?.invalidate()
                self.link = nil
                self.lastFrameTime = CACurrentMediaTime()
                self.fallback = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stepTimer() }
                }
            }
        }
    }

    @objc private func tick(_ dl: CADisplayLink) {
        if !hasDisplayTick {
            hasDisplayTick = true
            fallback?.invalidate()
            fallback = nil
        }
        let now = dl.timestamp
        let dt = lastFrameTime > 0 ? (now - lastFrameTime) : (dl.targetTimestamp - dl.timestamp)
        lastFrameTime = now
        advance(dt: dt)
    }

    private func stepTimer() {
        let now = CACurrentMediaTime()
        let dt = lastFrameTime > 0 ? (now - lastFrameTime) : (1.0 / 60.0)
        lastFrameTime = now
        advance(dt: dt)
    }

    private func advance(dt: Double) {
        guard let scrollView = target, scrollView.window != nil, let document = scrollView.documentView else {
            stop()
            return
        }
        let step = glide.step(dt: dt)
        if step.dx != 0 || step.dy != 0 {
            let clip = scrollView.contentView
            let cur = clip.bounds.origin
            let maxX = max(0, document.frame.width - clip.bounds.width)
            let maxY = max(0, document.frame.height - clip.bounds.height)
            let signY: CGFloat = document.isFlipped ? -1 : 1
            let next = NSPoint(
                x: min(max(0, cur.x - CGFloat(step.dx)), maxX),
                y: min(max(0, cur.y + signY * CGFloat(step.dy)), maxY))
            if next != cur {
                clip.scroll(to: next)
                scrollView.reflectScrolledClipView(clip)
            } else if abs(glide.remainingX) < 1 || next.x == cur.x, abs(glide.remainingY) < 1 || next.y == cur.y {
                stop()
                return
            }
        }
        if !glide.isActive { stop() }
    }

    private func isInsideWebView(_ view: NSView) -> Bool {
        var cur: NSView? = view
        while let v = cur {
            if v is WKWebView { return true }
            cur = v.superview
        }
        return false
    }

    private func enclosingScrollView(of view: NSView) -> NSScrollView? {
        var cur: NSView? = view
        while let v = cur {
            if let sv = v as? NSScrollView { return sv }
            cur = v.superview
        }
        return nil
    }
}
