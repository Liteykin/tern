import SwiftUI
import TernCore
import WebKit

struct RootView: View {
    let win: WindowModel
    let core: Core
    var body: some View {
        ZStack(alignment: .topLeading) {
            WindowBackdrop(win: win, core: core)
            // What lies behind an open panel is out of reach for VoiceOver too.
            StageView(win: win, core: core).accessibilityHidden(win.overlay != nil && !win.isStyling)
            Overlays(win: win, core: core)
        }
        .ignoresSafeArea()
        .frame(minWidth: 640, minHeight: 420)
    }
}

private struct Overlays: View {
    let win: WindowModel
    let core: Core
    var body: some View {
        ZStack {
            if let o = win.overlay, !win.isCommanding {
                // The style editor leaves the page clear, so it can be seen and clicked.
                if !win.isStyling { Color.black.opacity(0.18).contentShape(Rectangle()).onTapGesture { win.dismiss() }.transition(.opacity) }
                Group {
                    switch o {
                    case .command: EmptyView()
                    case .newSpace: SpaceEditor(win: win, core: core, space: nil)
                    case .editSpace(let id): SpaceEditor(win: win, core: core, space: core.state.space(id))
                    case .welcome: Welcome(win: win)
                    case .importBrowser(let browser): ImportSheet(win: win, core: core, initialBrowser: browser)
                    case .style(let host): StyleEditor(win: win, core: core, host: host)
                    case .feed: FeedEditor(win: win, core: core)
                    case .tool(let server, let name): if let (s, t) = Servers.shared.find(server, name) { ToolPanel(win: win, server: s, tool: t) }
                    case .icon(let id): IconEditor(win: win, core: core, id: id)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.scale(scale: 0.96).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: win.overlay)
        // Kept ready once it has been needed, or a moment after launch.
        if win.isWarm || win.isCommanding { BarView(win: win, core: core).allowsHitTesting(win.isCommanding) }
        HoverPreview(win: win, core: core)
        ZStack {
            if !win.switcher.isEmpty {
                TabSwitcher(win: win, core: core).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.scale(scale: 0.95).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.16), value: win.switcher.isEmpty)
        PageOverlays(win: win)
    }
}

/// What any page can bring up over its window.
struct PageOverlays: View {
    let win: WindowModel
    var body: some View {
        if let c = win.login, c.tab == win.page?.id {
            LoginCardView(win: win, card: c)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: c.at == nil ? .topTrailing : .topLeading)
                .offset(x: c.at.map { min($0.x, max(0, (win.window?.frame.width ?? 0) - 290)) } ?? -20, y: c.at.map { $0.y + 6 } ?? 20)
                .transition(.opacity)
        }
        if win.capturing { CaptureArea(win: win) }
        if let c = win.linkCard {
            // Under the link, or above it where there is no room below.
            GeometryReader { g in
                let above = c.at.y > g.size.height - 210
                LinkCardView(card: c).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: above ? .bottomLeading : .topLeading)
                    .offset(x: max(8, min(c.at.x, g.size.width - 350)), y: above ? c.at.y - g.size.height - 28 : c.at.y + 8)
            }.transition(.opacity).allowsHitTesting(false)
        }
        if #available(macOS 15, *), win.translation != nil { TranslatorView(win: win) }
        if let toast = win.toast {
            Text(toast).font(.system(size: 12, weight: .medium)).padding(.horizontal, 14).padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule()).shadow(color: .black.opacity(0.2), radius: 10, y: 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 22)
                .transition(.move(edge: .top).combined(with: .opacity)).allowsHitTesting(false)
        }
    }
}

private struct HoverPreview: View {
    let win: WindowModel
    let core: Core
    var body: some View {
        if let c = win.hoverCard, let item = core.state.items[c.id] {
            TabPreview(item: item, image: core.pool.thumbnail(c.id))
                .background(Surface(radius: 12)).clipShape(RoundedRectangle(cornerRadius: 12)).shadow(color: .black.opacity(0.28), radius: 18, y: 6)
                .offset(x: win.sidebarStart + win.sidebarWidth + (win.sidebarShown ? 6 : 16), y: max(8, c.y - 24))
                .transition(.opacity.combined(with: .offset(x: -6))).allowsHitTesting(false)
        }
    }
}

private struct WindowBackdrop: View {
    let win: WindowModel
    let core: Core
    var body: some View {
        Backdrop(tint: win.space.palette, isPrivate: core.isPrivate, next: win.swipeTarget?.palette, blend: abs(win.swipe) / win.sidebarWidth)
    }
}

private struct TabSwitcher: View {
    let win: WindowModel
    let core: Core
    @Namespace private var activeCard
    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(win.switcher.enumerated()), id: \.element) { n, id in
                if let i = core.state.items[id] {
                    let shown = i.isSplit ? i.children.first.flatMap { core.state.items[$0] } : i
                    VStack(spacing: 10) {
                        SiteIcon(item: shown, size: 34)
                        Text(i.label == "Split View" ? (shown?.label ?? i.label) : i.label).font(.system(size: 11)).lineLimit(2).multilineTextAlignment(.center)
                    }
                    .frame(width: 104, height: 100).padding(6)
                    .background {
                        if n == win.switcherIndex {
                            RoundedRectangle(cornerRadius: 12).fill(.primary.opacity(0.16))
                                .matchedGeometryEffect(id: "switcherCard", in: activeCard)
                        }
                    }
                    .scaleEffect(n == win.switcherIndex ? 1.03 : 0.98)
                }
            }
        }
        .animation(.snappy(duration: 0.16), value: win.switcherIndex)
        .padding(10).background(Surface(radius: 18)).shadow(color: .black.opacity(0.3), radius: 30, y: 10)
    }
}
