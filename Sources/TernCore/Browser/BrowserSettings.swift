/// Everything the user can set. What a file does not mention keeps its default, so older files stay good.
package struct BrowserSettings: Codable, Hashable, Sendable {
    package var archiveAfterHours = 12.0
    package var searchEngine = "google"
    /// Sites the user added for searching with Tab.
    package var sites: [OwnSite] = []
    package var blockTrackers = true
    /// Ask the search engine for suggestions while typing.
    package var suggestions = false
    /// Where links from other apps open: `mini`, `tab` or `space`.
    package var outsideLinks = "mini"
    /// Hours until a Little Tern nobody uses closes itself. 0 means never.
    package var littleHours = 6.0
    package var linkPreviews = true
    package var hoverPreviews = true
    package var autoPip = true
    package var confirmQuit = false
    /// Empty means the Downloads folder.
    package var downloadFolder = ""
    /// `system`, `light` or `dark`.
    package var appearance = "system"
    package var calendar = false
    package var musicApps = true
    package var savePasswords = true
    /// Let Spotlight find pinned tabs and favourites.
    package var spotlight = true
    /// A bar with the full address above every page.
    package var toolbar = false
    /// The same bar, only on sites served from this Mac.
    package var localToolbar = true
    /// Shorten long titles when a tab is pinned, using the Mac's own model.
    package var tidyTitles = false
    /// Give downloads with unreadable names a better one, the same way.
    package var tidyDownloads = false
    /// Sum up a link while Shift is held over it, the same way.
    package var linkSummaries = true
    /// Keep what each page is about, so that history can be searched by meaning.
    package var pageMemory = true
    /// What LLMs may do here through MCP: `off`, `read` or `full`.
    package var assistants = "off"
    /// How readily pages out of sight go to sleep: `least`, `balanced` or `ready`.
    package var memory = "balanced"
    /// Look for new versions once a day.
    package var updates = true
    /// Sync Spaces, tabs, folders, archive and settings through iCloud.
    package var iCloudSync = false
    /// Sync browsing history and notes through iCloud.
    package var iCloudHistory = false
    /// Sync saved passwords through iCloud (iCloud Keychain when entitled, otherwise end-to-end encrypted in iCloud Drive).
    package var iCloudPasswords = false
    /// Periodically bring in iCloud-synced Safari history from this Mac.
    package var syncSafariHistory = false
    /// Shortcuts the user changed, by command name.
    package var shortcuts: [String: String] = [:]

    package init() {}

    private enum CodingKeys: String, CodingKey {
        case sites, suggestions, appearance, calendar, spotlight, toolbar, assistants, memory, updates, shortcuts
        case archiveAfterHours = "archive_after_hours"
        case searchEngine = "search_engine"
        case blockTrackers = "block_trackers"
        case outsideLinks = "outside_links"
        case littleHours = "little_hours"
        case linkPreviews = "link_previews"
        case hoverPreviews = "hover_previews"
        case autoPip = "auto_pip"
        case confirmQuit = "confirm_quit"
        case downloadFolder = "download_folder"
        case musicApps = "music_apps"
        case savePasswords = "save_passwords"
        case localToolbar = "local_toolbar"
        case tidyTitles = "tidy_titles"
        case tidyDownloads = "tidy_downloads"
        case linkSummaries = "link_summaries"
        case pageMemory = "page_memory"
        case iCloudSync = "icloud_sync"
        case iCloudHistory = "icloud_history"
        case iCloudPasswords = "icloud_passwords"
        case syncSafariHistory = "sync_safari_history"
    }

    package init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws { value = try c.decode(key, or: value) }
        try read(.archiveAfterHours, &archiveAfterHours)
        try read(.searchEngine, &searchEngine)
        try read(.sites, &sites)
        try read(.blockTrackers, &blockTrackers)
        try read(.suggestions, &suggestions)
        try read(.outsideLinks, &outsideLinks)
        try read(.littleHours, &littleHours)
        try read(.linkPreviews, &linkPreviews)
        try read(.hoverPreviews, &hoverPreviews)
        try read(.autoPip, &autoPip)
        try read(.confirmQuit, &confirmQuit)
        try read(.downloadFolder, &downloadFolder)
        try read(.appearance, &appearance)
        try read(.calendar, &calendar)
        try read(.musicApps, &musicApps)
        try read(.savePasswords, &savePasswords)
        try read(.spotlight, &spotlight)
        try read(.toolbar, &toolbar)
        try read(.localToolbar, &localToolbar)
        try read(.tidyTitles, &tidyTitles)
        try read(.tidyDownloads, &tidyDownloads)
        try read(.linkSummaries, &linkSummaries)
        try read(.pageMemory, &pageMemory)
        try read(.assistants, &assistants)
        try read(.memory, &memory)
        try read(.updates, &updates)
        try read(.iCloudSync, &iCloudSync)
        try read(.iCloudHistory, &iCloudHistory)
        try read(.iCloudPasswords, &iCloudPasswords)
        try read(.syncSafariHistory, &syncSafariHistory)
        try read(.shortcuts, &shortcuts)
    }
}

/// A site the user can search from the command bar. `%s` in the address stands for the words.
package struct OwnSite: Codable, Hashable, Sendable {
    package var name: String
    package var key: String
    package var url: String

    package init(name: String = "", key: String = "", url: String = "") {
        self.name = name
        self.key = key
        self.url = url
    }
}
