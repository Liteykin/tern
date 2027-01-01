import Foundation

/// Reads Safari's Bookmarks.plist (synced across iCloud devices) without touching Safari's files.
package struct SafariImport {
    package struct Report: Equatable, Sendable {
        package var tabs = 0, folders = 0
    }
    package struct Failure: LocalizedError {
        package let errorDescription: String?
    }

    private var rootItems: [String] = []
    private var items: [String: Item] = [:]
    private var report = Report()

    package init(_ data: Data) throws {
        guard let root = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let children = root["Children"] as? [[String: Any]]
        else {
            throw Failure(errorDescription: "This file does not look like Safari bookmarks.")
        }
        for child in children {
            let title = child["Title"] as? String ?? ""
            // Skip internal Safari containers like History and Proxies.
            if title == "History" || title == "BookmarksMenu" && (child["Children"] as? [[String: Any]])?.isEmpty != false {
                continue
            }
            if let id = convert(child, renameTopLevel: true) { rootItems.append(id) }
        }
        if report.tabs == 0 { throw Failure(errorDescription: "No bookmarks were found in Safari.") }
    }

    private mutating func convert(_ node: [String: Any], renameTopLevel: Bool = false) -> String? {
        let kind = node["WebBookmarkType"] as? String ?? ""
        switch kind {
        case "WebBookmarkTypeLeaf":
            guard let url = node["URLString"] as? String, url.hasPrefix("http://") || url.hasPrefix("https://") else { return nil }
            let uri = node["URIDictionary"] as? [String: Any]
            let title = (uri?["title"] as? String) ?? (node["Title"] as? String) ?? ""
            let item = Item(url: url, title: title, home: url)
            items[item.id] = item
            report.tabs += 1
            return item.id
        case "WebBookmarkTypeList":
            let rawChildren = node["Children"] as? [[String: Any]] ?? []
            let converted = rawChildren.compactMap { convert($0) }
            guard !converted.isEmpty else { return nil }
            let rawTitle = node["Title"] as? String ?? "Folder"
            let title: String =
                if renameTopLevel {
                    switch rawTitle {
                    case "BookmarksBar": "Favourites"
                    case "BookmarksMenu": "Bookmarks"
                    case "com.apple.ReadingList": "Reading List"
                    default: rawTitle
                    }
                } else {
                    rawTitle
                }
            let folder = Item(.folder(.init(children: converted, open: false)), name: title)
            items[folder.id] = folder
            report.folders += 1
            return folder.id
        default: return nil
        }
    }

    /// Merges Safari bookmarks into a pinned "Safari" folder in the current Space, skipping URLs already pinned there.
    package func merge(into state: inout BrowserState) -> Report {
        guard !rootItems.isEmpty else { return Report() }
        let existingURLs = Set(state.items.values.compactMap { $0.tab?.home ?? $0.tab?.url })
        var freshItems: [String: Item] = [:]
        var freshReport = Report()

        func prune(_ id: String) -> String? {
            guard var item = items[id] else { return nil }
            if let tab = item.tab {
                guard !existingURLs.contains(tab.url) else { return nil }
                freshItems[id] = item
                freshReport.tabs += 1
                return id
            }
            if var folder = item.folder {
                folder.children = folder.children.compactMap(prune)
                guard !folder.children.isEmpty else { return nil }
                item.folder = folder
                freshItems[id] = item
                freshReport.folders += 1
                return id
            }
            return nil
        }

        let top = rootItems.compactMap(prune)
        guard !top.isEmpty else { return Report() }
        for (id, item) in freshItems { state.items[id] = item }
        let container = Item(.folder(.init(children: top, open: true)), name: "Safari")
        state.items[container.id] = container
        state.edit(space: state.current) { $0.pinned.append(container.id) }
        state.repair()
        return freshReport
    }
}
