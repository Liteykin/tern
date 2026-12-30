import Foundation

/// Everything the sidebar shows, and the archive. A plain value: a change makes a new one, and what did not change is shared between the two.
package struct BrowserState: Codable, Equatable, Sendable {
    package private(set) var version = 1
    package var spaces: [Space]
    /// The Space on screen.
    package var current: String
    /// Favourites belong to a profile, not to a Space.
    package var favorites: [String: [String]] = [:]
    package var items: [String: Item] = [:]
    package var archive: [Archived] = []
    package var settings = BrowserSettings()
    package var styles: [SiteStyle] = []
    package var rules: [LinkRule] = []
    package var importedFromArc = false

    package init() {
        let home = Space(title: "Home", icon: "house")
        spaces = [home]
        current = home.id
    }

    private enum CodingKeys: String, CodingKey {
        case version, spaces, current, favorites, items, archive, settings, styles, rules
        case importedFromArc = "imported_from_arc"
    }

    package init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        spaces = try c.decode([Space].self, forKey: .spaces)
        current = try c.decode(String.self, forKey: .current)
        favorites = try c.decode(.favorites, or: [:])
        items = try c.decode([String: Item].self, forKey: .items)
        archive = try c.decode(.archive, or: [])
        settings = try c.decode(.settings, or: .init())
        styles = try c.decode(.styles, or: [])
        rules = try c.decode(.rules, or: [])
        importedFromArc = try c.decode(.importedFromArc, or: false)
        repair()
    }
}

// MARK: Finding things

extension BrowserState {
    package func space(_ id: String) -> Space? { spaces.first { $0.id == id } }

    /// The split that holds a tab, if any.
    package func split(holding id: String) -> Item? { items.values.first { $0.split?.children.contains(id) == true } }

    /// The list that holds an item, or the split it is part of.
    package func place(of id: String) -> Place? {
        if let profile = favorites.first(where: { $0.value.contains(id) })?.key { return .favorites(profile: profile) }
        for s in spaces {
            if s.pinned.contains(id) { return .pinned(space: s.id) }
            if s.today.contains(id) { return .today(space: s.id) }
        }
        guard let holder = items.values.first(where: { $0.children.contains(id) }) else { return nil }
        return holder.isSplit ? place(of: holder.id) : .folder(holder.id)
    }

    /// The Space an item belongs to. Favourites have none.
    package func home(of id: String) -> String? {
        switch place(of: id) {
        case .pinned(let space), .today(let space): space
        case .folder(let folder): home(of: folder)
        case .favorites, nil: nil
        }
    }

    /// Every tab from top to bottom, the ones in folders and splits included. Notes are not pages of the web.
    package var pagesInOrder: [String] {
        func flat(_ ids: [String]) -> [String] {
            ids.flatMap { id -> [String] in
                guard let item = items[id] else { return [] }
                return item.isTab ? [id] : flat(item.children)
            }
        }
        return favorites.sorted { $0.key < $1.key }.flatMap { flat($0.value) } + spaces.flatMap { flat($0.pinned) + flat($0.today) }
    }

    /// The Space to show an item in. A favourite is in every Space with its profile, so it is the first of those.
    package func space(showing id: String) -> Space? {
        if case .favorites(let profile) = place(of: id) { return spaces.first { $0.profile == profile } }
        return home(of: id).flatMap { space($0) }
    }

    /// True for anything that survives closing: pinned items, favourites and folder contents.
    package func isKept(_ id: String) -> Bool {
        switch place(of: id) {
        case .today, nil: false
        case .favorites, .pinned, .folder: true
        }
    }

    package func list(at place: Place) -> [String]? {
        switch place {
        case .favorites(let profile): favorites[profile] ?? []
        case .pinned(let id): space(id)?.pinned
        case .today(let id): space(id)?.today
        case .folder(let id): items[id]?.folder?.children
        }
    }

    /// The Space that should receive a link, if a rule matches. The first match wins.
    package func route(_ url: String) -> String? {
        rules.lazy.map { ($0.text.trimmingCharacters(in: .whitespaces), $0.space) }
            .first { text, _ in !text.isEmpty && url.range(of: text, options: .caseInsensitive) != nil }
            .flatMap { space($0.1)?.id }
    }

    private func isInside(_ id: String, _ folder: String) -> Bool {
        id == folder || items[folder]?.children.contains { isInside(id, $0) } == true
    }
}

// MARK: Changing lists

extension BrowserState {
    package mutating func edit(space id: String, _ change: (inout Space) -> Void) {
        if let n = spaces.firstIndex(where: { $0.id == id }) { change(&spaces[n]) }
    }

    private mutating func edit(listAt place: Place, _ change: (inout [String]) -> Void) {
        switch place {
        case .favorites(let profile): change(&favorites[profile, default: []])
        case .pinned(let id): edit(space: id) { change(&$0.pinned) }
        case .today(let id): edit(space: id) { change(&$0.today) }
        case .folder(let id): if items[id]?.folder != nil { change(&items[id]!.folder!.children) }
        }
    }

    /// Puts something else, or nothing, where an item stands in a list.
    private mutating func replace(_ id: String, with new: [String]) {
        guard let place = place(of: id) else { return }
        edit(listAt: place) { list in
            if let n = list.firstIndex(of: id) { list.replaceSubrange(n...n, with: new) }
        }
    }

    /// Takes an item out of whatever holds it.
    private mutating func detach(_ id: String) {
        if let split = split(holding: id) { take(id, outOf: split.id) } else { replace(id, with: []) }
    }

    private mutating func take(_ pane: String, outOf split: String) {
        guard var s = items[split]?.split, let n = s.children.firstIndex(of: pane) else { return }
        s.children.remove(at: n)
        if s.weights.indices.contains(n) { s.weights.remove(at: n) }
        s.weights = s.weights.shared(by: s.children.count)
        if s.children.count > 1 {
            items[split]?.split = s
            return
        }
        // With one pane left it turns back into a plain tab.
        replace(split, with: s.children)
        for n in spaces.indices where spaces[n].selected == split { spaces[n].selected = s.children.first }
        items[split] = nil
    }

    /// Moves an item. `index` counts positions in the list as it is shown now.
    @discardableResult package mutating func move(_ id: String, to place: Place, at index: Int) -> Bool {
        guard let item = items[id], let list = list(at: place) else { return false }
        switch place {
        case .favorites where !item.isTab, .today where item.isFolder: return false
        case .folder(let folder) where isInside(folder, id): return false
        default: break
        }
        let passed = list.prefix(max(0, index)).contains(id)
        detach(id)
        edit(listAt: place) { $0.insert(id, at: min(max(0, index - (passed ? 1 : 0)), $0.count)) }
        // Whatever is kept remembers the page it was kept at.
        let isKept = isKept(id)
        if let tab = item.tab { items[id]?.tab?.home = isKept ? tab.home ?? tab.url : nil }
        return true
    }

    package mutating func togglePin(_ id: String) {
        let id = split(holding: id)?.id ?? id, space = home(of: id) ?? current
        if isKept(id) { move(id, to: .today(space: space), at: 0) } else { move(id, to: .pinned(space: space), at: .max) }
    }

    /// Fixes anything a hand edit or an old file could have left inconsistent.
    package mutating func repair() {
        if spaces.isEmpty { spaces = BrowserState().spaces }
        if space(current) == nil { current = spaces[0].id }
        let known = items
        var seen: Set<String> = []
        func isNew(_ id: String) -> Bool { known[id] != nil && seen.insert(id).inserted }
        favorites = favorites.mapValues { $0.filter(isNew) }
        for n in spaces.indices {
            spaces[n].pinned = spaces[n].pinned.filter(isNew)
            spaces[n].today = spaces[n].today.filter(isNew)
        }
        let holders = known.values.filter { !$0.children.isEmpty }
        for holder in holders where holder.isFolder { items[holder.id]?.folder?.children = holder.children.filter(isNew) }
        for holder in holders {
            guard var s = holder.split else { continue }
            s.children = s.children.filter(isNew)
            s.weights = s.weights.shared(by: s.children.count)
            items[holder.id]?.split = s
        }
        items = items.filter { seen.contains($0.key) }
        for n in spaces.indices where spaces[n].selected.map({ items[$0] == nil }) == true { spaces[n].selected = nil }
    }
}

// MARK: Tabs, notes and folders

extension BrowserState {
    private mutating func add(_ item: Item, to place: Place, at index: Int = 0) -> String? {
        guard list(at: place) != nil else { return nil }
        items[item.id] = item
        edit(listAt: place) { $0.insert(item.id, at: min(index, $0.count)) }
        return item.id
    }

    @discardableResult package mutating func openTab(_ url: String, title: String = "", in space: String, select: Bool = false) -> String? {
        guard let id = add(Item(url: url, title: title), to: .today(space: space)) else { return nil }
        if select { self.select(id, in: space) }
        return id
    }

    package mutating func newNote(board: Bool = false, in space: String) -> String? {
        add(Item(.note(.init(board: board))), to: .today(space: space))
    }

    /// Without a parent the folder is pinned in the Space.
    package mutating func newFolder(_ name: String, in space: String, inside parent: String? = nil, feed source: String? = nil) -> String? {
        add(
            Item(.folder(.init(open: true, feed: source.map { .init(source: $0) })), name: name), to: parent.map(Place.folder) ?? .pinned(space: space),
            at: .max)
    }

    package mutating func rename(_ id: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        items[id]?.name = name.isEmpty ? nil : name
    }

    /// Shows an item. Showing a pane shows the split that holds it.
    package mutating func select(_ id: String, in space: String) {
        let shown = split(holding: id)?.id ?? id
        guard items[shown] != nil else { return }
        for i in [id, shown] { items[i]?.active = .now }
        guard self.space(space) != nil else { return }
        edit(space: space) { $0.selected = shown }
        current = space
    }

    private mutating func deselect(_ id: String) {
        for n in spaces.indices where spaces[n].selected == id {
            spaces[n].selected = spaces[n].today.filter { $0 != id }.compactMap { items[$0] }.max { $0.active < $1.active }?.id
        }
    }

    /// Closes a tab the way the shortcut does: a kept tab is put away and stays in the sidebar, anything else goes to the archive.
    package mutating func close(_ id: String) {
        if isKept(id) { deselect(id) } else { archive(id) }
    }

    /// Brings a self-filling folder in line with its source. New links go on top, links the source dropped leave
    /// unless they are on screen, and links the user closed stay closed. False means that nothing changed.
    @discardableResult package mutating func fill(_ id: String, with links: [Link]) -> Bool {
        guard let folder = items[id]?.folder, let feed = folder.feed else { return false }
        let listed = Set(links.map(\.url)), seen = Set(feed.seen), shown = Set(spaces.compactMap(\.selected))
        let gone = folder.children.filter { child in
            guard let tab = items[child]?.tab, !shown.contains(child) else { return false }
            let from = tab.home ?? tab.url
            return seen.contains(from) && !listed.contains(from)
        }
        for id in gone { discard(id) }
        let fresh = links.filter { !seen.contains($0.url) }.map { Item(url: $0.url, title: $0.title, home: $0.url) }
        for item in fresh { items[item.id] = item }
        items[id]?.folder?.children.insert(contentsOf: fresh.map(\.id), at: 0)
        items[id]?.folder?.feed?.seen = links.map(\.url)
        return !fresh.isEmpty || !gone.isEmpty
    }
}

// MARK: The archive

extension BrowserState {
    private static let longestArchive = 2000

    package mutating func archive(_ id: String, auto: Bool = false) {
        guard items[id] != nil else { return }
        let space = home(of: id) ?? current
        guard let taken = remove(id) else { return }
        archive.insert(Archived(item: taken.item, inner: taken.inner, space: space, at: .now, auto: auto), at: 0)
        archive.removeLast(max(0, archive.count - Self.longestArchive))
    }

    /// Removes something without a trace, such as a tab that never showed a page.
    package mutating func discard(_ id: String) { _ = remove(id) }

    private mutating func remove(_ id: String) -> (item: Item, inner: [Item])? {
        guard let item = items[id] else { return nil }
        deselect(id)
        detach(id)
        items[id] = nil
        // What was inside goes along, however deep.
        let inner = item.children.compactMap { remove(child: $0) }.flatMap(\.self)
        return (item, inner)
    }

    private mutating func remove(child id: String) -> [Item]? {
        guard let item = items.removeValue(forKey: id) else { return nil }
        deselect(id)
        return item.children.compactMap { remove(child: $0) }.flatMap(\.self) + [item]
    }

    /// Archives a page that never was a tab, such as one from a Little Tern.
    package mutating func putAway(_ url: String, title: String, in space: String, auto: Bool) {
        archive.insert(Archived(item: Item(url: url, title: title), space: self.space(space)?.id ?? current, at: .now, auto: auto), at: 0)
        archive.removeLast(max(0, archive.count - Self.longestArchive))
    }

    /// Brings back one archived entry, or without an id the last one closed by hand.
    package mutating func restore(_ id: String? = nil) -> String? {
        guard let n = archive.firstIndex(where: { id == nil ? !$0.auto : $0.id == id }) else { return nil }
        let entry = archive.remove(at: n), space = self.space(entry.space)?.id ?? current
        for item in entry.inner { items[item.id] = item }
        if entry.item.isFolder { return add(entry.item, to: .pinned(space: space), at: .max) }
        guard let id = add(entry.item, to: .today(space: space)) else { return nil }
        select(id, in: space)
        return id
    }

    /// Archives every unpinned tab in a Space.
    package mutating func clearToday(in space: String) { for id in self.space(space)?.today ?? [] { archive(id) } }

    /// Archives unpinned tabs that have not been looked at for a while. The one selected in each Space is always left alone.
    package mutating func sweep(at now: Date = .now) {
        guard settings.archiveAfterHours > 0 else { return }
        let oldest = now - settings.archiveAfterHours * 3600
        for space in spaces {
            for id in space.today where id != space.selected {
                guard let item = items[id], ([item] + item.children.compactMap { items[$0] }).allSatisfy({ $0.active < oldest }) else { continue }
                archive(id, auto: true)
            }
        }
    }
}

// MARK: Splits

extension BrowserState {
    package static let mostPanes = 4

    /// Puts `other` beside `id`, making a split if there is not one already.
    package mutating func split(_ id: String, with other: String, stacked: Bool = false) -> String? {
        guard id != other, items[other]?.isPage == true, let item = items[id], !item.isFolder else { return nil }
        if let holder = item.isSplit ? item : split(holding: id) {
            guard holder.children.count < Self.mostPanes, !holder.children.contains(other) else { return nil }
            detach(other)
            var s = items[holder.id]!.split!
            s.children.insert(other, at: s.children.firstIndex(of: id).map { $0 + 1 } ?? s.children.count)
            s.weights = [Double](repeating: 1, count: s.children.count).shared(by: s.children.count)
            items[holder.id]?.split = s
            return holder.id
        }
        // Favourites are single tabs, so a split made from one starts in the Space.
        if case .favorites = place(of: id) { return nil }
        detach(other)
        let split = Item(.split(.init(children: [id, other], weights: [0.5, 0.5], stacked: stacked)))
        replace(id, with: [split.id])
        for n in spaces.indices where spaces[n].selected == id { spaces[n].selected = split.id }
        items[split.id] = split
        return split.id
    }

    /// Takes a pane out of its split and leaves it as its own tab.
    package mutating func unsplit(_ id: String) {
        guard let split = split(holding: id) else { return }
        let space = home(of: split.id) ?? current
        take(id, outOf: split.id)
        edit(space: space) { $0.today.insert(id, at: 0) }
    }

    package mutating func resize(_ split: String, to weights: [Double]) {
        guard weights.count == items[split]?.split?.children.count, weights.allSatisfy({ $0 > 0 }) else { return }
        items[split]?.split?.weights = weights.shared(by: weights.count)
    }
}

extension [Double] {
    /// The same proportions with a sum of 1, or equal parts where they make no sense.
    fileprivate func shared(by count: Int) -> [Double] {
        let sum = reduce(0, +)
        return self.count == count && sum > 0 ? map { $0 / sum } : .init(repeating: 1 / Double(Swift.max(count, 1)), count: count)
    }
}

// MARK: Spaces and styles

extension BrowserState {
    /// Adds a Space and shows it.
    @discardableResult package mutating func add(_ space: Space) -> String {
        spaces.append(space)
        current = space.id
        return space.id
    }

    /// Deletes a Space and archives what was in it. The last Space cannot go.
    package mutating func removeSpace(_ id: String) {
        guard spaces.count > 1, let n = spaces.firstIndex(where: { $0.id == id }) else { return }
        for item in spaces[n].pinned + spaces[n].today { archive(item) }
        spaces.remove(at: n)
        if current == id { current = spaces[min(n, spaces.count - 1)].id }
    }

    /// Stores a site's style. Empty CSS removes it.
    package mutating func set(_ style: SiteStyle) {
        styles.removeAll { $0.host == style.host }
        if !style.css.allSatisfy(\.isWhitespace) { styles.append(style) }
    }
}
