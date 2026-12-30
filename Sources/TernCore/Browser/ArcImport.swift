import Foundation

/// Reads the sidebar file Arc leaves on disk. Nothing is written to Arc's folder.
package struct ArcImport {
    package struct Report: Equatable, Sendable {
        package var spaces = 0, tabs = 0, folders = 0, skipped = 0
    }
    package struct Failure: LocalizedError {
        package let errorDescription: String?
    }

    private var spaces: [Space] = []
    private var favorites: [(profile: String, ids: [String])] = []
    private var items: [String: Item] = [:]
    private var report = Report()
    /// Arc's own items, by id. Each is taken once.
    private var source: [String: JSON] = [:]

    package init(_ data: Data) throws {
        let file = try JSON(parsing: data)
        guard let containers = file.sidebar.containers.array else { throw Failure(errorDescription: "no sidebar in this file") }
        for container in containers {
            guard let list = container.items.array else { continue }
            source = Dictionary(list.compactMap { item in item.id.string.map { ($0, item) } }) { $1 }
            for (profile, id) in Self.pairs(container.topAppsContainerIDs) { favorites.append((Self.name(ofProfile: profile), children(of: id))) }
            for space in container.spaces.array ?? [] where space.object != nil { read(space) }
        }
        report.spaces = spaces.count
        if spaces.isEmpty { throw Failure(errorDescription: "no Spaces in this file") }
    }

    /// Arc writes maps as lists in which keys and values take turns.
    private static func pairs(_ list: JSON) -> [(JSON, JSON)] {
        let all = list.array ?? []
        return stride(from: 0, to: all.count - 1, by: 2).map { (all[$0], all[$0 + 1]) }
    }
    private static func name(ofProfile profile: JSON) -> String { profile.custom._0.directoryBasename.string ?? "default" }
    /// Arc counts seconds from 1 January 2001, as Apple's frameworks do.
    private static func date(_ value: JSON) -> Date? { value.double.map(Date.init(timeIntervalSinceReferenceDate:)) }

    private mutating func read(_ space: JSON) {
        let icon = space.customInfo.iconType, lists = Self.pairs(space.containerIDs)
        func list(_ name: JSON) -> JSON { lists.last { $0.0 == name }?.1 ?? .null }
        spaces.append(
            Space(
                id: space.id.string ?? UUID().uuidString, title: space.title.string ?? "Space \(spaces.count + 1)",
                icon: icon.emoji_v2.string ?? icon.icon.string ?? "circle",
                tint: spaces.count, profile: Self.name(ofProfile: space.profile), pinned: children(of: list("pinned")), today: children(of: list("unpinned"))))
    }

    private mutating func children(of id: JSON) -> [String] {
        let all = id.string.flatMap { source[$0] }?.childrenIds.array ?? []
        return all.compactMap(\.string).compactMap { convert($0) }
    }

    private mutating func convert(_ id: String) -> String? {
        guard let v = source.removeValue(forKey: id) else { return nil }
        // Its own children are looked up by this id too.
        let inside = v.childrenIds.array?.compactMap(\.string) ?? []
        let created = Self.date(v.createdAt) ?? .now, data: JSON = v.data
        var item = Item(.folder(.init()), id: id, name: v.title.string.flatMap { $0.isEmpty ? nil : $0 }, created: created)
        if let url = data.tab.savedURL.string {
            item.kind = .tab(.init(url: url, title: data.tab.savedTitle.string ?? "", home: url))
            item.icon = data.tab.customInfo.iconType.emoji_v2.string
            item.active = Self.date(data.tab.timeLastActiveAt) ?? created
            report.tabs += 1
        } else if data.list.object != nil {
            item.icon = data.list.customInfo.iconType.emoji_v2.string
            report.folders += 1
            item.folder?.children = inside.compactMap { convert($0) }
        } else if data.splitView.object != nil {
            let panes = inside.compactMap { convert($0) }
            guard panes.count > 1 else { return panes.first }
            item.kind = .split(
                .init(
                    children: panes, weights: .init(repeating: 1 / Double(panes.count), count: panes.count),
                    stacked: data.splitView.layoutOrientation == "vertical"))
        } else {
            // Notes, easels and similar items have no web address to open.
            report.skipped += 1
            return nil
        }
        items[id] = item
        return id
    }

    /// Adds the imported Spaces to the browser's own. Doing it twice adds nothing new.
    package func merge(into state: inout BrowserState) -> Report {
        let fresh = spaces.filter { state.space($0.id) == nil }
        guard let first = fresh.first else { return Report() }
        if state.items.isEmpty, state.spaces.count == 1 { state.spaces = [] }
        state.items.merge(items) { old, _ in old }
        for (profile, ids) in favorites {
            let have = state.favorites[profile, default: []]
            state.favorites[profile] = have + ids.filter { !have.contains($0) }
        }
        state.current = first.id
        state.spaces += fresh
        // Unpinned tabs have no home page, and start a new idle period now.
        for id in state.spaces.flatMap(\.today) {
            state.items[id]?.active = .now
            state.items[id]?.tab?.home = nil
        }
        state.importedFromArc = true
        state.repair()
        var report = report
        report.spaces = fresh.count
        return report
    }
}
