import AppKit
import QuartzCore
import SwiftUI
import WebKit

struct Panes: NSViewRepresentable {
    var tabs: [WebTab]
    var weights: [Double]
    var stacked: Bool
    var focused: String?
    var onFocus: (String) -> Void
    var onResize: ([Double]) -> Void
    func makeNSView(context: Context) -> PaneStack { PaneStack() }
    func updateNSView(_ v: PaneStack, context: Context) {
        v.onFocus = onFocus
        v.onResize = onResize
        v.show(tabs, weights: weights, stacked: stacked, focused: focused)
    }
    static func dismantleNSView(_ v: PaneStack, coordinator: ()) { v.show([], weights: [], stacked: false, focused: nil) }
}

/// Lays pages side by side and lets the gaps between them be dragged.
final class PaneStack: NSView {
    var onFocus: ((String) -> Void)?
    var onResize: (([Double]) -> Void)?
    private var cards: [PageCard] = []
    private var weights: [Double] = []
    private var stacked = false
    private var dragging: Int?
    private let gap: CGFloat = 8

    func show(_ tabs: [WebTab], weights: [Double], stacked: Bool, focused: String?) {
        if tabs.map(\.id) != cards.map(\.tab.id) || zip(tabs, cards).contains(where: { $0 !== $1.tab }) {
            let old = cards
            cards = tabs.map { t in old.first { $0.tab === t } ?? PageCard(tab: t) }
            for card in old where !cards.contains(where: { $0 === card }) {
                card.tab.shown()
                card.removeFromSuperview()
            }
            for c in cards where c.superview !== self { addSubview(c) }
        }
        if dragging == nil { self.weights = weights.count == tabs.count ? weights : tabs.map { _ in 1 / Double(tabs.count) } }
        self.stacked = stacked
        for c in cards {
            c.tab.shown()
            c.claim()
            c.highlighted = cards.count > 1 && c.tab.id == focused
            let id = c.tab.id
            (c.tab.web as? PageView)?.onFocus = { [weak self] in DispatchQueue.main.async { self?.onFocus?(id) } }
        }
        needsLayout = true
        window?.invalidateCursorRects(for: self)
    }

    override var isFlipped: Bool { true }
    /// The gaps can be dragged without bringing the window forward first.
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    private var frames: [NSRect] {
        let n = CGFloat(cards.count)
        let room = (stacked ? bounds.height : bounds.width) - gap * max(0, n - 1)
        var at: CGFloat = 0
        return weights.map { w in
            let size = max(0, room * w)
            defer { at += size + gap }
            return stacked
                ? NSRect(x: 0, y: at, width: bounds.width, height: size)
                : NSRect(x: at, y: 0, width: size, height: bounds.height)
        }
    }

    override func layout() {
        super.layout()
        for (c, f) in zip(cards, frames) {
            c.frame = f.integral
            if c.tab.arrives, !f.isEmpty {
                c.tab.arrives = false
                Glide.grow(c)
            }
        }
    }

    private var gaps: [NSRect] {
        frames.dropLast().map {
            stacked
                ? NSRect(x: 0, y: $0.maxY, width: bounds.width, height: gap)
                : NSRect(x: $0.maxX, y: 0, width: gap, height: bounds.height)
        }
    }
    override func resetCursorRects() { for gap in gaps { addCursorRect(gap, cursor: stacked ? .resizeUpDown : .resizeLeftRight) } }
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        dragging = gaps.firstIndex { $0.contains(p) }
    }
    override func mouseDragged(with e: NSEvent) {
        guard let i = dragging else { return }
        let p = convert(e.locationInWindow, from: nil)
        let f = frames, room = (stacked ? bounds.height : bounds.width) - gap * CGFloat(cards.count - 1)
        let pair = weights[i] + weights[i + 1]
        let start = stacked ? f[i].minY : f[i].minX
        let want = Double(((stacked ? p.y : p.x) - gap / 2 - start) / room)
        weights[i] = min(max(want, 0.12), pair - 0.12)
        weights[i + 1] = pair - weights[i]
        needsLayout = true
    }
    override func mouseUp(with e: NSEvent) {
        guard dragging != nil else { return }
        dragging = nil
        onResize?(weights)
        window?.invalidateCursorRects(for: self)
    }
}

/// A page with rounded corners, a progress line and an error message when it cannot load.
final class PageCard: NSView {
    let tab: WebTab
    private let bar = NSView()
    private var notice: NSHostingView<FailureView>?
    private var watchers: [Any] = []
    var highlighted = false {
        didSet {
            guard highlighted != oldValue, let layer else { return }
            let target: CGFloat = highlighted ? 2 : 0
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let anim = CABasicAnimation(keyPath: "borderWidth")
                anim.fromValue = layer.presentation()?.borderWidth ?? layer.borderWidth
                anim.toValue = target
                anim.duration = 0.16
                anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
                anim.preferredFrameRateRange = Glide.frameRateRange(for: self)
                layer.add(anim, forKey: "borderWidth")
            }
            layer.borderWidth = target
        }
    }

    init(tab: WebTab) {
        self.tab = tab
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderColor = NSColor.white.withAlphaComponent(0.65).cgColor
        layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        bar.layer?.cornerRadius = 1
        bar.alphaValue = 0
        addSubview(bar)
        claim()
        watchers = [
            Watching {
                (tab.progress, tab.loading)
            } _: { [weak self] in
                self?.progress($0, $1)
            },
            Watching {
                tab.failure
            } _: { [weak self] in
                self?.fail($0)
            },
        ]
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// A page can only be in one window, so the window drawing it now takes it.
    func claim() {
        guard tab.web.superview !== self else { return }
        addSubview(tab.web, positioned: .below, relativeTo: bar)
        layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        needsLayout = true
    }

    /// When the page moves to another window, nothing white stays behind.
    override func willRemoveSubview(_ v: NSView) {
        super.willRemoveSubview(v)
        if v === tab.web { layer?.backgroundColor = nil }
    }

    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        if tab.web.superview === self { tab.web.frame = bounds }
        notice?.frame = bounds
        progress(tab.progress, tab.loading)
    }
    private var lastProgress: Double = 0
    private func progress(_ p: Double, _ on: Bool) {
        let active = on && p < 1
        let targetWidth = bounds.width * (active ? max(p, 0.06) : (lastProgress > 0 ? 1 : 0))
        let targetFrame = NSRect(x: 0, y: 0, width: targetWidth, height: 2)
        if active {
            bar.isHidden = false
            let grow = bar.frame.width > 0 && targetWidth > bar.frame.width && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if grow {
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.18)
                CATransaction.setAnimationTimingFunction(.init(name: .easeOut))
                bar.animator().frame = targetFrame
                bar.animator().alphaValue = 1
                CATransaction.commit()
            } else {
                bar.frame = targetFrame
                bar.alphaValue = 1
            }
        } else if !bar.isHidden {
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.22)
                CATransaction.setAnimationTimingFunction(.init(name: .easeOut))
                CATransaction.setCompletionBlock { [weak self] in
                    guard let self, !self.tab.loading || self.tab.progress >= 1 else { return }
                    self.bar.isHidden = true
                    self.bar.frame = NSRect(x: 0, y: 0, width: 0, height: 2)
                }
                bar.animator().frame = NSRect(x: 0, y: 0, width: bounds.width, height: 2)
                bar.animator().alphaValue = 0
                CATransaction.commit()
            } else {
                bar.isHidden = true
                bar.alphaValue = 0
                bar.frame = NSRect(x: 0, y: 0, width: 0, height: 2)
            }
        }
        lastProgress = active ? p : 0
    }
    private func fail(_ message: String?) {
        notice?.removeFromSuperview()
        notice = nil
        guard let message else { return }
        let n = NSHostingView(rootView: FailureView(message: message, host: tab.url?.host) { [weak tab] in tab?.reload() })
        n.frame = bounds
        addSubview(n)
        notice = n
    }
}
