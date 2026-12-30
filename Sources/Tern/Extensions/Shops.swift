import Foundation
import TernCore

/// Talks to the stores for extensions. They are asked without cookies, so they do not learn who asks.
enum Shops {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        (c.timeoutIntervalForRequest, c.httpShouldSetCookies) = (30, false)
        return URLSession(configuration: c)
    }()
    /// The self-test has a store of its own.
    static let standIn = Core.isTrial ? ProcessInfo.processInfo.environment["TERN_SHOP"] : nil

    /// What the stores have on offer. Those that take a list are asked once for all.
    static func offers(for listings: [ExtensionShop.Listing]) async throws -> [ExtensionShop.Listing: ExtensionShop.Offer] {
        var found: [ExtensionShop.Listing: ExtensionShop.Offer] = [:]
        for shop in ExtensionShop.allCases {
            let own = listings.filter { $0.shop == shop }, size = shop == .firefox ? 1 : 30
            for part in stride(from: 0, to: own.count, by: size).map({ Array(own[$0..<min($0 + size, own.count)]) }) {
                guard let question = ExtensionShop.question(part, base: standIn) else { continue }
                let (data, answer) = try await session.data(from: question)
                guard (answer as? HTTPURLResponse)?.statusCode == 200 else {
                    if (answer as? HTTPURLResponse)?.statusCode == 404 { continue }
                    throw Oops("\(shop.title) did not answer. Try again in a while.")
                }
                let offers = shop.offers(in: data)
                for l in part { found[l] = shop == .firefox ? offers.values.first : offers[l.id] }
            }
        }
        return found
    }

    /// Fetches a package and checks that it is the one the store described.
    static func fetch(_ offer: ExtensionShop.Offer) async throws -> URL {
        // Edge's packages come over a plain connection. Their checksum does not, so nobody on the way can change one.
        guard offer.package.scheme == "https" || offer.sha256 != nil else { throw Oops("The store named an address that is not safe.") }
        let (file, answer) = try await session.download(from: offer.package)
        guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw Oops("The store did not hand out the extension. Try again in a while.") }
        if let hash = offer.sha256, try !ExtensionPackage.hasHash(file, hash) {
            try? FileManager.default.removeItem(at: file)
            throw ExtensionPackage.Damaged()
        }
        return file
    }
}

/// Extensions that other browsers on this Mac have. Tern gets its own copies of them from their store.
@available(macOS 15.4, *)
enum OtherBrowsers {
    struct Found: Identifiable, Hashable {
        var listing: ExtensionShop.Listing
        var name: String
        var icon: URL?
        var browsers: [String]
        var id: String { listing.id }
    }
    nonisolated static let places = [
        ("Arc", "Arc/User Data"), ("Dia", "Dia/User Data"), ("Chrome", "Google/Chrome"), ("Brave", "BraveSoftware/Brave-Browser"), ("Edge", "Microsoft Edge"),
        ("Vivaldi", "Vivaldi"), ("Chromium", "Chromium"),
    ].map { (name: $0.0, folder: URL.applicationSupportDirectory.appending(path: $0.1)) }

    @concurrent static func extensions(in places: [(name: String, folder: URL)] = places) async -> [Found] {
        let files = FileManager.default
        func inside(_ folder: URL) -> [URL] { (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] }
        var found: [String: Found] = [:]
        for (browser, folder) in places {
            for one in inside(folder).flatMap({ inside($0.appending(path: "Extensions")) }) where CRX.isID(one.lastPathComponent) {
                let id = one.lastPathComponent
                if let known = found[id] {
                    if !known.browsers.contains(browser) { found[id]?.browsers.append(browser) }
                    continue
                }
                // Those without an address for updates are parts of the browser itself.
                guard let version = inside(one).max(by: { $0.lastPathComponent < $1.lastPathComponent }), let manifest = try? ExtensionManifest(in: version),
                    let source = manifest.json.update_url.string, !manifest.isTheme, manifest.json.app.isNull, !hidden.contains(id)
                else { continue }
                let shop: ExtensionShop = source.contains("edge.microsoft.com") ? .edge : .chrome
                let icon = manifest.json.icons.object?.max { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }?.value.string
                found[id] = Found(listing: .init(shop, id), name: manifest.name, icon: icon.map { version.appending(path: $0) }, browsers: [browser])
            }
        }
        return found.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    /// Chrome brings these along by itself: Docs Offline and the payments of its store.
    nonisolated private static let hidden: Set = ["ghbmnnjooekpmoecnnnilnnbdlolhkhi", "nmmhkkegccagdldgiimedpiccmgmieda"]
}
