import AppKit
import TernCore
import WebKit

// What the rest of the browser needs to know about extensions, on every version of macOS it runs on.

/// Whether an address belongs to an extension.
nonisolated func isExtension(_ url: URL) -> Bool { url.scheme?.lowercased().hasSuffix("-extension") == true }

/// The kind of web view that pages of an extension need.
func extensionPages(_ url: URL) -> WKWebViewConfiguration? {
    guard #available(macOS 15.4, *) else { return nil }
    return Extensions.shared.owner(of: url)?.context?.webViewConfiguration
}

/// Whether an extension shows one of its pages to a website.
func isShown(_ url: URL, by site: URL?) -> Bool {
    guard #available(macOS 15.4, *) else { return false }
    return Extensions.shared.owner(of: url)?.isOpen(url, to: site) == true
}

/// Turns off what extensions block, on a page they are to leave alone. Their scripts already stay away by themselves.
func quiet(_ page: WKWebpagePreferences, for url: URL) {
    guard #available(macOS 15.4, *) else { return }
    let names = Set(Extensions.shared.running.filter { $0.isBlocked(on: url) }.map(\.id))
    // Not in WebKit's public headers. Without it an extension goes on blocking there.
    let call = Selector(("_setContentRuleListsEnabled:exceptions:"))
    guard !names.isEmpty, page.responds(to: call) else { return }
    typealias Call = @convention(c) (AnyObject, Selector, Bool, NSSet) -> Void
    unsafeBitCast(page.method(for: call), to: Call.self)(page, call, true, names as NSSet)
}

@available(macOS 15.4, *)
extension Extensions {
    var keepsPasswords: Bool { running.contains { $0.record.keepsPasswords == true } }

    func visited(_ url: URL, title: String) {
        guard !running.isEmpty, let page = Core.shared.history.page(url.absoluteString) else { return }
        tell("history.onVisited", ExtensionCalls.item(page))
    }

    /// Runs what an extension has on a shortcut. The browser's own shortcuts come first.
    func handles(_ e: NSEvent, in w: WindowModel) -> Bool {
        guard !running.isEmpty, !w.core.isPrivate, let keys = Keys.pressed(e), MainMenu.user(of: keys, except: "") == nil else { return false }
        return running.contains { a in
            guard let c = a.context, let command = c.command(for: e), command.id != ExtensionPackage.wake else { return false }
            w.pressed = a.id
            return c.performCommand(for: e)
        }
    }
}
