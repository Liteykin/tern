import AppIntents
import CoreSpotlight
import TernCore

/// A Space, for Siri, Shortcuts, Spotlight and Focus.
struct SpaceEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Space"
    static let defaultQuery = SpaceQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { .init(title: "\(name)") }
}

struct SpaceQuery: EnumerableEntityQuery, EntityStringQuery {
    @MainActor func allEntities() async throws -> [SpaceEntity] { Core.shared.state.spaces.map { SpaceEntity(id: $0.id, name: $0.title) } }
    @MainActor func entities(for ids: [String]) async throws -> [SpaceEntity] { try await allEntities().filter { ids.contains($0.id) } }
    @MainActor func entities(matching text: String) async throws -> [SpaceEntity] {
        try await allEntities().filter { $0.name.localizedCaseInsensitiveContains(text) }
    }
}

/// A page: one that is open, or one from the history. Private windows are never part of this.
struct PageEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Page"
    static let defaultQuery = PageQuery()
    /// The tab, or the address of a page that is not open.
    let id: String
    @Property(title: "Title") var title: String
    @Property(title: "Address") var url: URL?
    var displayRepresentation: DisplayRepresentation { .init(title: "\(title)", subtitle: "\(url?.host ?? "")") }

    init(id: String, title: String, url: URL?) {
        self.id = id
        self.title = title
        self.url = url
    }
    init(_ i: Item) { self.init(id: i.id, title: i.label, url: i.url) }
    init(_ v: Visit) { self.init(id: v.url, title: v.title.isEmpty ? v.url : v.title, url: URL(string: v.url)) }
}

struct PageQuery: EntityStringQuery {
    @MainActor func entities(for ids: [String]) async throws -> [PageEntity] {
        let items = Core.shared.state.items
        return ids.compactMap { id in
            items[id].map(PageEntity.init) ?? URL(string: id).flatMap { $0.scheme == nil ? nil : PageEntity(id: id, title: $0.host ?? id, url: $0) }
        }
    }
    @MainActor func suggestedEntities() async throws -> [PageEntity] {
        Core.shared.state.items.values.filter { $0.isTab && !$0.isNote }.prefix(40).map(PageEntity.init)
    }
    @MainActor func entities(matching text: String) async throws -> [PageEntity] {
        let open = Core.shared.state.items.values.filter { $0.isTab && ($0.label + ($0.tab?.url ?? "")).localizedCaseInsensitiveContains(text) }
        return await open.prefix(10).map(PageEntity.init) + Core.shared.recall(text).map(PageEntity.init)
    }
}

/// Lets Siri know what "this page" is while Tern is in front, on macOS 15.2 and later.
extension NSUserActivity {
    func stands(for tab: WebTab) {
        if #available(macOS 15.2, *) { appEntityIdentifier = EntityIdentifier(for: PageEntity.self, identifier: tab.id) }
    }
}
