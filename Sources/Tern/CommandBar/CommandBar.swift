import SwiftUI
import TernCore

struct CommandBar: View {
    let win: WindowModel
    let core: Core
    private var on: Bool { win.isCommanding }
    private var editing: Bool { win.overlay == .command(editing: true) }
    @State private var text = ""
    @State private var rows: [Suggestion] = []
    @State private var at = 0
    @State private var asking: Task<Void, Never>?
    /// The site being searched, and the one Tab would search.
    @State private var site: SearchSite?
    @State private var offer: SearchSite?
    /// Shown only once there is something to go by: typed words, or the down arrow.
    @State private var isOpen = false
    @FocusState private var focused: Bool
    @Namespace private var highlight
    static let height: CGFloat = 56, rowHeight: CGFloat = 42

    /// The field stays in the middle of the window. What it finds hangs below it, as far as there is room.
    var body: some View {
        GeometryReader { g in
            let top = max(12, (g.size.height - Self.height) / 2), room = Int((g.size.height - top - Self.height - 36) / Self.rowHeight)
            bar(shown: isOpen ? Array(rows.prefix(max(2, room))) : [])
                .frame(maxWidth: .infinity).padding(.top, top)
        }
    }
    private func bar(shown: [Suggestion]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if let site {
                    HStack(spacing: 7) {
                        SiteIcon(url: URL(string: site.home), size: 15)
                        Text(site.name).font(.system(size: 14, weight: .medium))
                    }
                    .foregroundStyle(.white).padding(.leading, 8).padding(.trailing, 10).frame(height: 30)
                    .background(win.space.palette.top, in: RoundedRectangle(cornerRadius: 9)).fixedSize()
                    .onTapGesture { leaveSite() }.help("Press ⌫ to search everywhere again")
                    .transition(.scale(scale: 0.9, anchor: .leading).combined(with: .opacity))
                } else {
                    Image(systemName: win.splitTarget != nil ? "rectangle.split.2x1" : "magnifyingglass").font(.system(size: 16)).foregroundStyle(.secondary)
                }
                TextField(site?.title ?? (win.splitTarget != nil ? "Open beside this tab" : "Search, or go to an address"), text: $text)
                    .textFieldStyle(.plain).font(.system(size: 18)).focused($focused)
                    .onSubmit { choose(at) }
                    .onKeyPress(.downArrow) { step(1) }
                    .onKeyPress(.upArrow) { step(-1) }
                    .onKeyPress(.tab) { enterSite() ? .handled : step(1) }
                    // SwiftUI's own name for this key stands for a character that the key does not send.
                    .onKeyPress(keys: [.delete, "\u{7f}"]) { _ in
                        guard text.isEmpty, site != nil else { return .ignored }
                        leaveSite()
                        return .handled
                    }
                    .onExitCommand { win.dismiss() }
                if let offer, site == nil {
                    Button {
                        _ = enterSite()
                    } label: {
                        HStack(spacing: 7) {
                            SiteIcon(url: URL(string: offer.home), size: 15)
                            Text(offer.title).font(.system(size: 12)).lineLimit(1)
                            Text("tab").font(.system(size: 11, weight: .medium)).padding(.horizontal, 6).padding(.vertical, 2).background(
                                .primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                        }.foregroundStyle(.secondary).contentShape(Rectangle())
                    }.buttonStyle(.plain).fixedSize().accessibilityLabel("\(offer.title). Press Tab")
                }
            }.padding(.horizontal, 18).frame(height: Self.height)
            if !shown.isEmpty {
                Divider()
                VStack(spacing: 2) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { n, s in
                        row(s, on: n == at).onTapGesture { choose(n) }.accessibilityAction { choose(n) }.onHover { if $0 { at = n } }
                    }
                }.padding(8)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.snappy(duration: 0.16), value: shown.map(\.id))
        .animation(.snappy(duration: 0.12), value: at)
        .frame(maxWidth: 620)
        .background(Surface())
        .background { Glow(tint: win.space.palette, on: on) }
        .padding(.horizontal, 16)
        .onAppear { if on { start() } }
        .onChange(of: win.overlay) {
            if on {
                start()
            } else {
                asking?.cancel()
                focused = false
            }
        }
        .onChange(of: text) { if on { refresh() } }
        .onChange(of: turn) { if on { refresh(isNews: false) } }
        // The site on offer gets its own icon, so that it is there by the time Tab is pressed.
        .task(id: offer?.home ?? site?.home) { if !core.isPrivate, let home = offer?.home ?? site?.home { await Icons.shared.fetch(URL(string: home)) } }
    }

    private var turn: Int { if #available(macOS 15.4, *) { Keywords.shared.turn } else { 0 } }
    private func start() {
        site = nil
        isOpen = false
        text = editing ? win.page?.url?.absoluteString ?? "" : ""
        refresh()
        focused = true
        if editing { DispatchQueue.main.async { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) } }
    }

    private func row(_ s: Suggestion, on: Bool) -> some View {
        HStack(spacing: 12) {
            icon(s).frame(width: 18)
            Text(s.title).font(.system(size: 14)).lineLimit(1)
            Text(s.detail).font(.system(size: 12)).foregroundStyle(on ? .white.opacity(0.8) : .secondary).lineLimit(1)
            Spacer(minLength: 8)
            if case .show = s.action { Label("Switch to Tab", systemImage: "arrow.right").font(.system(size: 11, weight: .medium)).opacity(0.75) }
        }
        .foregroundStyle(on ? .white : .primary)
        .padding(.horizontal, 12).frame(height: 40)
        .background {
            if on {
                RoundedRectangle(cornerRadius: 9).fill(win.space.palette.top)
                    .matchedGeometryEffect(id: "barRow", in: highlight)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private func icon(_ s: Suggestion) -> some View {
        switch s.action {
        case .show(let id): SiteIcon(item: core.state.items[id])
        case .open(let address): SiteIcon(url: URL(string: address))
        case .command: Image(systemName: "command").font(.system(size: 13))
        case .keyword(let id, _): if #available(macOS 15.4, *) { ExtensionIcon(addOn: Extensions.shared[id], size: 16) }
        case .tool: Image(systemName: "puzzlepiece.extension").font(.system(size: 13))
        case .search: if let site { SiteIcon(url: URL(string: site.home)) } else { Image(systemName: "magnifyingglass").font(.system(size: 13)) }
        }
    }

    private func refresh(isNews: Bool = true) {
        if #available(macOS 15.4, *), site == nil, !core.isPrivate, let own = Keywords.shared.rows(text, isNews: isNews) {
            asking?.cancel()
            (rows, offer, isOpen) = (own, nil, true)
            at = min(at, own.count - 1)
            return
        }
        let found = core.suggest(text, on: site)
        (rows, offer) = (found.rows, found.site)
        if site == nil { rows.insert(contentsOf: Servers.shared.suggest(text), at: min(1, rows.count)) }
        at = 0
        isOpen = !text.isEmpty && !(editing && text == win.page?.url?.absoluteString)
        asking?.cancel()
        guard !core.isPrivate, text.count > 1, !(editing && text == win.page?.url?.absoluteString) else { return }
        asking = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            // Several words may describe a page read before. That takes a few milliseconds and stays on this Mac.
            if site == nil, text.split(separator: " ").count > 2 {
                let asked = text, pages = await core.likely(asked)
                guard !Task.isCancelled, asked == text, site == nil else { return }
                let known = Set(rows.compactMap(\.page))
                rows += pages.filter { !known.contains($0.url) }.map {
                    Suggestion(title: $0.title.isEmpty ? $0.url : $0.title, detail: URL(string: $0.url)?.host ?? "", action: .open($0.url))
                }
            }
            guard core.state.settings.suggestions else { return }
            let asked = text, place = site, more = await Ideas.fetch(asked, engine: place?.key ?? core.state.settings.searchEngine)
            guard !Task.isCancelled, asked == text, place == site else { return }
            let known = Set(rows.map { $0.title.lowercased() })
            rows += more.filter { !known.contains($0.lowercased()) }.prefix(max(0, 9 - rows.count)).compactMap { t in
                core.search(t, on: place).map { Suggestion(title: t, detail: "", action: .search($0.absoluteString)) }
            }
        }
    }
    /// Turns the bar over to the site that was named, as if its own search field had been clicked.
    private func enterSite() -> Bool {
        guard site == nil, let new = offer else { return false }
        withAnimation(.snappy(duration: 0.16)) { site = new }
        if text.isEmpty { refresh() } else { text = "" }
        return true
    }
    private func leaveSite() {
        withAnimation(.snappy(duration: 0.16)) { site = nil }
        refresh()
    }
    private func step(_ by: Int) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        // The first press on an empty field brings out what was used last.
        if !isOpen {
            isOpen = true
            return .handled
        }
        at = (at + by + rows.count) % rows.count
        return .handled
    }
    private func choose(_ n: Int) {
        // With nothing typed and nothing shown there is nothing to choose, except the site itself.
        guard rows.indices.contains(n), isOpen || site != nil || !text.isEmpty else { return }
        win.run(rows[n], background: NSEvent.modifierFlags.contains(.command))
    }
}

/// A soft light around the search bar in the Space's colours. It swells as the bar opens and then keeps still, so it costs nothing afterwards.
private struct Glow: View {
    let tint: Tint
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        let colours = tint.glow
        ZStack {
            RoundedRectangle(cornerRadius: 30).fill(LinearGradient(colors: colours, startPoint: .topLeading, endPoint: .bottomTrailing))
                .padding(-14).blur(radius: 34).opacity(0.85)
            RoundedRectangle(cornerRadius: 18).stroke(LinearGradient(colors: colours.reversed(), startPoint: .leading, endPoint: .trailing), lineWidth: 4)
                .padding(-1).blur(radius: 4)
        }
        .scaleEffect(on || still ? 1 : 0.92).opacity(on ? 1 : 0)
        .animation(still ? nil : .smooth(duration: 0.6), value: on)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
