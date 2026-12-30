import AppKit
import CryptoKit
import Observation
import TernCore
import UniformTypeIdentifiers
import WebKit

/// Extensions for Chrome, Edge, Firefox and Safari, run by WebKit. Private windows never load them.
@available(macOS 15.4, *)
@Observable final class Extensions: NSObject {
    static let shared = Extensions()
    static let folder = Core.folder.appending(path: "Extensions")
    @ObservationIgnored let controller: WKWebExtensionController
    private(set) var all: [AddOn] = []
    var running: [AddOn] { all.filter(\.isRunning) }
    /// Says what is being added right now, for the button that offers it.
    private(set) var adding: Set<ExtensionShop.Listing> = []
    @ObservationIgnored var faces = Faces()
    /// The tabs as extensions were last told about them.
    @ObservationIgnored var seen: Seen?

    override init() {
        for scheme in ["chrome-extension", "moz-extension", "safari-web-extension"] { WKWebExtension.MatchPattern.registerCustomURLScheme(scheme) }
        // Trials leave nothing behind.
        let c: WKWebExtensionController.Configuration = Core.isTrial ? .nonPersistent() : .default()
        c.defaultWebsiteDataStore = Engine.store(core: .shared, profile: "default")
        c.webViewConfiguration = Engine.plain()
        controller = WKWebExtensionController(configuration: c)
        super.init()
        controller.delegate = self
    }

    subscript(id: String) -> AddOn? { all.first { $0.id == id } }
    subscript(context: WKWebExtensionContext) -> AddOn? { all.first { $0.context === context } }
    subscript(listing: ExtensionShop.Listing) -> AddOn? { all.first { $0.record.listing == listing } }
    /// The extension a page belongs to.
    func owner(of url: URL?) -> AddOn? {
        guard let url, Self.isOwn(url), let host = url.host() else { return nil }
        return self[host]
    }
    nonisolated static func isOwn(_ url: URL) -> Bool { url.scheme?.hasSuffix("-extension") == true }

    // MARK: Keeping them

    private static let list = folder.appending(path: "installed.json")
    @ObservationIgnored private var saving: Task<Void, Never>?

    func loadAll() async {
        guard let data = try? Data(contentsOf: Self.list), let records = try? JSONDecoder().decode([AddOn.Record].self, from: data) else { return }
        all = records.map(AddOn.init)
        await withDiscardingTaskGroup { group in for a in all { group.addTask { await a.start() } } }
        follow(Core.shared.state)
    }
    func saveSoon() {
        guard saving == nil else { return }
        saving = Task {
            try? await Task.sleep(for: .milliseconds(300))
            saving = nil
            save()
        }
    }
    func save() {
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(all.map(\.record)).write(to: Self.list, options: .atomic)
        } catch { NSLog("Tern could not save the list of extensions: %@", "\(error)") }
    }

    func set(_ a: AddOn, on: Bool) async {
        a.record.isOn = on
        if on { await a.start() } else { a.stop() }
        follow(Core.shared.state)
        Engine.renewScripts()
    }

    func remove(_ a: AddOn) {
        a.stop()
        for w in Core.shared.windows.allObjects where w.panel?.id == a.id { w.panel = nil }
        all.removeAll { $0 === a }
        save()
        Proxies.shared.clear(a.id)
        if a.record.app == nil { try? FileManager.default.removeItem(at: Self.folder.appending(path: a.id)) }
        Task {
            // What it saved goes along.
            let types = WKWebExtensionController.allExtensionDataTypes
            let records = await controller.dataRecords(ofTypes: types).filter { $0.uniqueIdentifier == a.id }
            await controller.removeData(ofTypes: types, from: records)
        }
        Engine.renewScripts()
    }

    // MARK: Adding

    enum Refusal: LocalizedError {
        case theme, wrong
        case gone(String)
        case busy
        var errorDescription: String? {
            switch self {
            case .theme: "This is a theme for another browser. Tern has its own colours, in the Space menu."
            case .wrong: "The file does not belong to this extension, so it was left alone."
            case .gone(let shop): "\(shop) has no version of this extension on offer."
            case .busy: "This extension is being added already."
            }
        }
    }

    /// A package that was unpacked and looked at, but not added yet.
    private struct Candidate {
        var folder: URL
        var manifest: ExtensionManifest
        var record: AddOn.Record
    }
    private func unpack(_ file: URL, from listing: ExtensionShop.Listing?) async throws -> Candidate {
        let place = Self.folder.appending(path: ".new/\(UUID().uuidString)"), folder = place.appending(path: "package", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        do {
            let proven = try await ExtensionPackage.unpack(file, into: folder), manifest = try ExtensionManifest(in: folder)
            if manifest.isTheme { throw Refusal.theme }
            if let listing, listing.shop != .firefox, proven != listing.id { throw Refusal.wrong }
            let own = manifest.id ?? manifest.firefoxID.map(Self.name)
            let id = listing?.shop == .firefox ? own ?? Self.name(listing!.id) : proven ?? own ?? Self.name(UUID().uuidString)
            let record = AddOn.Record(id: id, listing: listing, name: manifest.name, version: manifest.version, isVouched: listing != nil)
            return Candidate(folder: folder, manifest: manifest, record: record)
        } catch {
            try? FileManager.default.removeItem(at: place)
            throw error
        }
    }
    /// An address for pages of an extension whose own name would not fit there.
    private static func name(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }.uuidString.lowercased()
    }

    private func install(_ new: Candidate) async throws -> AddOn {
        let files = FileManager.default, old = self[new.record.id]
        try ExtensionPackage.adapt(new.folder, bridge: ExtensionBridge.script)
        var record = new.record
        if let old {
            (record.isOn, record.isPinned, record.granted, record.sites) = (old.record.isOn, old.record.isPinned, old.record.granted, old.record.sites)
            (record.blocked, record.listens, record.keepsPasswords) = (old.record.blocked, old.record.listens, old.record.keepsPasswords)
            (record.isNew, record.updatedFrom) = (old.record.isNew, old.record.isNew == true || old.record.version == record.version ? nil : old.record.version)
            // A file can claim to be any extension, so it does not inherit what the user allowed the one from the store.
            if record.listing == nil { (record.listing, record.isVouched, record.granted, record.sites) = (old.record.listing, false, [], []) }
            old.stop()
        } else {
            record.isNew = true
            record.isPinned = new.manifest.hasButton && all.count(where: \.record.isPinned) < 4
        }
        let a = AddOn(record)
        try? files.removeItem(at: Self.folder.appending(path: record.id))
        try files.createDirectory(at: a.folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: new.folder, to: a.folder)
        try? files.removeItem(at: new.folder.deletingLastPathComponent())
        return try await adopt(a)
    }
    func adopt(_ record: AddOn.Record) async throws -> AddOn { try await adopt(AddOn(record)) }
    private func adopt(_ a: AddOn) async throws -> AddOn {
        if let n = all.firstIndex(where: { $0.id == a.id }) {
            all[n].stop()
            all[n] = a
        } else {
            all.append(a)
        }
        await a.start()
        save()
        follow(Core.shared.state)
        if let problem = a.problem { throw Oops(problem) }
        return a
    }

    private func isWelcome(_ new: Candidate, in window: NSWindow?) async -> Bool {
        let note = "\n\nIt does not come from a store, so nobody has checked it. Only add extensions you trust."
        return await welcomes(new.manifest, icon: icon(of: new), note: new.record.listing == nil ? note : "", in: window)
    }
    func welcomes(_ manifest: ExtensionManifest, icon: NSImage? = nil, note: String, in window: NSWindow?) async -> Bool {
        let a = NSAlert(), powers = manifest.powers
        a.messageText = "Add “\(manifest.name)”?"
        func list(_ all: [String]) -> String { all.map { "•  \($0)" }.joined(separator: "\n") }
        let limits = manifest.limits.isEmpty ? "" : "\n\nThis part of it will not work in Tern:\n" + list(manifest.limits)
        a.informativeText = (powers.isEmpty ? "It asks for nothing special." : "It can:\n" + list(powers)) + limits + note
        if let icon { a.icon = icon }
        a.addButton(withTitle: "Add")
        a.addButton(withTitle: "Cancel")
        return await answer(a, in: window)
    }
    private func icon(of new: Candidate) -> NSImage? {
        let largest = new.manifest.json.icons.object?.max { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }
        return largest?.value.string.flatMap { NSImage(contentsOf: new.folder.appending(path: $0)) }
    }
    /// How questions are answered. The self-test puts its own answer here.
    @ObservationIgnored var answers: ((NSAlert) -> Bool)?
    func answer(_ a: NSAlert, in window: NSWindow?) async -> Bool {
        if let answers { return answers(a) }
        return await a.show(on: window) == .alertFirstButtonReturn
    }

    /// Adds a CRX, XPI, ZIP or folder. Nil means that the user decided against it.
    @discardableResult func add(_ file: URL, in window: NSWindow? = nil) async throws -> AddOn? {
        let new = try await unpack(file, from: nil)
        guard await isWelcome(new, in: window) else {
            try? FileManager.default.removeItem(at: new.folder.deletingLastPathComponent())
            return nil
        }
        return try await install(new)
    }
    func choose(in window: NSWindow?) async -> String {
        let panel = NSOpenPanel()
        panel.message = "Choose an extension: a CRX or XPI file, a ZIP, or its folder."
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.folder, .zip] + ["crx", "xpi"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let file = panel.url else { return "" }
        do { return try await add(file, in: window).map { "Added \($0.name)." } ?? "" } catch { return error.localizedDescription }
    }

    /// Adds an extension from its shop. Nil means that the user decided against it.
    @discardableResult func add(_ listing: ExtensionShop.Listing, in window: NSWindow? = nil) async throws -> AddOn? {
        guard adding.insert(listing).inserted else { throw Refusal.busy }
        defer { adding.remove(listing) }
        guard let offer = try await Shops.offers(for: [listing])[listing] else { throw Refusal.gone(listing.shop.title) }
        let new = try await fetch(offer, for: listing)
        guard await isWelcome(new, in: window) else {
            try? FileManager.default.removeItem(at: new.folder.deletingLastPathComponent())
            return nil
        }
        return try await install(new)
    }
    private func fetch(_ offer: ExtensionShop.Offer, for listing: ExtensionShop.Listing) async throws -> Candidate {
        let file = try await Shops.fetch(offer)
        defer { try? FileManager.default.removeItem(at: file) }
        return try await unpack(file, from: listing)
    }

    // MARK: Staying up to date

    private static let checked = "extensionsChecked"
    func updateDaily() {
        let last = Core.defaults.object(forKey: Self.checked) as? Date ?? .distantPast
        guard !Core.isTrial, Core.defaults.object(forKey: "extensionUpdates") as? Bool ?? true, Date.now.timeIntervalSince(last) > 86_400 else { return }
        Task { try? await update() }
    }
    /// Gets newer versions. One that wants more than the user agreed to waits until they say yes.
    @discardableResult func update() async throws -> Int {
        var count = 0
        Core.defaults.set(Date.now, forKey: Self.checked)
        let offers = try await Shops.offers(for: all.compactMap(\.record.listing))
        for a in all {
            guard let listing = a.record.listing, let offer = offers[listing], ExtensionShop.isNewer(offer.version, than: a.record.version) else { continue }
            guard let new = try? await fetch(offer, for: listing) else { continue }
            if let old = a.manifest, new.manifest.wantsMore(than: (old.permissions.union(a.record.granted), old.sites.union(a.record.sites))) {
                a.record.waiting = offer.version
                try? FileManager.default.removeItem(at: new.folder.deletingLastPathComponent())
            } else if (try? await install(new)) != nil {
                count += 1
            }
        }
        return count
    }
    func show(_ url: URL) {
        let w = AppDelegate.shared.browserWindow(for: .shared)
        w.bringForward()
        w.model.open(url, .foreground)
    }
}
