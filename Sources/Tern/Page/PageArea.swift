import SwiftUI
import TernCore
import UniformTypeIdentifiers
import WebKit

struct PageArea: View {
    let win: WindowModel
    let core: Core
    private let drag = Drag.shared
    var body: some View {
        let shown = win.shown
        ZStack {
            if shown.isEmpty {
                VStack(spacing: 10) {
                    Text("Nothing open").font(.system(size: 17, weight: .semibold))
                    Text("Press ⌘T to search or go somewhere").font(.system(size: 13)).opacity(0.7)
                }
                .foregroundStyle(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            } else {
                VStack(spacing: 6) {
                    if win.hasToolbar, let p = win.page { PageBar(win: win, tab: p) }
                    HStack(spacing: 0) {
                        Panes(
                            tabs: shown.map { win.tab($0) }, weights: win.selected?.split?.weights ?? [1],
                            stacked: win.selected?.split?.stacked ?? false, focused: win.focusedItem?.id,
                            onFocus: { win.focusedPane = $0 },
                            onResize: { w in if let id = win.selectedID { core.change { $0.resize(id, to: w) } } })
                        if #available(macOS 15.4, *), win.panel != nil { SidePanel(win: win) }
                    }
                }
            }
            if let id = drag.id, id != win.selectedID, !shown.contains(where: { $0.id == id }), !shown.isEmpty { SplitZone(win: win) }
            PreviewView(win: win)
        }
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: 0) {
                if win.finding {
                    FindBar(win: win).padding(14)
                        .transition(.move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                }
                if #available(macOS 15.4, *), !core.isPrivate, let tab = win.page { ExtensionOffer(win: win, tab: tab) }
            }
            .animation(.snappy(duration: 0.18), value: win.finding)
        }
    }
}

/// The full address and page tools, above the page.
private struct PageBar: View {
    let win: WindowModel
    let tab: WebTab
    var body: some View {
        HStack(spacing: 2) {
            IconButton(symbol: "arrow.left", help: "Back", on: tab.canGoBack) { tab.web.goBack() }
            IconButton(symbol: "arrow.right", help: "Forward", on: tab.canGoForward) { tab.web.goForward() }
            IconButton(symbol: "arrow.clockwise", help: "Reload") { tab.reload() }
            Button {
                win.overlay = .command(editing: true)
            } label: {
                Text(tab.url?.absoluteString ?? "").font(.system(size: 12)).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).frame(height: 26).background(.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7)).contentShape(
                        Rectangle())
            }.buttonStyle(.plain).padding(.horizontal, 6).accessibilityLabel("Address")
            if #available(macOS 15.4, *) { ExtensionMenu(win: win).padding(.horizontal, 4) }
            IconButton(symbol: "camera", help: "Capture Page") { win.command("capture") }
            IconButton(symbol: "hammer", help: "Show Web Inspector") { tab.inspect() }
        }
        .frame(height: 28).environment(\.colorScheme, win.space.palette.isPale && !win.core.isPrivate ? .light : .dark)
    }
}

/// Covers the page while a tab is dragged, and shows where the new pane would go.
private struct SplitZone: View {
    let win: WindowModel
    @State private var stacked: Bool?
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: stacked == true ? .bottom : .trailing) {
                Color.black.opacity(stacked == nil ? 0.001 : 0.15)
                if let stacked {
                    RoundedRectangle(cornerRadius: 10).fill(win.space.palette.top.opacity(0.75))
                        .overlay {
                            Label("Open Here", systemImage: stacked ? "rectangle.split.1x2" : "rectangle.split.2x1").font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .frame(width: stacked ? nil : g.size.width / 2, height: stacked ? g.size.height / 2 : nil).padding(6)
                }
            }
            .animation(.snappy(duration: 0.18), value: stacked)
            .onDrop(of: [.text], delegate: Zone(win: win, height: g.size.height, stacked: $stacked))
        }.clipShape(RoundedRectangle(cornerRadius: 10))
    }
    struct Zone: DropDelegate {
        let win: WindowModel
        let height: CGFloat
        @Binding var stacked: Bool?
        func dropUpdated(info: DropInfo) -> DropProposal? {
            stacked = info.location.y > height * 0.65
            return DropProposal(operation: .move)
        }
        func dropExited(info: DropInfo) { stacked = nil }
        func performDrop(info: DropInfo) -> Bool {
            MainActor.assumeIsolated {
                let down = info.location.y > height * 0.65
                stacked = nil
                guard let id = Drag.shared.id, let here = win.focusedItem?.id else { return false }
                Drag.shared.end()
                win.join(here, id, stacked: down)
                return true
            }
        }
    }
}

struct FailureView: View {
    var message: String
    var host: String?
    var retry: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark").font(.system(size: 30)).foregroundStyle(.secondary)
            Text(host.map { "\($0) did not open" } ?? "This page did not open").font(.system(size: 17, weight: .semibold))
            Text(message).font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            Button("Try Again", action: retry).controlSize(.large)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .textBackgroundColor))
    }
}
