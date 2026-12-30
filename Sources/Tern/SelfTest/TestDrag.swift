import AppKit
import TernCore
import WebKit

/// Stands in for a drag that macOS would be running, so drops can be tested without the real pointer.
@MainActor final class TestDrag: NSObject, @preconcurrency NSDraggingInfo {
    var draggingLocation = NSPoint.zero
    let draggingPasteboard = NSPasteboard(name: .init("tern-self-test-drag-\(ProcessInfo.processInfo.processIdentifier)"))
    var draggingDestinationWindow: NSWindow?
    var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    let draggingSequenceNumber = Int.random(in: 1...100_000)
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}

    private var over: NSView?
    init(_ win: NSWindow) {
        super.init()
        draggingDestinationWindow = win
        draggingPasteboard.clearContents()
        draggingPasteboard.setString("tab", forType: .string)
    }
    /// Everything in view that takes drops, from back to front.
    private var views: [NSView] {
        func all(_ v: NSView) -> [NSView] { v.isHidden ? [] : (v.registeredDraggedTypes.isEmpty || v is WKWebView ? [] : [v]) + v.subviews.flatMap(all) }
        return draggingDestinationWindow?.contentView.map(all) ?? []
    }
    var places: [NSRect] { views.map { $0.convert($0.bounds, to: nil) } }

    /// `y` counts from the top of the window.
    func move(_ x: CGFloat, _ y: CGFloat) {
        guard let win = draggingDestinationWindow else { return }
        draggingLocation = NSPoint(x: x, y: win.frame.height - y)
        // These views stay out of ordinary hit testing, so look for the front one at this point.
        let v = views.last { $0.convert($0.bounds, to: nil).contains(draggingLocation) }
        if v !== over {
            over?.draggingExited(self)
            over = v
            _ = v?.draggingEntered(self)
        }
        _ = over?.draggingUpdated(self)
    }
    func drop() -> Bool {
        guard let over, over.prepareForDragOperation(self) else { return false }
        let ok = over.performDragOperation(self)
        over.concludeDragOperation(self)
        return ok
    }
}
