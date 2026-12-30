import AppIntents
import AppKit
import CoreSpotlight
import TernCore

/// Handoff, Spotlight, Services and sharing.
@MainActor final class Apple: NSObject {
    static let shared = Apple()
    private var activity: NSUserActivity?
    private var indexed: [String: String] = [:]

    /// Offers the page on screen to the user's other devices. Private windows never do.
    func showing(_ page: WebTab?) {
        guard let page, page.core?.isPrivate == false, let u = page.url, ["http", "https"].contains(u.scheme), u.host != "localhost" else {
            activity?.invalidate()
            activity = nil
            return
        }
        guard u != activity?.webpageURL else { return }
        activity?.invalidate()
        let a = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        a.webpageURL = u
        a.title = page.title
        a.stands(for: page)
        a.becomeCurrent()
        activity = a
    }
    var offered: URL? { activity?.webpageURL }

    /// Lets Spotlight find pinned tabs and favourites. Only what changed is sent.
    func index(_ s: BrowserState, on: Bool) {
        var want: [String: String] = [:]
        func add(_ ids: [String]) {
            for id in ids { if let i = s.items[id] { if i.isTab, let u = i.tab?.url { want[id] = i.label + "\n" + u } else { add(i.children) } } }
        }
        if on {
            s.favorites.values.forEach(add)
            for space in s.spaces { add(space.pinned) }
        }
        guard want != indexed else { return }
        let gone = Array(Set(indexed.keys).subtracting(want.keys)), new = want.filter { indexed[$0.key] != $0.value }
        indexed = want
        let index = CSSearchableIndex(name: "tabs")
        if !gone.isEmpty { index.deleteSearchableItems(withIdentifiers: gone) }
        guard !new.isEmpty else { return }
        index.indexSearchableItems(
            new.map { id, text in
                let parts = text.split(separator: "\n", maxSplits: 1).map(String.init), a = CSSearchableItemAttributeSet(contentType: .url)
                a.title = parts.first
                a.contentDescription = parts.last
                return CSSearchableItem(uniqueIdentifier: id, domainIdentifier: "tabs", attributeSet: a)
            })
    }

    // The Services menu in other apps.
    @objc func openText(_ board: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let t = board.string(forType: .string), let u = Core.shared.resolve(t) else { return }
        AppDelegate.shared.openFromOutside(u)
        NSApp.activate()
    }

    func share(_ page: WebTab?, from view: NSView?) {
        guard let u = page?.url, let view else { return }
        NSSharingServicePicker(items: [u]).show(
            relativeTo: NSRect(x: 20, y: view.isFlipped ? 60 : view.bounds.height - 60, width: 1, height: 1), of: view, preferredEdge: .maxX)
    }
}
