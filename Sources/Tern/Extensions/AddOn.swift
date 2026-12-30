import AppKit
import Observation
import TernCore
import WebKit

/// An extension the user has added.
@available(macOS 15.4, *)
@Observable final class AddOn: Identifiable {
    /// What Tern writes down about it.
    struct Record: Codable {
        /// Part of the addresses of its pages, and the name of its folder. Chrome's and Edge's are the ones their shops use.
        var id: String
        var listing: ExtensionShop.Listing?
        /// An extension that is part of an app on this Mac, as Safari's are. It stays in its app and is updated with it.
        var app: String?
        var name: String
        var version: String
        var isOn = true
        var isPinned = false
        /// Its shop vouched for it. One that did not come from a shop could claim any ID.
        var isVouched = false
        /// What it was allowed after it was added, on top of what its manifest asks for.
        var granted: Set<String> = []
        var sites: Set<String> = []
        /// Sites it has to leave alone.
        var blocked: Set<String> = []
        /// What it wants to hear about while it sleeps.
        var listens: [String] = []
        /// A version that wants more than the user agreed to, and waits for a yes.
        var waiting: String?
        /// It was just added, or updated from this version, and has not heard of it yet.
        var isNew: Bool?
        var updatedFrom: String?
        /// Set by password managers that want to be the only one.
        var keepsPasswords: Bool?
    }
    var record: Record { didSet { Extensions.shared.saveSoon() } }
    var id: String { record.id }

    private(set) var manifest: ExtensionManifest?
    private(set) var context: WKWebExtensionContext?
    /// Why it does not run.
    private(set) var problem: String?
    /// Errors in its scripts since it started, the latest last.
    private(set) var faults: [String] = []
    /// Goes up when its button changes, so that views look again.
    var look = 0
    @ObservationIgnored let ears = ExtensionEars()
    /// The pages of its side panel: one for every tab, or one for all.
    @ObservationIgnored var panels: [String?: (path: String?, isOn: Bool)] = [:]
    var opensPanel = false

    init(_ record: Record) { self.record = record }

    var folder: URL { Extensions.folder.appending(path: "\(id)/\(record.version)", directoryHint: .isDirectory) }
    var name: String { context?.webExtension.displayName ?? manifest?.name ?? record.name }
    var isRunning: Bool { context != nil }
    func icon(_ size: CGFloat = 32) -> NSImage? { context?.webExtension.icon(for: CGSize(width: size, height: size)) ?? storedIcon }
    /// The picture of one that is switched off comes straight from its files.
    @ObservationIgnored private lazy var storedIcon: NSImage? = {
        guard let icons = manifest?.json.icons.object, let largest = icons.max(by: { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) })?.value.string else {
            return nil
        }
        return NSImage(contentsOf: folder.appending(path: largest))
    }()

    /// Whether it may use a feature, by its manifest or because the user allowed it later.
    func may(_ permission: String) -> Bool { manifest?.permissions.contains(permission) == true || record.granted.contains(permission) }

    // MARK: Running

    private var scheme: String {
        switch record.listing?.shop {
        case .chrome, .edge: "chrome-extension"
        case .firefox: "moz-extension"
        case nil: record.app != nil ? "safari-web-extension" : manifest?.firefoxID != nil && manifest?.id == nil ? "moz-extension" : "chrome-extension"
        }
    }

    /// Runs it with everything its manifest asks for. The user agreed to that when adding it.
    func start() async {
        guard context == nil else { return }
        (problem, faults) = (nil, [])
        do {
            let source = record.app.flatMap { Bundle(path: $0) }
            let inside = source?.resourceURL ?? folder
            manifest = try ExtensionManifest(in: inside)
            if source == nil { try ExtensionPackage.refresh(folder, bridge: ExtensionBridge.script) }
            guard record.isOn else { return }
            let e = if let source { try await WKWebExtension(appExtensionBundle: source) } else { try await WKWebExtension(resourceBaseURL: folder) }
            let c = WKWebExtensionContext(for: e)
            c.uniqueIdentifier = id
            if let base = URL(string: "\(scheme)://\(id)/") { c.baseURL = base }
            c.isInspectable = true
            for permission in e.requestedPermissions.union(record.granted.map { .init($0) }) { c.setPermissionStatus(.grantedExplicitly, for: permission) }
            admit(c)
            try Extensions.shared.controller.load(c)
            context = c
            ears.start(for: self)
        } catch {
            problem = error.localizedDescription
            NSLog("Tern could not start the extension %@: %@", record.name, "\(error)")
        }
    }

    func note(_ fault: String, in page: String) {
        let text = page.isEmpty ? fault : "\(page): \(fault)"
        if faults.last != text { faults = faults.suffix(49) + [text] }
    }

    func stop() {
        ears.stop()
        guard let c = context else { return }
        try? Extensions.shared.controller.unload(c)
        context = nil
    }

    // MARK: Sites

    /// Lets it on all sites it asked for, except those the user keeps it off.
    private func admit(_ c: WKWebExtensionContext) {
        for pattern in c.webExtension.allRequestedMatchPatterns { c.setPermissionStatus(.grantedExplicitly, for: pattern) }
        for site in record.sites { if let p = try? WKWebExtension.MatchPattern(string: site) { c.setPermissionStatus(.grantedExplicitly, for: p) } }
        for site in record.blocked { for p in Self.patterns(site) { c.setPermissionStatus(.deniedExplicitly, for: p) } }
    }
    private static func patterns(_ host: String) -> [WKWebExtension.MatchPattern] {
        ["*://\(host)/*", "*://*.\(host)/*"].compactMap { try? WKWebExtension.MatchPattern(string: $0) }
    }
    func isBlocked(on url: URL?) -> Bool { url?.host().map { !blocks(on: $0).isEmpty } ?? false }
    /// The sites it has to leave alone that a host belongs to. A site covers everything below it.
    private func blocks(on host: String) -> Set<String> { record.blocked.filter { host == $0 || host.hasSuffix("." + $0) } }
    /// Keeps it off a site, or lets it back on. Pages that are open notice when they load again.
    func block(_ on: Bool, on url: URL) {
        guard let host = url.host().map(Self.plain) else { return }
        let changed = on ? [host] : blocks(on: host)
        if on { record.blocked.insert(host) } else { record.blocked.subtract(changed) }
        guard let context else { return }
        for p in changed.flatMap(Self.patterns) { context.setPermissionStatus(on ? .deniedExplicitly : .unknown, for: p) }
        // A refusal takes back what was allowed for the same site, so that is given again.
        admit(context)
    }
    private static func plain(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }

    /// Whether a website may show one of its pages. Extensions name those in their manifest.
    func isOpen(_ page: URL, to site: URL?) -> Bool {
        let path = String(page.path().drop { $0 == "/" }), all = manifest?.json.web_accessible_resources.array ?? []
        return all.contains { entry in
            let files = entry.string.map { [$0] } ?? entry.resources.array?.compactMap(\.string) ?? []
            let sites = entry.matches.array?.compactMap(\.string)
            let isWelcome = sites?.contains { s in site.flatMap { u in (try? WKWebExtension.MatchPattern(string: s))?.matches(u) } ?? false } ?? true
            return isWelcome && files.contains { Self.fits(path, $0.hasPrefix("/") ? String($0.dropFirst()) : $0) }
        }
    }
    private static func fits(_ path: String, _ pattern: String) -> Bool {
        let rule =
            "^"
            + pattern.split(separator: "*", omittingEmptySubsequences: false).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(
                separator: ".*") + "$"
        return path.range(of: rule, options: .regularExpression) != nil
    }

    // MARK: Its button

    func action(on win: WindowModel?) -> WKWebExtension.Action? { context?.action(for: win?.face) }
    func press(in win: WindowModel) {
        guard context != nil else { return }
        if opensPanel, may("sidePanel") { return win.toggle(panelOf: self) }
        win.pressed = id
        context?.performAction(for: win.face)
    }
    /// What it offers in the menu of a tab.
    func menu(on win: WindowModel?) -> [NSMenuItem] { win?.face.flatMap { context?.menuItems(for: $0) } ?? [] }

    func openOptions() { if let url = context?.optionsPageURL { Extensions.shared.show(url) } }
}

/// What an extension listens for, and how it hears of it. Pages that are open are told at once. The background script may be
/// asleep, so it is woken and then asks what happened.
@available(macOS 15.4, *)
final class ExtensionEars {
    private weak var addOn: AddOn?
    private var pages: [ObjectIdentifier: (port: WKWebExtension.MessagePort, events: Set<String>)] = [:]
    private var waiting: [JSON] = []
    private var calledAt = Date.distantPast

    func start(for a: AddOn) { addOn = a }
    func stop() { (pages, waiting) = ([:], []) }

    func hears(_ event: String) -> Bool { addOn?.record.listens.contains(event) == true || pages.values.contains { $0.events.contains(event) } }

    func tell(_ event: String, _ args: JSON...) { tell(event, list: args) }
    func tell(_ event: String, list args: [JSON]) {
        let news: JSON = [.string(event), .array(args)], message: JSON = ["event": .string(event), "args": .array(args)]
        for page in pages.values where page.events.contains(event) { page.port.sendMessage(message.bridged, completionHandler: nil) }
        guard addOn?.record.listens.contains(event) == true else { return }
        waiting = waiting.suffix(499) + [news]
        call()
    }
    /// The background script runs and says what it wants to hear of.
    func listen(_ events: [String]) {
        guard let a = addOn else { return }
        if a.record.listens != events { a.record.listens = events }
        guard events.contains("runtime.onInstalled"), a.record.isNew == true || a.record.updatedFrom != nil else { return }
        let old = a.record.updatedFrom
        (a.record.isNew, a.record.updatedFrom) = (nil, nil)
        tell("runtime.onInstalled", old.map { ["reason": "update", "previousVersion": .string($0)] } ?? ["reason": "install"])
    }
    private func call() {
        // One call brings everything that waits. If nobody came for it, the next event calls again.
        guard Date.now.timeIntervalSince(calledAt) > 5, let c = addOn?.context, let command = c.commands.first(where: { $0.id == ExtensionPackage.wake }) else {
            return
        }
        calledAt = .now
        let here = c.focusedWindow?.activeTab?(for: c), wasUsed = here.map(c.hasActiveUserGesture) ?? false
        c.performCommand(command)
        // To WebKit a command is something the user did, which would open the page in front to the extension.
        if let here, !wasUsed { c.clearUserGesture(in: here) }
    }
    func collect() -> JSON {
        defer { (waiting, calledAt) = ([], .distantPast) }
        return .array(waiting)
    }

    /// A page of the extension that is open and wants to hear of things right away.
    func connect(_ port: WKWebExtension.MessagePort) {
        let key = ObjectIdentifier(port)
        pages[key] = (port, [])
        port.messageHandler = { [weak self] message, _ in
            self?.pages[key]?.events = Set(JSON(bridging: message).listen.array?.compactMap(\.string) ?? [])
        }
        port.disconnectHandler = { [weak self] _ in self?.pages[key] = nil }
    }
}
