import AppKit
import CryptoKit
import Observation
import TernCore
import WebKit

extension NSAlert {
    @MainActor func show(on window: NSWindow?) async -> NSApplication.ModalResponse {
        if let window, window.attachedSheet == nil { return await beginSheetModal(for: window) }
        return runModal()
    }
}

/// Settings shared by every page.
@MainActor enum Engine {
    private static var stores: [String: WKWebsiteDataStore] = [:]
    private static var privateStores: [ObjectIdentifier: WKWebsiteDataStore] = [:]
    private(set) static var blocker: WKContentRuleList?

    /// Every place that websites keep things in, except for private windows.
    static var allStores: [WKWebsiteDataStore] { [store(core: .shared, profile: "default")] + stores.filter { $0.key != "default" }.map(\.value) }

    static func store(core: Core, profile: String) -> WKWebsiteDataStore {
        if !core.isPrivate, stores[profile] == nil {
            let new = make(profile)
            new.proxyConfigurations = Proxies.shared.routes
            stores[profile] = new
        }
        if core.isPrivate {
            let key = ObjectIdentifier(core)
            if privateStores[key] == nil { privateStores[key] = .nonPersistent() }
            return privateStores[key]!
        }
        return stores[profile]!
    }
    private static func make(_ profile: String) -> WKWebsiteDataStore {
        if Core.isTrial {
            // A fixed identifier made from the trial's name, so repeated runs reuse one store and never see the real logins.
            let d = Array(SHA256.hash(data: Data((Core.folder.lastPathComponent + "/" + profile).utf8)))
            let u = d.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
            // Whoever started the trial removes the store with it.
            try? Data().write(to: Core.folder.appending(path: "store-\(u.uuidString.lowercased())"))
            return WKWebsiteDataStore(forIdentifier: u)
        }
        if profile == "default" { return .default() }
        // Each profile keeps its own cookies and logins under a fixed identifier.
        let key = "profile." + profile
        let id = Core.defaults.string(forKey: key).flatMap(UUID.init) ?? UUID()
        Core.defaults.set(id.uuidString, forKey: key)
        return WKWebsiteDataStore(forIdentifier: id)
    }

    /// One pool for every page. Left alone, WebKit makes one for each, with caches of its own and another look at every font on the Mac.
    private static let processes: NSObject? = {
        // Not in WebKit's public headers. It keeps a spare process waiting by default, which costs memory and was not measurably faster.
        let make = Selector(("_initWithConfiguration:")), quiet = Selector(("setPrewarmsProcessesAutomatically:"))
        guard let pool = NSClassFromString("WKProcessPool") as? NSObject.Type else { return nil }
        guard let kind = NSClassFromString("_WKProcessPoolConfiguration") as? NSObject.Type, kind.instancesRespond(to: quiet), pool.instancesRespond(to: make)
        else { return pool.init() }
        let configuration = kind.init()
        configuration.setValue(false, forKey: "prewarmsProcessesAutomatically")
        typealias Make = @convention(c) (AnyObject, Selector, AnyObject) -> Unmanaged<NSObject>
        let blank = pool.perform(NSSelectorFromString("alloc"))!.takeUnretainedValue()
        return unsafeBitCast(pool.instanceMethod(for: make), to: Make.self)(blank, make, configuration).takeUnretainedValue()
    }()

    static func forget(_ core: Core) { privateStores[ObjectIdentifier(core)] = nil }

    private struct FeatureToggle {
        let feature: NSObject
        let getter: Selector
        let setter: Selector
    }

    private static var featureCache: [String: FeatureToggle?] = [:]

    private static func feature(named key: String) -> FeatureToggle? {
        if let cached = featureCache[key] { return cached }
        let candidates: [(list: String, get: String, set: String)] = [
            ("_features", "_isEnabledForFeature:", "_setEnabled:forFeature:"),
            ("_experimentalFeatures", "_isEnabledForExperimentalFeature:", "_setEnabled:forExperimentalFeature:"),
            ("_internalDebugFeatures", "_isEnabledForInternalDebugFeature:", "_setEnabled:forInternalDebugFeature:"),
        ]
        for candidate in candidates {
            let listSel = Selector((candidate.list))
            let getSel = Selector((candidate.get))
            let setSel = Selector((candidate.set))
            guard (WKPreferences.self as AnyObject).responds(to: listSel),
                WKPreferences.instancesRespond(to: getSel),
                WKPreferences.instancesRespond(to: setSel),
                let features = (WKPreferences.self as AnyObject).perform(listSel)?.takeUnretainedValue() as? [NSObject],
                let match = features.first(where: { ($0.value(forKey: "key") as? String) == key })
            else { continue }
            let toggle = FeatureToggle(feature: match, getter: getSel, setter: setSel)
            featureCache[key] = toggle
            return toggle
        }
        featureCache[key] = nil
        return nil
    }

    private static func setFeature(_ key: String, enabled: Bool, on preferences: WKPreferences) {
        guard let toggle = feature(named: key) else { return }
        typealias SetFeature = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        let imp = unsafeBitCast(preferences.method(for: toggle.setter), to: SetFeature.self)
        imp(preferences, toggle.setter, enabled, toggle.feature)
    }

    private static func isFeatureEnabled(_ key: String, on preferences: WKPreferences) -> Bool {
        guard let toggle = feature(named: key) else { return false }
        typealias GetFeature = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
        let imp = unsafeBitCast(preferences.method(for: toggle.getter), to: GetFeature.self)
        return imp(preferences, toggle.getter, toggle.feature)
    }

    /// Disables WebKit's 60 fps cap and enables smooth keyboard scrolling so web rendering and scrolling match the display's native refresh rate.
    static func unlockRefreshRate(on preferences: WKPreferences) {
        setFeature("PreferPageRenderingUpdatesNear60FPSEnabled", enabled: false, on: preferences)
        setFeature("EventHandlerDrivenSmoothKeyboardScrollingEnabled", enabled: true, on: preferences)
    }

    static func prefersNear60FPS(on preferences: WKPreferences) -> Bool {
        isFeatureEnabled("PreferPageRenderingUpdatesNear60FPSEnabled", on: preferences)
    }

    /// What all pages have in common, those of extensions included.
    static func plain() -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.setValue(processes, forKey: "processPool")
        let os = ProcessInfo.processInfo.operatingSystemVersion
        c.applicationNameForUserAgent = "Version/\(os.majorVersion).\(os.minorVersion) Safari/605.1.15"
        c.preferences.isElementFullscreenEnabled = true
        c.preferences.setValue(true, forKey: "developerExtrasEnabled")
        unlockRefreshRate(on: c.preferences)
        c.allowsAirPlayForMediaPlayback = true
        // Not in WebKit's public headers on the Mac, so it is only set where it exists.
        if c.preferences.responds(to: Selector(("_setAllowsPictureInPictureMediaPlayback:"))) {
            c.preferences.setValue(true, forKey: "allowsPictureInPictureMediaPlayback")
        }
        // Writing Tools and Genmoji in the text fields of pages and in notes.
        if #available(macOS 15, *) {
            // WebKit declares this one only for apps that need macOS 15. 1 stands for the full set of tools.
            if c.responds(to: Selector(("setWritingToolsBehavior:"))) { c.setValue(1, forKey: "writingToolsBehavior") }
            c.supportsAdaptiveImageGlyph = true
        }
        return c
    }
    static func configuration(core: Core, profile: String) -> WKWebViewConfiguration {
        let c = plain()
        c.websiteDataStore = store(core: core, profile: profile)
        if #available(macOS 15.4, *), !core.isPrivate { c.webExtensionController = Extensions.shared.controller }
        c.userContentController = contentController(core)
        return c
    }

    static func contentController(_ core: Core) -> WKUserContentController {
        let u = WKUserContentController()
        if core.state.settings.blockTrackers, let blocker { u.add(blocker) }
        if !core.isPrivate { u.add(Passwords.shared, contentWorld: .defaultClient, name: "ternLogin") }
        if !Passkeys.isAllowed { u.add(Passkeys.Ear.shared, contentWorld: .defaultClient, name: "ternPasskey") }
        u.add(LinkSummary.shared, contentWorld: .defaultClient, name: "ternLink")
        addScripts(to: u, logins: !core.isPrivate)
        return u
    }
    private static func addScripts(to u: WKUserContentController, logins: Bool) {
        u.addUserScript(arrows)
        Passkeys.add(to: u)
        if LinkSummary.isOn { u.addUserScript(LinkSummary.script) }
        if logins, Core.shared.state.settings.savePasswords, !hasOtherPasswords { u.addUserScript(Passwords.script) }
    }
    /// An extension that manages passwords may ask to be the only one that does.
    private static var hasOtherPasswords: Bool { if #available(macOS 15.4, *) { Extensions.shared.keepsPasswords } else { false } }
    /// Gives pages that are open the scripts they should have now.
    static func renewScripts() { for tab in Core.shared.pool.live.values { applyStyles(to: tab.web, Core.shared.state.styles) } }

    /// ⌘← and ⌘→ go back and forward, unless the page uses them or the user is typing.
    private static let arrows = WKUserScript(
        source: """
            addEventListener('keydown', e => {
              if (!e.metaKey || e.shiftKey || e.altKey || e.ctrlKey || e.defaultPrevented || !['ArrowLeft', 'ArrowRight'].includes(e.key)) return;
              const t = e.composedPath()[0];
              if (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName)) return;
              e.preventDefault();
              e.key === 'ArrowLeft' ? history.back() : history.forward();
            })
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)

    /// Adds the user's CSS as each page starts, and updates pages that are already open.
    static func applyStyles(to web: WKWebView, _ styles: [SiteStyle]) {
        if web.url?.scheme == "about" || web.url.map(Tern.isExtension) == true { return }
        let on = Dictionary(styles.filter(\.on).map { ($0.host, $0.css) }) { a, _ in a }
        guard let data = try? JSONSerialization.data(withJSONObject: on) else { return }
        let script = """
            (() => { const css = \(String(decoding: data, as: UTF8.self))[location.hostname.replace(/^www\\./, '')];
              let e = document.getElementById('tern-site-style');
              if (!css) { if (e) e.remove(); return; }
              if (!e) { e = document.createElement('style'); e.id = 'tern-site-style'; document.documentElement.appendChild(e); }
              e.textContent = css; })()
            """
        let c = web.configuration.userContentController
        c.removeAllUserScripts()
        addScripts(to: c, logins: web.configuration.websiteDataStore.isPersistent)
        if !on.isEmpty { c.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)) }
        if web.url != nil { web.evaluateJavaScript(script, in: nil, in: .defaultClient) { _ in } }
    }

    private static let trackers = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "google-analytics.com", "googletagmanager.com",
        "googletagservices.com", "adnxs.com", "adsrvr.org", "criteo.com", "criteo.net", "taboola.com", "outbrain.com",
        "scorecardresearch.com", "quantserve.com", "hotjar.com", "fullstory.com", "mouseflow.com", "rubiconproject.com",
        "pubmatic.com", "openx.net", "casalemedia.com", "amazon-adsystem.com", "moatads.com", "chartbeat.com",
        "mixpanel.com", "segment.io", "bluekai.com", "demdex.net", "everesttech.net", "krxd.net", "rlcdn.com",
        "bidswitch.net", "smartadserver.com", "3lift.com", "sharethrough.com", "teads.tv", "clarity.ms",
        "adform.net", "adroll.com", "agkn.com", "ads-twitter.com", "analytics.tiktok.com", "bat.bing.com", "bounceexchange.com", "connatix.com",
        "contextweb.com",
        "crazyegg.com", "crwdcntrl.net", "dotomi.com", "doubleverify.com", "exelator.com", "eyeota.net", "flashtalking.com", "gumgum.com", "id5-sync.com",
        "imrworldwide.com", "indexww.com", "inmobi.com", "intentiq.com", "kargo.com", "liadm.com", "lijit.com", "media.net", "mgid.com", "mookie1.com",
        "nr-data.net", "omtrdc.net", "onetag-sys.com", "permutive.com", "pippio.com", "postrelease.com", "primis.tech", "pubmine.com", "revcontent.com",
        "richaudience.com", "rfihub.com", "seedtag.com", "serving-sys.com", "simpli.fi", "sitescout.com", "smaato.net", "snap.licdn.com", "sonobi.com",
        "tapad.com", "tremorhub.com", "undertone.com", "unrulymedia.com", "vidoomy.com", "yieldmo.com", "zedo.com", "zemanta.com",
        "mc.yandex.ru", "an.yandex.ru", "ad.mail.ru", "top-fwz1.mail.ru", "counter.yadro.ru",
    ]

    /// The compiled list is kept on disk under a name made from its contents, so this is quick after the first time.
    static func prepareBlocker() async {
        let name = "trackers-\(trackers.joined().utf8.reduce(UInt64(5381)) { $0 &* 33 &+ UInt64($1) })", store = WKContentRuleListStore.default()
        if let known = try? await store?.contentRuleList(forIdentifier: name) { return blocker = known }
        let rules: [[String: Any]] = trackers.map {
            let host = $0.replacingOccurrences(of: ".", with: "\\.")
            return [
                "trigger": ["url-filter": "^https?://([^/]+\\.)?\(host)[:/]", "load-type": ["third-party"]],
                "action": ["type": "block"],
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rules) else { return }
        blocker = try? await store?
            .compileContentRuleList(forIdentifier: name, encodedContentRuleList: String(decoding: data, as: UTF8.self))
    }

    /// The part of a host that identifies the site, near enough for link handling.
    static func site(_ u: URL) -> String {
        let parts = (u.host ?? "").lowercased().split(separator: ".")
        guard parts.count > 2 else { return parts.joined(separator: ".") }
        let twoPart = parts.last!.count == 2 && parts[parts.count - 2].count <= 3
        return parts.suffix(twoPart ? 3 : 2).joined(separator: ".")
    }

    static func openElsewhere(_ url: URL, from window: NSWindow?) {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return }
        let a = NSAlert()
        a.messageText = "Open this link in \(app.deletingPathExtension().lastPathComponent)?"
        a.informativeText = String(url.absoluteString.prefix(200))
        a.addButton(withTitle: "Open")
        a.addButton(withTitle: "Cancel")
        Task { if await a.show(on: window) == .alertFirstButtonReturn { NSWorkspace.shared.open(url) } }
    }
}
