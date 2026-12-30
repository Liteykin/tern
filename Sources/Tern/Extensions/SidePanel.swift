import AppKit
import SwiftUI
import TernCore
import WebKit

@available(macOS 15.4, *)
extension WindowModel {
    /// The button of an extension, or the last one that was pressed.
    func anchor(for id: String) -> NSView? { anchors.object(forKey: id as NSString) }

    /// What an extension wants in its panel for the tab in front.
    private func path(of a: AddOn) -> String? {
        let p = a.panels[focusedItem?.id] ?? a.panels[nil]
        return p?.isOn == false ? nil : p?.path ?? a.panels[nil]?.path ?? a.manifest?.panel
    }
    func open(panelOf a: AddOn) throws {
        guard let path = path(of: a) else { throw Oops("No active side panel for this tab.") }
        let old = panel
        withAnimation(.smooth(duration: Glide.time)) { panel = (a.id, path) }
        if old?.id != a.id { a.ears.tell("sidePanel.onOpened", ["path": .string(path), "windowId": -1]) }
    }
    func toggle(panelOf a: AddOn) {
        if panel?.id == a.id { closePanel() } else { do { try open(panelOf: a) } catch { say(error.localizedDescription) } }
    }
    func closePanel() {
        if let panel { Extensions.shared[panel.id]?.ears.tell("sidePanel.onClosed", ["path": .string(panel.path), "windowId": -1]) }
        withAnimation(.smooth(duration: Glide.time)) { panel = nil }
    }
    /// Some extensions show something else beside every tab, or nothing.
    func panelFollows() {
        guard let now = panel, let a = Extensions.shared[now.id] else { return }
        guard let path = path(of: a) else { return closePanel() }
        if path != now.path { panel = (a.id, path) }
    }
}

/// A page of an extension beside the page of the tab.
@available(macOS 15.4, *)
struct SidePanel: View {
    let win: WindowModel
    @State private var start: CGFloat?
    var body: some View {
        if let panel = win.panel, let a = Extensions.shared[panel.id] {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    ExtensionIcon(addOn: a, size: 16)
                    Text(a.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    IconButton(symbol: "xmark", help: "Close Side Panel") { win.closePanel() }
                }.padding(.leading, 12).padding(.trailing, 6).frame(height: 36)
                PanelPage(addOn: a, path: panel.path)
            }
            .frame(width: win.panelWidth).background(Color(nsColor: .windowBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: 10))
            .padding(.leading, 8)
            .overlay(alignment: .leading) {
                Color.clear.frame(width: 8).contentShape(Rectangle()).onHover { $0 ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
                    .gesture(
                        DragGesture(coordinateSpace: .global).onChanged { g in
                            let from = start ?? win.panelWidth
                            start = from
                            win.panelWidth = min(max(from - g.translation.width, WindowModel.panelWidths.lowerBound), WindowModel.panelWidths.upperBound)
                        }.onEnded { _ in start = nil })
            }
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }
}

@available(macOS 15.4, *)
private struct PanelPage: NSViewRepresentable {
    let addOn: AddOn
    let path: String
    func makeCoordinator() -> Guide { Guide() }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        guard let c = addOn.context, let url = URL(string: path, relativeTo: c.baseURL)?.absoluteURL, url.host() == c.baseURL.host(),
            context.coordinator.shows != url
        else { return }
        context.coordinator.shows = url
        for old in v.subviews { old.removeFromSuperview() }
        guard let configuration = c.webViewConfiguration else { return }
        let web = WKWebView(frame: v.bounds, configuration: configuration)
        web.autoresizingMask = [.width, .height]
        web.isInspectable = true
        web.uiDelegate = context.coordinator
        web.navigationDelegate = context.coordinator
        v.addSubview(web)
        web.load(URLRequest(url: url))
    }
    /// Links out of the panel open in the browser.
    final class Guide: NSObject, WKUIDelegate, WKNavigationDelegate {
        var shows: URL?
        func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = a.request.url { Extensions.shared.show(url) }
            return nil
        }
        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard a.targetFrame?.isMainFrame ?? true, let url = a.request.url, !isExtension(url), ["http", "https"].contains(url.scheme) else { return .allow }
            Extensions.shared.show(url)
            return .cancel
        }
        func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo) async {
            let a = NSAlert()
            a.messageText = m
            _ = await a.show(on: w.window)
        }
        func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo) async -> Bool {
            let a = NSAlert()
            a.messageText = m
            a.addButton(withTitle: "OK")
            a.addButton(withTitle: "Cancel")
            return await a.show(on: w.window) == .alertFirstButtonReturn
        }
    }
}
