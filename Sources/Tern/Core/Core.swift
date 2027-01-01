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
    /// Another browser installed on this Mac whose bookmarks, history, or passwords can be brought into Tern.
    struct BrowserSource: Identifiable, Hashable {
        let id: String
        let name: String
        let symbol: String
        let hasArcSidebar: Bool
        let bookmarkFiles: [URL]
        let historyFiles: [URL]
        let loginDataFiles: [URL]
        let keychainService: String?
        let keychainAccount: String?
        let needsFullDiskAccess: Bool

        var hasBookmarks: Bool { hasArcSidebar || !bookmarkFiles.isEmpty }
        var hasHistory: Bool { !historyFiles.isEmpty }
        var hasDirectPasswords: Bool { !loginDataFiles.isEmpty && keychainService != nil }
        var isSafari: Bool { id == "safari" }
    }

    struct ArchiveImportReport: Equatable {
        var tabs = 0
        var folders = 0
        var history = 0
        var passwords = 0
    }

    static let arcFile = URL.applicationSupportDirectory.appending(path: "Arc/StorableSidebar.json")
    static var hasArcData: Bool { FileManager.default.isReadableFile(atPath: arcFile.path) }
    static let safariBookmarksFile = URL.libraryDirectory.appending(path: "Safari/Bookmarks.plist")
    static var hasSafariBookmarks: Bool { FileManager.default.isReadableFile(atPath: safariBookmarksFile.path) }
    static let safariHistoryFile = URL.libraryDirectory.appending(path: "Safari/History.db")
    static var hasSafariHistory: Bool { FileManager.default.isReadableFile(atPath: safariHistoryFile.path) }

    /// Discovers Chrome, Safari, Arc, Brave, and Edge installations on this Mac.
    static var browserSources: [BrowserSource] {
        let fm = FileManager.default
        var sources: [BrowserSource] = []

        // Chrome and Chromium-based browsers
        let chromiums: [(id: String, name: String, path: String, service: String, account: String)] = [
            ("chrome", "Chrome", "Google/Chrome", "Chrome Safe Storage", "Chrome"),
            ("arc", "Arc", "Arc/User Data", "Arc Safe Storage", "Arc"),
            ("brave", "Brave", "BraveSoftware/Brave-Browser", "Brave Safe Storage", "Brave"),
            ("edge", "Edge", "Microsoft Edge", "Microsoft Edge Safe Storage", "Microsoft Edge"),
        ]
        for browser in chromiums {
            let root = URL.applicationSupportDirectory.appending(path: browser.path)
            let profiles =
                (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]))?.filter {
                    (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                } ?? []
            let bookmarks = profiles.map { $0.appending(path: "Bookmarks") }.filter { fm.isReadableFile(atPath: $0.path) }
            let histories = profiles.map { $0.appending(path: "History") }.filter { fm.isReadableFile(atPath: $0.path) }
            let logins = profiles.map { $0.appending(path: "Login Data") }.filter { fm.isReadableFile(atPath: $0.path) }
            let arcSidebar = browser.id == "arc" && hasArcData
            if arcSidebar || !bookmarks.isEmpty || !histories.isEmpty || !logins.isEmpty {
                sources.append(
                    BrowserSource(
                        id: browser.id,
                        name: browser.name,
                        symbol: browser.id == "arc" ? "sparkles" : "globe",
                        hasArcSidebar: arcSidebar,
                        bookmarkFiles: bookmarks,
                        historyFiles: histories,
                        loginDataFiles: logins,
                        keychainService: browser.service,
                        keychainAccount: browser.account,
                        needsFullDiskAccess: false))
            }
        }

        // Safari (always offered on macOS; shows Full Disk Access / Safari export guidance if direct files are TCC-protected)
        let safariDir = URL.libraryDirectory.appending(path: "Safari")
        let safariBookmarks = hasSafariBookmarks ? [safariBookmarksFile] : []
        let safariHistory = hasSafariHistory ? [safariHistoryFile] : []
        let needsFDA = safariBookmarks.isEmpty && safariHistory.isEmpty && fm.fileExists(atPath: safariDir.path)
        sources.append(
            BrowserSource(
                id: "safari",
                name: "Safari",
                symbol: "safari",
                hasArcSidebar: false,
                bookmarkFiles: safariBookmarks,
                historyFiles: safariHistory,
                loginDataFiles: [],
                keychainService: nil,
                keychainAccount: nil,
                needsFullDiskAccess: needsFDA))

        return sources
    }

    static func browserSource(id: String) -> BrowserSource? { browserSources.first { $0.id == id } }

    func importArc() throws -> ArcImport.Report {
        let arc = try ArcImport(Data(contentsOf: Self.arcFile))
        return change { arc.merge(into: &$0) }
    }

    func importSafariBookmarks() throws -> SafariImport.Report {
        let safari = try SafariImport(Data(contentsOf: Self.safariBookmarksFile))
        return change { safari.merge(into: &$0) }
    }

    func importChromeBookmarks(from files: [URL], folderName: String = "Chrome") throws -> ChromeImport.Report {
        var total = ChromeImport.Report()
        var lastError: (any Error)?
        for file in files {
            do {
                let parsed = try ChromeImport(Data(contentsOf: file), folderName: folderName)
                let merged = change { parsed.merge(into: &$0) }
                total.tabs += merged.tabs
                total.folders += merged.folders
            } catch {
                lastError = error
            }
        }
        if total.tabs == 0, let lastError { throw lastError }
        return total
    }

    /// Imports bookmarks from a `.plist` (Safari), `.json` (Chrome), or `.html` (Safari / Chrome Netscape HTML export).
    func importBookmarksFile(_ file: URL, folderName: String = "Imported Bookmarks") throws -> SafariImport.Report {
        let ext = file.pathExtension.lowercased()
        let data = try Data(contentsOf: file)
        if ext == "json" {
            let chrome = try ChromeImport(data, folderName: folderName)
            let merged = change { chrome.merge(into: &$0) }
            return SafariImport.Report(tabs: merged.tabs, folders: merged.folders)
        }
        if ext == "html" || ext == "htm" {
            let html = String(decoding: data, as: UTF8.self)
            let parsed = try SafariImport(bookmarksHTML: html, folderName: folderName)
            return change { parsed.merge(into: &$0) }
        }
        let safari = try SafariImport(data, folderName: folderName)
        return change { safari.merge(into: &$0) }
    }

    /// Imports browsing history from SQLite (`History` / `History.db`) or Safari's exported `History.json`.
    func importHistoryFile(_ file: URL) throws -> Int {
        let count: Int
        if file.pathExtension.lowercased() == "json" {
            let visits = try SafariImport.parseHistoryJSON(Data(contentsOf: file))
            count = history.add(visits: visits)
        } else {
            count = importHistory([file])
        }
        if count > 0, self === Core.shared, !isPrivate { ICloudSync.shared.scheduleHistorySync() }
        return count
    }

    /// Unpacks a Safari export `.zip` (`File -> Export Browsing Data to File…`) and imports bookmarks, history, and passwords in one step.
    func importSafariArchive(_ zipURL: URL) throws -> ArchiveImportReport {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appending(path: "tern-safari-import-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let proc = Process()
        proc.executableURL = URL(filePath: "/usr/bin/ditto")
        proc.arguments = ["-x", "-k", zipURL.path, dir.path]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw SafariImport.Failure(errorDescription: "Could not unpack that Safari export archive.")
        }

        var report = ArchiveImportReport()
        let files = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey])?.compactMap { $0 as? URL } ?? []
        for file in files {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let ext = file.pathExtension.lowercased()
            let lower = file.lastPathComponent.lowercased()
            if ext == "html" || ext == "htm" {
                if let merged = try? importBookmarksFile(file, folderName: "Safari") {
                    report.tabs += merged.tabs
                    report.folders += merged.folders
                }
            } else if ext == "json", lower.contains("history") {
                if let count = try? importHistoryFile(file) { report.history += count }
            } else if ext == "csv" {
                if let text = try? String(contentsOf: file, encoding: .utf8) {
                    report.passwords += Passwords.shared.bring(text)
                }
            }
        }
        return report
    }

    /// Browsers on this Mac whose history can be brought over directly, with the files that hold it.
    static var otherHistories: [(name: String, files: [URL])] {
        browserSources.compactMap { $0.historyFiles.isEmpty ? nil : ($0.name, $0.historyFiles) }
    }

    func importHistory(_ files: [URL]) -> Int {
        let count = files.reduce(0) { sum, file in
            sum + (file.pathExtension == "db" ? history.addFromSafari(file: file) : history.add(from: file))
        }
        if count > 0, self === Core.shared, !isPrivate { ICloudSync.shared.scheduleHistorySync() }
        return count
    }
}
