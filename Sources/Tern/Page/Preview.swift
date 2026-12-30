import AppKit
import Observation
import SwiftUI
import WebKit

/// A page looked at over the current one. Only the card and its shade move, so the page is drawn once and not for every step.
struct PreviewView: NSViewRepresentable {
    let win: WindowModel
    func makeNSView(context: Context) -> PreviewStage { PreviewStage(win) }
    func updateNSView(_ v: PreviewStage, context: Context) {}
    func sizeThatFits(_ p: ProposedViewSize, nsView: PreviewStage, context: Context) -> CGSize? { p.replacingUnspecifiedDimensions() }
}

final class PreviewStage: NSView {
    private let win: WindowModel
    private var card: NSView?
    init(_ win: WindowModel) {
        self.win = win
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
        layer?.cornerRadius = 10
        alphaValue = 0
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, win.previews !== self else { return }
        win.previews = self
        show(win.preview)
    }
    override func layout() {
        super.layout()
        card?.frame = bounds
    }
    override func hitTest(_ p: NSPoint) -> NSView? { win.preview == nil ? nil : super.hitTest(p) }

    func show(_ tab: WebTab?) {
        if let tab {
            card?.removeFromSuperview()
            let new = hosted(PreviewCard(win: win, tab: tab))
            new.frame = bounds
            addSubview(new)
            card = new
            isHidden = false
            layoutSubtreeIfNeeded()
        }
        guard let card else { return }
        Glide.fade(self, to: tab == nil ? 0 : 1)
        if tab != nil { Glide.grow(card) }
        Glide.start()
        if tab == nil {
            Glide.after {
                guard self.card === card, self.win.preview == nil else { return }
                card.removeFromSuperview()
                self.card = nil
                self.isHidden = true
            }
        }
    }
}

/// A link opened on top of the current tab.
struct PreviewCard: View {
    let win: WindowModel
    let tab: WebTab
    var body: some View {
        ZStack {
            Color.clear.contentShape(Rectangle()).onTapGesture { win.closePreview() }
            HStack(alignment: .top, spacing: 8) {
                Panes(tabs: [tab], weights: [1], stacked: false, focused: nil, onFocus: { _ in }, onResize: { _ in })
                    // The shadow of a plain shape, so that the page itself need not be drawn twice.
                    .background { RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.4)).shadow(color: .black.opacity(0.4), radius: 24, y: 8) }
                VStack(spacing: 6) {
                    round("xmark", "Close Preview") { win.closePreview() }
                    round("arrow.up.left.and.arrow.down.right", "Open as Tab") { win.keepPreview() }
                    round("rectangle.split.2x1", "Open Beside Current Tab") { win.keepPreview(split: true) }
                }
            }.padding(.leading, 60).padding(.trailing, 16).padding(.vertical, 22)
        }
    }
    private func round(_ symbol: String, _ help: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 32, height: 32)
                .background(.regularMaterial, in: Circle()).contentShape(Circle())
        }.buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}
