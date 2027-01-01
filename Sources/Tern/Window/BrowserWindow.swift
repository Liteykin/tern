import AppKit
import CoreSpotlight
import Observation
import SwiftUI
import TernCore
import WebKit

/// A window without a title bar of its own. Its buttons line up with what it shows at the top.
class BareWindow: NSWindow {
    let model: WindowModel
    init(_ model: WindowModel, size: NSSize) {
        self.model = model
        super.init(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        model.window = self
    }
    override var canBecomeKey: Bool { true }

    /// Lets the self-test type into the window while another app is in front.
    var actsAsKey = false
    override var isKeyWindow: Bool { actsAsKey || super.isKeyWindow }
    /// Where the self-test pretends the pointer to be, so that the real one does not matter.
    var pretendPointer: NSPoint?
    var pointer: NSPoint { pretendPointer ?? (actsAsKey ? NSPoint(x: -1, y: -1) : mouseLocationOutsideOfEventStream) }

    fileprivate var shift: CGFloat = 0
    fileprivate var buttons: [NSButton] { [ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { standardWindowButton($0) } }
    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        placeButtons()
    }
    fileprivate func placeButtons() {
        for (n, b) in buttons.enumerated() {
            guard let bar = b.superview else { continue }
            let at = NSPoint(x: 18 + CGFloat(n) * 20 + shift, y: bar.bounds.height - 20 - b.frame.height / 2)
            if b.frame.origin != at { b.setFrameOrigin(at) }
        }
    }
    func bringForward() {
        if isMiniaturized { deminiaturize(nil) }
        makeKeyAndOrderFront(nil)
    }
}

final class BrowserWindow: BareWindow {
    init(core: Core) {
        super.init(WindowModel(core: core), size: NSSize(width: 1280, height: 820))
        title = core.isPrivate ? "Tern Private Window" : "Tern"
        collectionBehavior = [.fullScreenPrimary]
        if let w = Core.defaults.object(forKey: "sidebarWidth") as? CGFloat {
            model.sidebarWidth = min(max(w, WindowModel.sidebarWidths.lowerBound), WindowModel.sidebarWidths.upperBound)
        }
        contentView = NSHostingView(rootView: RootView(win: model, core: core))
        center()
    }

    /// Follows the pointer only while the sidebar is hidden, to bring it out at the left edge.
    private var edge: NSTrackingArea?
    func watchEdge(_ on: Bool) {
        if let edge { contentView?.removeTrackingArea(edge) }
        edge = on ? NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self) : nil
        // The self-test points at things itself, so the real pointer must not interfere.
        if let edge, !actsAsKey { contentView?.addTrackingArea(edge) }
    }
    override func mouseMoved(with e: NSEvent) {
        edgePointer = e.locationInWindow
        follow()
    }
    override func mouseEntered(with e: NSEvent) { mouseMoved(with: e) }
    /// Fast hands cross the edge without stopping on it, so leaving the window over it counts too.
    override func mouseExited(with e: NSEvent) { mouseMoved(with: e) }

    private var edgePointer = NSPoint.zero
    private var leaving: Task<Void, Never>?
    /// The sidebar comes out at once and goes back only after the pointer has been away from it for a moment.
    /// Being a little beside it, or just outside the window, is not being away.
    private func follow() {
        guard !model.sidebarShown, model.library == nil else { return }
        let inside = (0...frame.height).contains(edgePointer.y)
        if !model.peeking { if inside, edgePointer.x < 8, edgePointer.x > -40 { model.peek(true) } }
        guard model.peeking else { return }
        // The wait starts over whenever the pointer comes or goes, so that it is always given in full.
        let near = isNear
        if near, frameHolds {
            leaving?.cancel()
            leaving = nil
        } else if near != wasNear || leaving == nil {
            leaving?.cancel()
            leaving = wait()
        }
        wasNear = near
    }
    private var wasNear = true
    private var frameHolds: Bool { NSRect(origin: .zero, size: frame.size).contains(edgePointer) }
    private var isNear: Bool { edgePointer.x < model.sidebarWidth + 40 && edgePointer.x > -60 && edgePointer.y > -60 && edgePointer.y < frame.height + 60 }
    /// Menus, drags, a tab being renamed and buttons held down all keep the sidebar out.
    private var isInUse: Bool {
        model.renaming != nil || Drag.shared.id != nil || RunLoop.main.currentMode == .eventTracking || (!actsAsKey && NSEvent.pressedMouseButtons != 0)
    }
    private func wait() -> Task<Void, Never> {
        Task { [weak self] in
            repeat {
                try? await Task.sleep(for: .milliseconds(320))
                guard !Task.isCancelled, let self else { return }
                // Outside the window nothing reports the pointer, so it is looked up.
                if !self.actsAsKey { self.edgePointer = self.convertPoint(fromScreen: NSEvent.mouseLocation) }
            } while self?.isNear == true || self?.isInUse == true
            self?.leaving = nil
            self?.model.peek(false)
        }
    }

    /// The window buttons belong to the sidebar, so they come and go with it.
    func moveButtons(to x: CGFloat) {
        guard x != shift else { return }
        shift = x
        placeButtons()
    }
    func glideButtons(from d: CGFloat) {
        for b in buttons {
            b.isHidden = false
            Glide.move(b, from: d)
        }
    }
    func hideButtons(_ on: Bool) { for button in buttons { button.isHidden = on } }
}
