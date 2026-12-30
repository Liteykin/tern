import Foundation

/// Something that has a place in the sidebar.
package struct Item: Codable, Identifiable, Hashable, Sendable {
    package let id: String
    /// A name chosen by the user. It wins over the page's title.
    package var name: String?
    package var icon: String?
    package var created: Date
    package var active: Date
    package var kind: Kind

    package enum Kind: Hashable, Sendable {
        case tab(Tab)
        case note(Note)
        case folder(Folder)
        case split(Split)
    }

    package struct Tab: Codable, Hashable, Sendable {
        package var url: String
        package var title: String
        /// Where a pinned tab or favourite returns to when it is reset.
        package var home: String?
    }

    /// A page written or drawn in the browser. `title` is its first line. What it holds is kept in the
    /// database, so it is read only when the note is opened.
    package struct Note: Codable, Hashable, Sendable {
        package var title = ""
        /// A drawing board instead of plain writing.
        package var board = false

        package init(title: String = "", board: Bool = false) {
            self.title = title
            self.board = board
        }
        package init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = try c.decode(.title, or: "")
            board = try c.decode(.board, or: false)
        }
    }

    package struct Folder: Codable, Hashable, Sendable {
        package var children: [String] = []
        package var open = false
        /// Set for folders that fill themselves.
        package var feed: Feed?
    }

    package struct Split: Codable, Hashable, Sendable {
        package var children: [String]
        package var weights: [Double]
        package var stacked: Bool
    }

    /// Where a self-filling folder gets its links: `github:<search>` or the address of a news feed.
    package struct Feed: Codable, Hashable, Sendable {
        package var source: String
        /// Links already handed out, so closing one does not bring it back.
        package var seen: [String] = []
    }

    package init(_ kind: Kind, id: String = UUID().uuidString, name: String? = nil, icon: String? = nil, created: Date = .now, active: Date? = nil) {
        self.id = id
        self.name = name
        self.icon = icon
        self.created = created
        self.active = active ?? created
        self.kind = kind
    }

    package init(url: String, title: String = "", home: String? = nil) {
        self.init(.tab(Tab(url: url, title: title, home: home)))
    }
}

// MARK: What it is

extension Item {
    package var tab: Tab? {
        get { if case .tab(let v) = kind { v } else { nil } }
        set { if let newValue { kind = .tab(newValue) } }
    }
    package var note: Note? {
        get { if case .note(let v) = kind { v } else { nil } }
        set { if let newValue { kind = .note(newValue) } }
    }
    package var folder: Folder? {
        get { if case .folder(let v) = kind { v } else { nil } }
        set { if let newValue { kind = .folder(newValue) } }
    }
    package var split: Split? {
        get { if case .split(let v) = kind { v } else { nil } }
        set { if let newValue { kind = .split(newValue) } }
    }

    package var isTab: Bool { tab != nil }
    package var isNote: Bool { note != nil }
    package var isFolder: Bool { folder != nil }
    package var isSplit: Bool { split != nil }
    package var isEasel: Bool { note?.board == true }
    /// True for what fills the page area by itself.
    package var isPage: Bool { isTab || isNote }

    package var url: URL? { tab.flatMap { URL(string: $0.url) } }

    package var children: [String] {
        switch kind {
        case .folder(let f): f.children
        case .split(let s): s.children
        case .tab, .note: []
        }
    }

    package var label: String {
        if let name, !name.isEmpty { return name }
        switch kind {
        case .tab(let t): return !t.title.isEmpty ? t.title : url?.host ?? (t.url.isEmpty ? "New Tab" : t.url)
        case .note(let n): return !n.title.isEmpty ? n.title : n.board ? "New Easel" : "New Note"
        case .folder: return "New Folder"
        case .split: return "Split View"
        }
    }

    /// True when a pinned tab has wandered away from the page it was pinned at.
    package var hasDrifted: Bool { tab.map { $0.home != nil && $0.home != $0.url } ?? false }
}

// MARK: How it is written down

extension Item {
    package init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        created = try c.decode(Date.self, forKey: .created)
        active = try c.decode(.active, or: created)
        kind = try c.decode(Kind.self, forKey: .kind)
    }
}

extension KeyedDecodingContainer {
    /// Older files lack what came later.
    func decode<T: Decodable>(_ key: Key, or fallback: T) throws -> T { try decodeIfPresent(T.self, forKey: key) ?? fallback }
}

/// The kind stands beside its fields: `{"type": "tab", "url": …}`.
extension Item.Kind: Codable {
    private enum Key: CodingKey { case type }
    private enum Name: String, Codable { case tab, note, folder, split }

    package init(from decoder: any Decoder) throws {
        switch try decoder.container(keyedBy: Key.self).decode(Name.self, forKey: .type) {
        case .tab: self = .tab(try .init(from: decoder))
        case .note: self = .note(try .init(from: decoder))
        case .folder: self = .folder(try .init(from: decoder))
        case .split: self = .split(try .init(from: decoder))
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .tab(let v):
            try c.encode(Name.tab, forKey: .type)
            try v.encode(to: encoder)
        case .note(let v):
            try c.encode(Name.note, forKey: .type)
            try v.encode(to: encoder)
        case .folder(let v):
            try c.encode(Name.folder, forKey: .type)
            try v.encode(to: encoder)
        case .split(let v):
            try c.encode(Name.split, forKey: .type)
            try v.encode(to: encoder)
        }
    }
}
