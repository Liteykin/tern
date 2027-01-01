import AppKit
import SwiftUI
import TernCore
import WebKit

/// A small window with one page and no tabs: for links from other apps, quick looks and sign-in popups.
@MainActor final class LittleTern: NSObject, NSWindowDelegate {
    private(set) static var open: [LittleTern] = []
    let window: BareWindow
    let model: WindowModel
    let tab: WebTab
    /// Opened at a size of its choosing by a page, which it belongs to. It is neither archived nor closed after a while.
    private let isPopup: Bool
    private var isKept = false
    private var closing: Task<Void, Never>?
    private var name: Any?

    static func of(_ w: NSWindow?) -> LittleTern? { open.first { $0.window === w } }
    static func holding(_ id: String, in core: Core) -> LittleTern? { open.first { $0.tab.id == id && $0.tab.core === core } }

    /// Menu commands that make no sense without tabs.
    static let without: Set = [
        "toggle_sidebar", "reveal", "toggle_toolbar", "add_split", "close_pane", "style", "toggle_pin", "new_folder", "clear_today", "new_note_split",
        "next_tab", "previous_tab", "next_space", "previous_space",
    ]

    /// Without an address it opens empty and asks for one.
    @discardableResult static func open(_ url: URL?, core: Core, like other: WebTab? = nil, profile: String? = nil) -> LittleTern {
        let t = WebTab(
            id: UUID().uuidString, core: core, profile: profile ?? core.state.space(core.state.current)?.profile ?? "default", listed: false, for: url)
        if let state = other?.web.interactionState {
            t.url = url
            t.title = other?.title ?? ""
            t.web.interactionState = state
        }
        if t.web.url == nil, let url { t.load(url) }
        return show(t)
    }

    @discardableResult static func show(_ tab: WebTab, popup: NSSize? = nil) -> LittleTern {
        let l = LittleTern(tab, popup: popup)
        open.append(l)
        if l.model.isBlank { l.model.overlay = .command(editing: false) }
        l.window.makeKeyAndOrderFront(nil)
        l.model.focusPage()
        l.waitToClose()
        return l
    }

    private init(_ tab: WebTab, popup: NSSize?) {
        self.tab = tab
        isPopup = popup != nil
        let core = tab.core ?? .shared
        model = WindowModel(core: core, lone: tab)
        let size =
            popup.map { NSSize(width: $0.width, height: $0.height + LittleBar.height) } ?? Core.defaults.string(forKey: "littleSize").map(NSSizeFromString)
            ?? NSSize(width: 900, height: 680)
        window = BareWindow(model, size: size)
        super.init()
        tab.window = model
        window.minSize = NSSize(width: 380, height: 260)
        window.delegate = self
        window.animationBehavior = .documentWindow
        // It comes up over whatever is on screen, another app's full screen included, and does not take a screen of its own.
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.contentView = NSHostingView(rootView: LittleView(win: model, tab: tab, keep: { [weak self] in self?.keep(in: $0) }))
        window.setFrame(Self.place(size), display: false)
        name = Watching {
            tab.title.isEmpty ? tab.url?.host ?? "Little Tern" : tab.title
        } _: { [weak window] in
            window?.title = $0
        }
        if #available(macOS 15.4, *) { Extensions.shared.opened(model) }
    }

    /// A little above the middle of the screen the pointer is on. More of them step down and to the right.
    private static func place(_ size: NSSize) -> NSRect {
        let at = NSEvent.mouseLocation
        let room = (NSScreen.screens.first { NSMouseInRect(at, $0.frame, false) } ?? NSScreen.main)?.visibleFrame ?? NSRect(origin: .zero, size: size)
        // Leave enough margin around the first window for a 26 pt cascade to fit even on compact screens.
        let s = NSSize(width: min(max(size.width, 380), room.width - 60), height: min(max(size.height, 260), room.height - 60))
        let first = NSRect(x: room.midX - s.width / 2, y: room.midY - s.height / 2 + (room.height - s.height) * 0.1, width: s.width, height: s.height)
        guard let last = open.last?.window.frame else { return first.integral }
        let next = NSRect(x: last.minX + 26, y: last.maxY - 26 - s.height, width: s.width, height: s.height)
        return (room.contains(next) ? next : first).integral
    }

    /// Moves the page into a Space as a tab.
    func keep(in space: String? = nil) {
        guard !model.isBlank, tab.url != nil else { return }
        let w = AppDelegate.shared.browserWindow(for: model.core)
        if let space { w.model.show(space: space, animated: false) }
        // This window has to let go of the page before the other one can show it.
        window.animationBehavior = .none
        window.contentView = nil
        guard let id = w.model.take(tab) else { return }
        isKept = true
        w.bringForward()
        w.model.select(id)
        window.close()
    }

    /// Nobody has to tidy these windows up: after some hours without use they go to the archive.
    func waitToClose() {
        closing?.cancel()
        let hours = model.core.state.settings.littleHours
        guard hours > 0, !isPopup else { return }
        closing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(hours * 3600), tolerance: .seconds(hours * 60))
            guard !Task.isCancelled, let self else { return }
            let typed = await self.tab.holdsUnsentText()
            guard !Task.isCancelled else { return }
            if typed || self.model.core.pool.playing.contains(self.tab.id) || (NSApp.isActive && self.window.isKeyWindow) { return self.waitToClose() }
            self.putAway(auto: true)
            self.window.close()
        }
    }

    /// Leaves the page in the archive, where ⇧⌘T and search find it.
    func putAway(auto: Bool) {
        guard !isPopup, !isKept, let u = tab.url, ["http", "https"].contains(u.scheme) else { return }
        isKept = true
        model.core.change { $0.putAway(u.absoluteString, title: tab.title, in: model.spaceID, auto: auto) }
    }

    func windowDidBecomeKey(_ n: Notification) {
        model.pageShown()
        waitToClose()
        if #available(macOS 15.4, *) { Extensions.shared.focused(model) }
    }
    func windowDidResignKey(_ n: Notification) { waitToClose() }
    func windowDidEndLiveResize(_ n: Notification) { if !isPopup { Core.defaults.set(NSStringFromSize(window.frame.size), forKey: "littleSize") } }

    func windowWillClose(_ n: Notification) {
        closing?.cancel()
        name = nil
        Self.open.removeAll { $0 === self }
        model.core.windows.remove(model)
        let ours = !tab.isListed
        if #available(macOS 15.4, *) { Extensions.shared.closed(model) }
        guard ours else { return }
        putAway(auto: false)
        model.core.pool.sound(tab.id, on: false)
        Media.shared.gone(tab.id)
        tab.web.pauseAllMediaPlayback(completionHandler: nil)
        // Taking a page apart is slow, so it waits until the window is out of sight.
        Glide.after(0.4) { [self] in
            tab.stop()
            window.contentView = nil
        }
    }
}

private struct LittleView: View {
    let win: WindowModel
    let tab: WebTab
    var keep: (String?) -> Void
    var body: some View {
        ZStack(alignment: .topLeading) {
            Backdrop(tint: win.space.palette, isPrivate: win.core.isPrivate)
            VStack(spacing: 0) {
                LittleBar(win: win, tab: tab, keep: keep)
                ZStack {
                    if win.isBlank {
                        Color.clear
                    } else {
                        Panes(tabs: [tab], weights: [1], stacked: false, focused: nil, onFocus: { _ in }, onResize: { _ in })
                    }
                }.padding([.horizontal, .bottom], 6)
                    .overlay(alignment: .topTrailing) {
                        if win.finding {
                            FindBar(win: win).padding(14)
                                .transition(.move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                        }
                    }
                    .animation(.snappy(duration: 0.18), value: win.finding)
            }
            if win.isWarm || win.isCommanding { BarView(win: win, core: win.core).allowsHitTesting(win.isCommanding) }
            PageOverlays(win: win)
        }.ignoresSafeArea()
    }
}

private struct LittleBar: View {
    static let height: CGFloat = 40
    let win: WindowModel
    let tab: WebTab
    var keep: (String?) -> Void
    @State private var hover = false
    var body: some View {
        HStack(spacing: 2) {
            Spacer().frame(width: 76)
            if !win.isBlank {
                NavButtons(tab: tab)
                address.frame(maxWidth: .infinity)
                if #available(macOS 15.4, *) { ExtensionMenu(win: win).padding(.trailing, 6) }
                keeper
            } else {
                Spacer()
            }
        }
        .padding(.trailing, 8).frame(height: Self.height).background(DragStrip())
        .environment(\.colorScheme, win.space.palette.isPale && !win.core.isPrivate ? .light : .dark)
    }

    private var address: some View {
        HStack(spacing: 6) {
            if tab.url?.scheme == "http" { Image(systemName: "lock.open").font(.system(size: 10)).help("This connection is not encrypted") }
            Text(tab.url?.host?.replacingOccurrences(of: "www.", with: "") ?? tab.title).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(
                .middle)
            Button {
                win.copyURL()
            } label: {
                Image(systemName: "link").font(.system(size: 10, weight: .medium))
            }
            .buttonStyle(.plain).help("Copy Link").accessibilityLabel("Copy Link").opacity(hover ? 1 : 0)
        }
        .padding(.leading, 28).padding(.trailing, 10).frame(height: 26)
        .background(.primary.opacity(hover ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { win.overlay = .command(editing: true) }
        .help(tab.url?.absoluteString ?? "")
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityLabel("Address, \(tab.url?.host ?? "")")
        .accessibilityAction { win.overlay = .command(editing: true) }
    }

    /// Sends the page to the Space in use, or to another one from the menu beside it.
    private var keeper: some View {
        HStack(spacing: 0) {
            Button {
                keep(nil)
            } label: {
                ViewThatFits(in: .horizontal) {
                    label("Open in \(win.space.title)", keys: true).fixedSize()
                    label("Open in \(win.space.title)").fixedSize()
                    label("Open").fixedSize()
                }.padding(.leading, 10).padding(.trailing, 8).frame(height: 26).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Open in \(win.space.title) (⌘O)").accessibilityLabel("Open in \(win.space.title)")
            if win.core.state.spaces.count > 1 {
                Rectangle().fill(.primary.opacity(0.2)).frame(width: 1, height: 14)
                Menu {
                    ForEach(win.core.state.spaces) { s in Button("Open in \(s.title)") { keep(s.id) } }
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24, height: 26).help("Open in Another Space").accessibilityLabel(
                    "Open in Another Space")
            }
        }.background(.primary.opacity(0.14), in: RoundedRectangle(cornerRadius: 7)).layoutPriority(1).disabled(tab.url == nil)
    }
    private func label(_ text: String, keys: Bool = false) -> some View {
        HStack(spacing: 7) {
            Text(text).font(.system(size: 12, weight: .medium)).lineLimit(1)
            if keys { Text("⌘O").font(.system(size: 11)).opacity(0.6) }
        }
    }
}

/// Moves the window, as a title bar would.
private struct DragStrip: NSViewRepresentable {
    func makeNSView(context: Context) -> Strip { Strip() }
    func updateNSView(_ v: Strip, context: Context) {}
    final class Strip: NSView {
        override func mouseDown(with e: NSEvent) { if e.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: e) } }
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    }
}
