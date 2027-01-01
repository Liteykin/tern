import AppKit
import Observation
import TernCore

/// The browser's state, as its windows see it. Every change goes through `change`, which also has it saved.
@Observable final class Core {
    static let shared = Core(folder: folder)

    /// The tab whose page is opening another one at this moment. Extensions ask where tabs come from.
    @ObservationIgnored var opener: String?

    private(set) var state: BrowserState {
        didSet {
            for window in windows.allObjects { window.follow(state) }
            if #available(macOS 15.4, *), !isPrivate { Extensions.shared.follow(state) }
            // Tabs can also go without anyone closing them, when they are archived after a while.
            if pool.live.keys.contains(where: { state.items[$0] == nil }) { DispatchQueue.main.async { self.pool.trim() } }
        }
    }
    let history: History
    private let store: Store?
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// Windows showing this core. They keep up with it in the same step, not a moment later as views do.
    @ObservationIgnored let windows = NSHashTable<WindowModel>.weakObjects()
    @ObservationIgnored private(set) lazy var pool = TabPool(core: self)

    /// Without a folder this is a private one, of which nothing is ever written down.
    init(folder: URL? = nil) {
        do {
            store = try folder.map(Store.init)
            history = try History(folder: folder)
        } catch { Self.giveUp(folder, error) }
        state = store?.load() ?? BrowserState()
        history.sweepNotes(in: state)
    }

    var isPrivate: Bool { store == nil }
    /// A page that is open somewhere, in the sidebar or in a Little Tern.
    func page(_ id: String) -> WebTab? { pool.existing(id) ?? LittleTern.holding(id, in: self)?.tab }
}

// MARK: Changing and saving

extension Core {
    /// Views are told once, when all of the edit is done, and not at all if it came to nothing.
    @discardableResult func change<Result>(_ edit: (inout BrowserState) -> Result) -> Result {
        let previous = state
        var next = state
        let result = edit(&next)
        if next != previous {
            state = next
            saveSoon()
            if self === Core.shared, !isPrivate { ICloudSync.shared.noteLocalStateChange(from: previous, to: next) }
        }
        return result
    }

    /// Changes tend to come in bursts, which are written down together.
    private func saveSoon() {
        guard let store, saving == nil else { return }
        saving = Task {
            guard (try? await Task.sleep(for: .milliseconds(700))) != nil else { return }
            saving = nil
            store.saveSoon(state) { NSLog("Tern could not save its tabs: \($0)") }
            if self === Core.shared, !Core.isTrial { Apple.shared.index(state, on: state.settings.spotlight) }
        }
    }

    /// Saves at once and tidies up.
    func quit() {
        saving?.cancel()
        do { try store?.save(state) } catch { NSLog("Tern could not save its tabs: \(error)") }
        history.tidy()
    }

    func save(_ settings: BrowserSettings) {
        change { $0.settings = settings }
        if !isPrivate { AppDelegate.shared.applySettings() }
    }

    func save(_ style: SiteStyle) {
        change { $0.set(style) }
        for tab in pool.live.values { Engine.applyStyles(to: tab.web, state.styles) }
    }

    /// Keeps what is written or drawn in a note. Its first line becomes the title.
    func setNote(_ id: String, _ body: String, title: String) {
        guard state.items[id]?.isNote == true else { return }
        history.setNote(id, body)
        change { $0.items[id]?.note?.title = String(title.prefix(120)) }
        if self === Core.shared, !isPrivate { ICloudSync.shared.scheduleHistorySync() }
    }
}

// MARK: Searching

extension Core {
    /// What to offer for some words, and the site that Tab would search with them.
    func suggest(_ words: String, on site: SearchSite? = nil) -> Suggestions {
        if let site { Suggestions(for: words, on: site, in: state, history) } else { Suggestions(for: words, in: state, history) }
    }
    func resolve(_ typed: String) -> URL? { URL(string: state.address(for: typed)) }
    /// The search page for some words, even when they look like an address.
    func search(_ words: String, on site: SearchSite? = nil) -> URL? { URL(string: (site ?? .main(state.settings)).search(words)) }
}

// MARK: Bringing things over

extension Core {
    static let arcFile = URL.applicationSupportDirectory.appending(path: "Arc/StorableSidebar.json")
    static var hasArcData: Bool { FileManager.default.isReadableFile(atPath: arcFile.path) }
    static let safariBookmarksFile = URL.libraryDirectory.appending(path: "Safari/Bookmarks.plist")
    static var hasSafariBookmarks: Bool { FileManager.default.isReadableFile(atPath: safariBookmarksFile.path) }

    func importArc() throws -> ArcImport.Report {
        let arc = try ArcImport(Data(contentsOf: Self.arcFile))
        return change { arc.merge(into: &$0) }
    }

    func importSafariBookmarks() throws -> SafariImport.Report {
        let safari = try SafariImport(Data(contentsOf: Self.safariBookmarksFile))
        return change { safari.merge(into: &$0) }
    }

    /// Browsers on this Mac whose history can be brought over, with the files that hold it.
    static var otherHistories: [(name: String, files: [URL])] {
        var found: [(name: String, files: [URL])] = []
        let safari = URL.libraryDirectory.appending(path: "Safari/History.db")
        if FileManager.default.isReadableFile(atPath: safari.path) { found.append(("Safari", [safari])) }
        found +=
            [("Arc", "Arc/User Data"), ("Chrome", "Google/Chrome"), ("Brave", "BraveSoftware/Brave-Browser"), ("Edge", "Microsoft Edge")].compactMap {
                name, path in
                let profiles =
                    (try? FileManager.default.contentsOfDirectory(at: .applicationSupportDirectory.appending(path: path), includingPropertiesForKeys: nil))
                    ?? []
                let files = profiles.map { $0.appending(path: "History") }.filter { FileManager.default.isReadableFile(atPath: $0.path) }
                return files.isEmpty ? nil : (name, files)
            }
        return found
    }

    func importHistory(_ files: [URL]) -> Int {
        let count = files.reduce(0) { sum, file in
            sum + (file.pathExtension == "db" ? history.addFromSafari(file: file) : history.add(from: file))
        }
        if count > 0, self === Core.shared, !isPrivate { ICloudSync.shared.scheduleHistorySync() }
        return count
    }
}
