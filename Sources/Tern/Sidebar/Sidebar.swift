import SwiftUI
import TernCore
import UniformTypeIdentifiers
import WebKit

struct Sidebar: View {
    let win: WindowModel
    let core: Core

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SidebarToolbar(win: win, pool: core.pool)
            if !win.hasToolbar { AddressPill(win: win) }
            if #available(macOS 15.4, *) { ExtensionBar(win: win) }
            if !win.favorites.isEmpty || !core.isPrivate { FavoritesGrid(win: win, core: core) }
            Pager(win: win, core: core).padding(.horizontal, -10)
            UpdateChip()
            AssistantChip()
            MeetingChip()
            NowPlaying(win: win, core: core)
            SpaceSwitcher(win: win, core: core)
        }
        .padding(.horizontal, 10).padding(.bottom, 8)
        .clipped()
        .environment(\.colorScheme, win.space.palette.isPale && !core.isPrivate ? .light : .dark)
    }
}

private struct SidebarToolbar: View {
    let win: WindowModel
    let pool: TabPool
    var body: some View {
        HStack(spacing: 2) {
            // Room for the window buttons, which sit on the Library while that is open.
            Spacer().frame(width: win.library == nil ? 66 : 0).animation(.smooth(duration: Glide.time), value: win.library == nil)
            IconButton(symbol: "sidebar.left", help: "Hide Sidebar") { win.toggleSidebar() }
            Spacer()
            if !win.hasToolbar, let id = win.focusedItem?.id, let t = win.preview ?? pool.existing(id) { NavButtons(tab: t) }
        }.frame(height: 40)
    }
}

struct NavButtons: View {
    let tab: WebTab
    var body: some View {
        IconButton(symbol: "arrow.left", help: "Back", on: tab.canGoBack) { tab.web.goBack() }
        IconButton(symbol: "arrow.right", help: "Forward", on: tab.canGoForward) { tab.web.goForward() }
        IconButton(symbol: tab.loading ? "xmark" : "arrow.clockwise", help: tab.loading ? "Stop" : "Reload") {
            if tab.loading { tab.web.stopLoading() } else { tab.reload() }
        }
    }
}

private struct AddressPill: View {
    let win: WindowModel
    @State private var hover = false
    var body: some View {
        let url = win.focusedItem?.url
        HStack(spacing: 6) {
            if url?.scheme == "http" { Image(systemName: "lock.open").font(.system(size: 10)).help("This connection is not encrypted") }
            Text(url?.host?.replacingOccurrences(of: "www.", with: "") ?? "Search or enter an address")
                .font(.system(size: 13)).lineLimit(1).opacity(url == nil ? 0.6 : 0.95)
            Spacer(minLength: 0)
            if #available(macOS 15.4, *) { ExtensionMenu(win: win) }
            if hover, url != nil {
                Button {
                    win.copyURL()
                } label: {
                    Image(systemName: "link").font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(TactileButtonStyle()).help("Copy Link")
                .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 11).frame(height: 34)
        .background(.primary.opacity(hover ? 0.18 : 0.12), in: RoundedRectangle(cornerRadius: 10))
        .animation(.snappy(duration: 0.14), value: hover)
        .contentShape(Rectangle())
        .onTapGesture { win.overlay = .command(editing: win.selected != nil) }
        .onHover { hover = $0 }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityLabel("Address")
        .accessibilityAction { win.overlay = .command(editing: win.selected != nil) }
    }
}
