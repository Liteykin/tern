import Foundation

/// What an extension says about itself in `manifest.json`.
package struct ExtensionManifest: Sendable {
    package var json: JSON
    private let words: [String: String]

    package struct Unreadable: LocalizedError {
        package let errorDescription: String? = "There is no extension in there: its manifest is missing or damaged."
        package init() {}
    }

    /// Reads it from the extension's folder. A copy of it from before Tern's changes comes first, where there is one.
    package init(in folder: URL, languages: [String] = Locale.preferredLanguages) throws {
        let json = (try? Self.read(folder.appending(path: ExtensionPackage.original))) ?? (try? Self.read(folder.appending(path: "manifest.json")))
        guard let json, json.name.string != nil, json.version.string != nil else { throw Unreadable() }
        self.json = json
        words = Self.words(in: folder, languages: languages, fallback: json.default_locale.string)
    }

    package init(_ json: JSON) { (self.json, words) = (json, [:]) }

    /// Chrome allows notes and stray commas in it, and so does this.
    package static func read(_ file: URL) throws -> JSON {
        var data = try Data(contentsOf: file)
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { data = data.dropFirst(3) }
        return JSON(bridging: try JSONSerialization.jsonObject(with: Data(data), options: .json5Allowed))
    }

    private static func words(in folder: URL, languages: [String], fallback: String?) -> [String: String] {
        let wanted = languages.flatMap { l in [l.replacing("-", with: "_"), l.split(separator: "-").first.map(String.init) ?? l] } + [fallback ?? "en"]
        for language in wanted {
            guard let json = try? read(folder.appending(path: "_locales/\(language)/messages.json")) else { continue }
            return Dictionary((json.object ?? [:]).map { ($0.key.lowercased(), $0.value.message.string ?? "") }) { a, _ in a }
        }
        return [:]
    }
    private func text(_ value: JSON) -> String {
        guard let text = value.string else { return "" }
        guard text.hasPrefix("__MSG_"), text.hasSuffix("__") else { return text }
        return words[text.dropFirst(6).dropLast(2).lowercased()] ?? text
    }

    package var name: String { text(json.name) }
    package var summary: String { text(json["description"]) }
    package var version: String { json.version.string ?? "0" }
    package var isTheme: Bool { !json.theme.isNull }
    /// The ID that comes with a key in the manifest, which is how extensions under development keep theirs.
    package var id: String? {
        json.key.string.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }.map(CRX.id)
    }
    /// The name Firefox knows it by.
    package var firefoxID: String? { json.browser_specific_settings.gecko.id.string ?? json.applications.gecko.id.string }

    private func strings(_ value: JSON) -> [String] { value.array?.compactMap(\.string) ?? [] }
    private static func isSite(_ text: String) -> Bool { text == "<all_urls>" || text.contains("://") }
    /// What it may use, without sites.
    package var permissions: Set<String> { Set(strings(json.permissions).filter { !Self.isSite($0) }) }
    package var optionalPermissions: Set<String> { Set(strings(json.optional_permissions).filter { !Self.isSite($0) }) }
    /// Every site it wants to work on.
    package var sites: Set<String> {
        let scripts = json.content_scripts.array?.flatMap { strings($0.matches) } ?? []
        return Set(strings(json.host_permissions) + strings(json.permissions).filter(Self.isSite) + scripts)
    }

    package var panel: String? { json.side_panel.default_path.string ?? json.sidebar_action.default_panel.string }
    package var keyword: String? { json.omnibox.keyword.string }
    package var background: String? { json.background.page.string ?? (strings(json.background.scripts).isEmpty ? nil : "_generated_background_page.html") }
    package var hasButton: Bool { !json.action.isNull || !json.browser_action.isNull }

    /// Its powers in plain words, the farthest-reaching first.
    package var powers: [String] {
        let everywhere = sites.contains { $0 == "<all_urls>" || $0.contains("://*/") }
        var said: [String] = []
        if everywhere {
            said.append("Read and change everything on every site you visit")
        } else if !sites.isEmpty {
            let hosts = Set(sites.compactMap { $0.split(separator: "://").last?.split(separator: "/").first.map { String($0).replacing("*.", with: "") } })
                .sorted()
            said.append(
                "Read and change everything on \(hosts.prefix(5).formatted(.list(type: .and)))" + (hosts.count > 5 ? " and \(hosts.count - 5) more sites" : ""))
        }
        let words = [
            ("nativeMessaging", "Work together with apps on this Mac"), ("history", "Read and change your history"),
            ("bookmarks", "Read and change your pinned tabs"),
            ("cookies", "Read and change cookies on those sites"), ("downloads", "Manage your downloads"),
            ("browsingData", "Delete your history, cookies and caches"),
            ("proxy", "Send your traffic through another server"), ("management", "See your other extensions"), ("topSites", "See the sites you visit most"),
            ("tabs", "See the address and title of your tabs"), ("webNavigation", "See which pages you open"), ("webRequest", "See what pages load"),
            ("clipboardRead", "Read what you copy"), ("clipboardWrite", "Change what you copied"), ("userScripts", "Run scripts of your own on pages"),
            ("sessions", "See and reopen closed tabs"), ("notifications", "Show notifications"), ("privacy", "Change privacy settings"),
        ]
        return said + words.filter { permissions.contains($0.0) && !(everywhere && ["tabs", "webNavigation", "webRequest"].contains($0.0)) }.map(\.1)
    }

    /// What it asks for that WebKit has no way of doing.
    package var limits: [String] {
        let words = [
            ("webRequestBlocking", "Block ads and other requests the old way. If there is a “Lite” version for newer browsers, that one works."),
            ("debugger", "Steer pages the way a debugger does"), ("tabCapture", "Record tabs"), ("desktopCapture", "Record the screen"),
            ("pageCapture", "Save whole pages as one file"), ("dns", "Look up the addresses of servers"),
        ]
        return words.filter { permissions.contains($0.0) }.map(\.1)
    }

    /// Whether this version wants more than the user agreed to before.
    package func wantsMore(than old: (permissions: Set<String>, sites: Set<String>)) -> Bool {
        let harmless: Set = [
            "alarms", "contextMenus", "menus", "storage", "unlimitedStorage", "offscreen", "scripting", "activeTab", "idle", "power", "favicon",
        ]
        let isEverywhere = old.sites.contains("<all_urls>") || old.sites.contains("*://*/*")
        return !permissions.subtracting(old.permissions).subtracting(harmless).isEmpty || (!isEverywhere && !sites.isSubset(of: old.sites))
    }
}
