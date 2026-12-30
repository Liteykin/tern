import AppKit
import NaturalLanguage
import TernCore
import WebKit

/// Answers what the bridge asks for an extension: the features of Chrome that WebKit does not have. Whether the extension may
/// use a feature is decided here and not in the bridge, which runs in the extension's own hands.
@available(macOS 15.4, *)
struct ExtensionCalls {
    let addOn: AddOn
    let win: WindowModel?
    var core: Core { .shared }

    init(_ addOn: AddOn, _ win: WindowModel?) { (self.addOn, self.win) = (addOn, win) }

    struct Missing: LocalizedError {
        let errorDescription: String?
        init(_ name: String) { errorDescription = "\(name) is not available in this browser." }
    }

    /// Features that need no permission.
    private static let free: Set = ["runtime", "tabs", "i18n", "permissions", "omnibox", "sidebarAction", "management.getSelf", "management.uninstallSelf"]
    private func check(_ name: String) throws {
        let parts = name.split(separator: "."), space = parts.dropLast().joined(separator: ".")
        guard !Self.free.contains(space), !Self.free.contains(name) else { return }
        let needed = space == "instanceID" ? "gcm" : space
        guard addOn.may(needed) else { throw Oops("This needs the permission “\(needed)”.") }
    }

    func answer(_ name: String, _ args: [JSON]) async throws -> JSON {
        try check(name)
        let first = args.first ?? .null
        switch name.split(separator: ".").first {
        case "history", "topSites", "bookmarks", "sessions", "readingList": return try library(name, args)
        case "downloads": return try await downloads(name, args)
        case "notifications", "tts", "power", "idle", "system", "fontSettings": return try await mac(name, args)
        case "sidePanel", "sidebarAction": return try panel(name, args)
        case "browsingData": return try await erase(name, args)
        default: break
        }
        switch name {
        case "runtime.restart", "runtime.restartAfterDelay": return .null
        case "i18n.detectLanguage": return languages(first.string ?? "")

        case "permissions.request":
            let wanted = first.array?.compactMap(\.string) ?? []
            guard Set(wanted).isSubset(of: addOn.manifest?.optionalPermissions ?? []) else {
                throw Oops("Only permissions specified in the manifest may be requested.")
            }
            guard await Extensions.shared.allows(addOn, wanted) else { return false }
            addOn.record.granted.formUnion(wanted)
            return true
        case "permissions.remove":
            addOn.record.granted.subtract(first.array?.compactMap(\.string) ?? [])
            return true

        case "tabs.highlight":
            let w = try window(), pages = w.core.state.pagesInOrder, n = first.tabs.int ?? first.tabs[0].int ?? -1
            guard pages.indices.contains(n) else { throw Oops("No tab at index: \(n).") }
            w.select(pages[n])
            return ["focused": true]
        case "tabs.getZoomSettings": return ["mode": "automatic", "scope": "per-tab", "defaultZoomFactor": 1]
        case "tabs.setZoomSettings": return .null
        case "tabs.discard":
            let face = try tab(first)
            guard win?.shown.contains(where: { $0.id == face.id }) != true else { throw Oops("The tab in front cannot be discarded.") }
            core.pool.rest(face.id)
            return .null
        case "tabs.about":
            return .array(
                try tabs(first.array ?? []).map { t in
                    let folder: String? = if case .folder(let f) = core.state.place(of: t.id) { f } else { nil }
                    return ["groupId": .int(folder.map(Self.number) ?? -1), "discarded": .bool(t.page == nil)]
                })
        case "tabs.group": return try group(args)
        case "tabs.ungroup":
            for t in first.array ?? [] { try core.change { [id = tab(t).id, space = window().spaceID] in _ = $0.move(id, to: .today(space: space), at: 0) } }
            return .null
        case "tabGroups.get", "tabGroups.query", "tabGroups.update", "tabGroups.move": return try groups(name, args)

        case "search.query":
            guard let url = core.search(first.text.string ?? "") else { return .null }
            try window().open(url, first.disposition.string == "NEW_TAB" ? .foreground : .here)
            return .null
        case "omnibox.setDefaultSuggestion": return .null
        case "omnibox.suggest":
            Keywords.shared.offer(args.last?.array ?? [], for: addOn)
            return .null

        case "identity.launchWebAuthFlow": return .string(try await SignInFlow.run(first, for: addOn).absoluteString)
        case "identity.getAuthToken": throw Oops("Tern is not signed in to Google. Use launchWebAuthFlow.")

        case "management.getSelf": return about(addOn)
        case "management.getAll": return .array(Extensions.shared.all.map(about))
        case "management.get":
            guard let other = first.string.flatMap({ Extensions.shared[$0] }) else { throw Oops("Failed to find extension with id \(first.string ?? "").") }
            return about(other)
        case "management.getPermissionWarningsById":
            return .array(first.string.flatMap { Extensions.shared[$0] }?.manifest?.powers.map(JSON.string) ?? [])
        case "management.uninstallSelf":
            let q = NSAlert()
            q.messageText = "Remove “\(addOn.name)”?"
            q.informativeText = "The extension asks to be removed. What it saved goes along."
            q.addButton(withTitle: "Remove")
            q.addButton(withTitle: "Cancel")
            if await Extensions.shared.answer(q, in: win?.window) { Extensions.shared.remove(addOn) }
            return .null

        case "privacy.passwords":
            if first == "set" { addOn.record.keepsPasswords = args.last?.bool == false } else if first == "clear" { addOn.record.keepsPasswords = nil }
            if first != "get" { Engine.renewScripts() }
            let isOurs = addOn.record.keepsPasswords != nil
            return [
                "value": .bool(core.state.settings.savePasswords && !Extensions.shared.keepsPasswords),
                "levelOfControl": .string(isOurs ? "controlled_by_this_extension" : "controllable_by_this_extension"),
            ]
        case "proxy.get": return Proxies.shared.state(for: addOn.id)
        case "proxy.set":
            try Proxies.shared.set(first, for: addOn.id)
            return .null
        case "proxy.clear":
            Proxies.shared.clear(addOn.id)
            return .null

        case "userScripts.write": return .array(try write(first.string ?? "", args.last ?? .null).map(JSON.string))
        case "userScripts.saved": return (try? ExtensionManifest.read(scripts.appending(path: "saved.json"))) ?? []
        case "userScripts.save":
            try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
            try first.encoded.write(to: scripts.appending(path: "saved.json"), options: .atomic)
            return .null
        default: throw Missing(name)
        }
    }

    // MARK: Finding things

    func window() throws -> WindowModel {
        if let win, win.lone == nil { return win }
        return AppDelegate.shared.browserWindow(for: core).model
    }
    /// WebKit numbers tabs in its own way. The bridge says where the tabs are and what they show instead.
    func tabs(_ places: [JSON]) throws -> [TabFace] {
        let pages = core.state.pagesInOrder.map { Extensions.shared.faces.face($0) }, context = addOn.context
        let all = ([try window()] + core.windows.allObjects).filter { $0.lone == nil }.map { w in pages.filter { $0.win === w } }
        return try places.map { place in
            let n = place.index.int ?? -1, url = place.url.string ?? ""
            let fitting = all.compactMap { $0.indices.contains(n) ? $0[n] : nil }
            guard let found = fitting.first(where: { t in context.flatMap { t.url(for: $0)?.absoluteString } == url }) ?? fitting.first else {
                throw Oops("No such tab.")
            }
            return found
        }
    }
    func tab(_ place: JSON) throws -> TabFace { try tabs([place])[0] }
    private func about(_ a: AddOn) -> JSON {
        [
            "id": .string(a.id), "name": .string(a.name), "shortName": .string(a.manifest?.json.short_name.string ?? a.name),
            "version": .string(a.record.version),
            "description": .string(a.manifest?.summary ?? ""), "enabled": .bool(a.record.isOn), "mayDisable": true, "type": "extension",
            "installType": .string(a.record.listing == nil ? "development" : "normal"), "offlineEnabled": true, "isApp": false,
            "optionsUrl": .string(a.context?.optionsPageURL?.absoluteString ?? ""), "homepageUrl": .string(a.record.listing?.page.absoluteString ?? ""),
            "permissions": .array((a.manifest?.permissions ?? []).sorted().map(JSON.string)),
            "hostPermissions": .array((a.manifest?.sites ?? []).sorted().map(JSON.string)),
        ]
    }
    private func languages(_ text: String) -> JSON {
        let guess = NLLanguageRecognizer()
        guess.processString(text)
        let all = guess.languageHypotheses(withMaximum: 3).sorted { $0.value > $1.value }
        return [
            "isReliable": .bool((all.first?.value ?? 0) > 0.7),
            "languages": .array(all.map { ["language": .string($0.key.rawValue), "percentage": .int(Int($0.value * 100))] }),
        ]
    }

    // MARK: Scripts people bring themselves

    private var scripts: URL { Extensions.folder.appending(path: "\(addOn.id)/scripts") }
    /// Puts a script among the files of the extension, where WebKit runs scripts from. `parts` are code or names of its own files.
    private func write(_ id: String, _ parts: JSON) throws -> [String] {
        let folder = addOn.folder.appending(path: "tern/scripts")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Numbers in the names keep WebKit from using what it remembers of an older text.
        return try (parts.array ?? []).map { part in
            if let file = part.file.string { return file }
            let code = part.code.string ?? "", name = SelfNamed.name(id + "\n" + code) + ".js"
            try code.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
            return "tern/scripts/" + name
        }
    }
}

enum SelfNamed {
    /// A short name made from a text, the same for the same text.
    static func name(_ text: String) -> String {
        String(text.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }, radix: 36)
    }
}
