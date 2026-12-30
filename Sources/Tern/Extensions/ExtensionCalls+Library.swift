import Foundation
import TernCore

/// History, bookmarks, closed tabs and groups. Tern keeps pages in the sidebar and not in a bookmarks menu, so to extensions its
/// pinned tabs are the bookmarks and its folders are folders of them, or groups of tabs.
@available(macOS 15.4, *)
extension ExtensionCalls {
    func library(_ name: String, _ args: [JSON]) throws -> JSON {
        let first = args.first ?? .null, history = core.history
        switch name {
        // History
        case "history.search":
            let limit = first.maxResults.int ?? 100, since = Self.date(first.startTime) ?? .now - 86_400, until = Self.date(first.endTime) ?? .distantFuture
            let text = first.text.string ?? ""
            let found = text.isEmpty ? history.find(anyOf: [], since: since, until: until, limit: limit) : history.find(text, limit: 2000)
            return .array(found.filter { $0.last >= since && $0.last < until }.prefix(limit).map(Self.item))
        case "history.getVisits":
            guard let page = history.page(first.url.string ?? "") else { return [] }
            return [
                ["id": .string(page.url), "visitId": "1", "referringVisitId": "0", "transition": "link", "isLocal": true, "visitTime": Self.time(page.last)]
            ]
        case "history.addUrl":
            guard let url = first.url.string, URL(string: url)?.scheme?.hasPrefix("http") == true else { throw Oops("Url is invalid.") }
            history.visit(url, title: first.title.string ?? "")
        case "history.deleteUrl": history.forget(first.url.string ?? "")
        case "history.deleteRange": history.clear(from: Self.date(first.startTime) ?? .distantPast, to: Self.date(first.endTime) ?? .distantFuture)
        case "history.deleteAll": history.clear()
        case "topSites.get": return .array(history.mostVisited(20).map { ["url": .string($0.url), "title": .string($0.title)] })

        // Closed tabs
        case "sessions.getRecentlyClosed":
            let limit = min(first.maxResults.int ?? 25, 25)
            return .array(
                core.state.archive.filter { $0.item.isTab }.prefix(limit).map { old in
                    [
                        "lastModified": .double(old.at.timeIntervalSince1970.rounded()),
                        "tab": [
                            "sessionId": .string(old.id), "url": .string(old.item.tab?.url ?? ""),
                            "title": .string(old.item.label), "index": 0, "windowId": -1, "active": false, "pinned": false, "highlighted": false,
                            "incognito": false,
                        ],
                    ]
                })
        case "sessions.restore": try window().restore(first.string)

        // A reading list is a folder of that name.
        case "readingList.query":
            return .array(
                (readingList.map { core.state.items[$0]?.children ?? [] } ?? []).compactMap { core.state.items[$0] }.map {
                    [
                        "url": .string($0.tab?.url ?? ""), "title": .string($0.label), "hasBeenRead": false, "creationTime": Self.time($0.created),
                        "lastUpdateTime": Self.time($0.active),
                    ]
                })
        case "readingList.addEntry":
            let space = try window().spaceID
            guard let folder = readingList ?? core.change({ $0.newFolder("Reading List", in: space) }) else { return .null }
            try add(url: first.url.string ?? "", title: first.title.string ?? "", to: .folder(folder), at: 0)
        case "readingList.removeEntry":
            guard let id = readingList.flatMap({ core.state.items[$0]?.children.first { core.state.items[$0]?.tab?.url == first.url.string } }) else {
                throw Oops("URL not found in the reading list.")
            }
            core.change { $0.archive(id) }
        case "readingList.updateEntry": break
        default: return try bookmarks(name, args)
        }
        return .null
    }
    private var readingList: String? { core.state.items.values.first { $0.isFolder && $0.name == "Reading List" }?.id }

    static func date(_ v: JSON) -> Date? { v.double.map { Date(timeIntervalSince1970: $0 / 1000) } }
    static func time(_ d: Date) -> JSON { .double((d.timeIntervalSince1970 * 1000).rounded()) }
    static func item(_ v: Visit) -> JSON {
        ["id": .string(v.url), "url": .string(v.url), "title": .string(v.title), "lastVisitTime": time(v.last), "visitCount": .int(v.count), "typedCount": 0]
    }

    // MARK: Bookmarks

    /// Chrome's two folders at the top: here the Space in use when things are added, and everything else.
    private static let bar = "1", other = "2", favourites = "favourites", space = "space-"

    private func bookmarks(_ name: String, _ args: [JSON]) throws -> JSON {
        let first = args.first ?? .null, id = first.string ?? ""
        switch name {
        case "bookmarks.getTree": return [tree("0")]
        case "bookmarks.getSubTree": return [try known(id, deep: true)]
        case "bookmarks.getChildren": return .array(try children(id).map { try known($0, deep: false) })
        case "bookmarks.get": return .array(try (first.array?.compactMap(\.string) ?? [id]).map { try known($0, deep: false) })
        case "bookmarks.getRecent":
            let kept = core.state.items.values.filter { $0.isTab && core.state.isKept($0.id) }.sorted { $0.created > $1.created }
            return .array(kept.prefix(first.int ?? 10).map { node($0.id, deep: false) })
        case "bookmarks.search":
            let words = (first.string ?? first.query.string ?? "").lowercased().split(separator: " "), url = first.url.string, title = first.title.string
            let kept = core.state.items.values.filter { core.state.isKept($0.id) && !$0.isSplit && !$0.isNote }
            return .array(
                kept.filter { i in
                    let text = "\(i.label) \(i.tab?.url ?? "")".lowercased()
                    return words.allSatisfy { text.contains($0) } && (url == nil || Self.address(i) == url) && (title == nil || i.label == title)
                }.sorted { $0.created < $1.created }.map { node($0.id, deep: false) })
        case "bookmarks.create":
            let place = try place(first.parentId.string ?? Self.other), n = first.index.int ?? .max
            if let url = first.url.string { return node(try add(url: url, title: first.title.string ?? "", to: place, at: n), deep: false) }
            guard
                let made = core.change({ state -> String? in
                    guard let new = state.newFolder(first.title.string ?? "", in: state.current), state.move(new, to: place, at: n) else { return nil }
                    return new
                })
            else { throw Oops("Favourites hold no folders.") }
            return node(made, deep: false)
        case "bookmarks.update":
            _ = try known(id, deep: false)
            let change = args.dropFirst().first ?? .null
            core.change {
                if let title = change.title.string { $0.rename(id, to: title) }
                if let url = change.url.string {
                    $0.items[id]?.tab?.url = url
                    $0.items[id]?.tab?.home = url
                }
            }
            return node(id, deep: false)
        case "bookmarks.move":
            _ = try known(id, deep: false)
            let to = args.dropFirst().first ?? .null
            let place = try to.parentId.string.map(place) ?? core.state.place(of: id) ?? .pinned(space: core.state.current)
            guard core.change({ $0.move(id, to: place, at: to.index.int ?? .max) }) else { throw Oops("Can't move bookmark to this folder.") }
            return node(id, deep: false)
        case "bookmarks.remove":
            _ = try known(id, deep: false)
            guard core.state.items[id]?.children.isEmpty != false else { throw Oops("Can't remove non-empty folder (use recursive to force).") }
            // The archive keeps it, so nothing an extension removes is lost.
            core.change { $0.archive(id) }
        case "bookmarks.removeTree":
            _ = try known(id, deep: false)
            core.change { $0.archive(id) }
        default: throw Missing(name)
        }
        return .null
    }

    @discardableResult private func add(url: String, title: String, to place: Place, at n: Int) throws -> String {
        guard URL(string: url)?.scheme != nil else { throw Oops("Invalid URL.") }
        guard
            let id = core.change({ state -> String? in
                guard let new = state.openTab(url, title: title, in: state.current) else { return nil }
                state.move(new, to: place, at: n)
                return new
            })
        else { throw Oops("The bookmark could not be made.") }
        return id
    }
    private func place(_ id: String) throws -> Place {
        switch id {
        case Self.bar: return .pinned(space: core.state.spaces[0].id)
        case Self.other: return .pinned(space: core.state.current)
        case Self.favourites: return .favorites(profile: core.state.spaces[0].profile)
        default:
            if id.hasPrefix(Self.space), core.state.space(String(id.dropFirst(Self.space.count))) != nil {
                return .pinned(space: String(id.dropFirst(Self.space.count)))
            }
            guard core.state.items[id]?.isFolder == true else { throw Oops("Can't find parent bookmark for id.") }
            return .folder(id)
        }
    }
    private func children(_ id: String) throws -> [String] {
        func kept(_ ids: [String]) -> [String] { ids.flatMap { core.state.items[$0].map { $0.isSplit ? $0.children : $0.isNote ? [] : [$0.id] } ?? [] } }
        switch id {
        case "0": return [Self.bar, Self.other]
        case Self.other: return [Self.favourites] + core.state.spaces.dropFirst().map { Self.space + $0.id }
        default: return kept(core.state.list(at: try place(id)) ?? [])
        }
    }
    private func known(_ id: String, deep: Bool) throws -> JSON {
        if core.state.items[id].map({ core.state.isKept($0.id) }) != true, id != "0" { _ = try place(id) }
        return node(id, deep: deep)
    }
    private func tree(_ id: String) -> JSON { node(id, deep: true) }
    private static func address(_ i: Item) -> String? { i.tab.map { $0.home ?? $0.url } }

    private func node(_ id: String, deep: Bool) -> JSON {
        var out: JSON = ["id": .string(id), "syncing": false]
        func parent(_ p: String) { (out.parentId, out.index) = (.string(p), .int((try? children(p))?.firstIndex(of: id) ?? 0)) }
        if let item = core.state.items[id] {
            (out.title, out.dateAdded) = (.string(item.label), Self.time(item.created))
            if let url = Self.address(item) { out.url = .string(url) }
            switch core.state.place(of: id) {
            case .favorites: parent(Self.favourites)
            case .folder(let f): parent(f)
            case .pinned(let s), .today(let s): parent(s == core.state.spaces[0].id ? Self.bar : Self.space + s)
            case nil: break
            }
            if !item.isFolder { return out }
        } else {
            switch id {
            case "0": out.title = ""
            case Self.bar:
                (out.title, out.folderType) = (.string(core.state.spaces[0].title), "bookmarks-bar")
                parent("0")
            case Self.other:
                (out.title, out.folderType) = ("Other Bookmarks", "other")
                parent("0")
            case Self.favourites:
                out.title = "Favourites"
                parent(Self.other)
            default:
                out.title = .string(core.state.space(String(id.dropFirst(Self.space.count)))?.title ?? "")
                parent(Self.other)
            }
        }
        if deep { out.children = .array(((try? children(id)) ?? []).map { node($0, deep: true) }) }
        return out
    }

    // MARK: Groups

    /// Chrome numbers its groups. A folder's number is made from its ID.
    static func number(_ id: String) -> Int { Int(id.utf8.reduce(UInt32(5381)) { $0 &* 33 &+ UInt32($1) } & 0x7FFF_FFFF) }
    private func folder(_ number: JSON) throws -> Item {
        guard let f = core.state.items.values.first(where: { $0.isFolder && Self.number($0.id) == number.int }) else {
            throw Oops("No group with id: \(number.int ?? -1).")
        }
        return f
    }
    func group(_ args: [JSON]) throws -> JSON {
        let tabs = try (args.first?.array ?? []).map { try tab($0).id }, space = try window().spaceID
        let old = try args.count > 1 && args[1].int != nil ? folder(args[1]).id : nil
        guard let into = old ?? core.change({ $0.newFolder("New Folder", in: space) }) else { return .null }
        core.change { state in for id in tabs { state.move(id, to: .folder(into), at: .max) } }
        return .int(Self.number(into))
    }
    func groups(_ name: String, _ args: [JSON]) throws -> JSON {
        func about(_ f: Item) -> JSON {
            [
                "id": .int(Self.number(f.id)), "title": .string(f.label), "collapsed": .bool(f.folder?.open != true), "color": "grey", "windowId": -1,
                "shared": false,
            ]
        }
        let first = args.first ?? .null
        switch name {
        case "tabGroups.query":
            let all = core.state.items.values.filter(\.isFolder).sorted { $0.created < $1.created }
            return .array(
                all.filter { f in
                    (first.title.string == nil || first.title.string == f.label) && (first.collapsed.bool == nil || first.collapsed.bool != f.folder?.open)
                }.map(about))
        case "tabGroups.update":
            let f = try folder(first), change = args.dropFirst().first ?? .null
            core.change {
                if let title = change.title.string { $0.rename(f.id, to: title) }
                if let closed = change.collapsed.bool { $0.items[f.id]?.folder?.open = !closed }
            }
            return about(try folder(first))
        default: return about(try folder(first))
        }
    }
}

@available(macOS 15.4, *)
extension Extensions {
    /// Tells extensions of pinned tabs that came, went or changed.
    func tellBookmarks(from old: Seen, to new: Seen) {
        guard running.contains(where: { a in ["onCreated", "onRemoved", "onChanged"].contains { a.ears.hears("bookmarks." + $0) } }) else { return }
        for id in new.kept.subtracting(old.kept) {
            tell("bookmarks.onCreated", .string(id), ["id": .string(id), "title": .string(new.tabs[id]?.title ?? ""), "url": .string(new.tabs[id]?.url ?? "")])
        }
        for id in old.kept.subtracting(new.kept) { tell("bookmarks.onRemoved", .string(id), ["parentId": "1", "index": 0]) }
        for id in new.kept.intersection(old.kept) where (old.tabs[id]?.home, old.tabs[id]?.title) != (new.tabs[id]?.home, new.tabs[id]?.title) {
            tell("bookmarks.onChanged", .string(id), ["title": .string(new.tabs[id]?.title ?? ""), "url": .string(new.tabs[id]?.home ?? "")])
        }
    }
}
