import Foundation

/// Reads Safari's Bookmarks.plist (synced across iCloud devices) without touching Safari's files.
package struct SafariImport {
    package struct Report: Equatable, Sendable {
        package var tabs = 0, folders = 0
        package init(tabs: Int = 0, folders: Int = 0) { (self.tabs, self.folders) = (tabs, folders) }
    }
    package struct Failure: LocalizedError {
        package let errorDescription: String?
        package init(errorDescription: String?) { self.errorDescription = errorDescription }
    }

    private let folderName: String
    private var rootItems: [String] = []
    private var items: [String: Item] = [:]
    private var report = Report()

    package init(_ data: Data, folderName: String = "Safari") throws {
        self.folderName = folderName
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

    /// Parses standard Netscape HTML bookmark exports produced by Safari (`Export Bookmarks` / `.zip`) and Chrome.
    package init(bookmarksHTML html: String, folderName: String = "Safari") throws {
        self.folderName = folderName
        struct Frame {
            var name: String
            var children: [String] = []
        }
        var stack: [Frame] = [Frame(name: folderName)]
        var pendingFolder: String?

        let pattern = #"(?is)<h3[^>]*>(.*?)</h3>|<a\s+[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>|<dl\b[^>]*>|</dl>"#
        let regex = try NSRegularExpression(pattern: pattern)
        let ns = html as NSString
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: match.range).lowercased()
            if token.hasPrefix("<h3") {
                let raw = ns.substring(with: match.range(at: 1))
                pendingFolder = Self.decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if token.hasPrefix("<dl") {
                if let name = pendingFolder {
                    stack.append(Frame(name: name.isEmpty ? "Folder" : name))
                    pendingFolder = nil
                }
            } else if token.hasPrefix("</dl") {
                if stack.count > 1 {
                    let finished = stack.removeLast()
                    if !finished.children.isEmpty {
                        let folder = Item(.folder(.init(children: finished.children, open: false)), name: finished.name)
                        items[folder.id] = folder
                        report.folders += 1
                        stack[stack.count - 1].children.append(folder.id)
                    }
                }
            } else if token.hasPrefix("<a") {
                let rawURL = Self.decodeEntities(ns.substring(with: match.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
                guard rawURL.hasPrefix("http://") || rawURL.hasPrefix("https://") else { continue }
                let rawTitle = Self.decodeEntities(ns.substring(with: match.range(at: 3))).trimmingCharacters(in: .whitespacesAndNewlines)
                let item = Item(url: rawURL, title: rawTitle, home: rawURL)
                items[item.id] = item
                report.tabs += 1
                stack[stack.count - 1].children.append(item.id)
            }
        }
        while stack.count > 1 {
            let finished = stack.removeLast()
            if !finished.children.isEmpty {
                let folder = Item(.folder(.init(children: finished.children, open: false)), name: finished.name)
                items[folder.id] = folder
                report.folders += 1
                stack[stack.count - 1].children.append(folder.id)
            }
        }
        rootItems = stack[0].children
        if report.tabs == 0 { throw Failure(errorDescription: "No bookmarks were found in that HTML file.") }
    }

    /// Parses Safari's exported `History.json` (from `File -> Export Browsing Data to File…`).
    package static func parseHistoryJSON(_ data: Data) throws -> [Visit] {
        let root = try JSON(parsing: data)
        guard let list = root.history.array ?? root.array else {
            throw Failure(errorDescription: "This file does not look like exported Safari history.")
        }
        var byURL: [String: Visit] = [:]
        for entry in list {
            guard let url = entry.url.string, url.hasPrefix("http://") || url.hasPrefix("https://") else { continue }
            let title = entry.title.string ?? ""
            let count = max(1, entry.visit_count.int ?? 1)
            let timestamp: Date
            if let usec = entry.time_usec.double {
                timestamp = Date(timeIntervalSince1970: usec / 1_000_000.0)
            } else if let msec = entry.time_msec.double {
                timestamp = Date(timeIntervalSince1970: msec / 1_000.0)
            } else if let sec = entry.time.double {
                timestamp = Date(timeIntervalSince1970: sec)
            } else {
                timestamp = .now
            }
            if var existing = byURL[url] {
                existing.count = max(existing.count, count)
                if timestamp > existing.last {
                    existing.last = timestamp
                    if !title.isEmpty { existing.title = title }
                } else if existing.title.isEmpty, !title.isEmpty {
                    existing.title = title
                }
                byURL[url] = existing
            } else {
                byURL[url] = Visit(url: url, title: title, count: count, last: timestamp)
            }
        }
        return byURL.values.sorted { $0.last > $1.last }
    }

    private static func decodeEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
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
        let container = Item(.folder(.init(children: top, open: true)), name: folderName)
        state.items[container.id] = container
        state.edit(space: state.current) { $0.pinned.append(container.id) }
        state.repair()
        return freshReport
    }
}
