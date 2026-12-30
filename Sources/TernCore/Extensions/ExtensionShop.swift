import Foundation

/// The places extensions come from.
package enum ExtensionShop: String, Codable, CaseIterable, Sendable {
    case chrome, edge, firefox

    package var title: String {
        switch self {
        case .chrome: "Chrome Web Store"
        case .edge: "Edge Add-ons"
        case .firefox: "Firefox Add-ons"
        }
    }
    package var home: URL {
        switch self {
        case .chrome: URL(string: "https://chromewebstore.google.com/category/extensions")!
        case .edge: URL(string: "https://microsoftedge.microsoft.com/addons/Microsoft-Edge-Extensions-Home")!
        case .firefox: URL(string: "https://addons.mozilla.org/firefox/extensions/")!
        }
    }

    /// An extension as its shop knows it: an ID, or the short name in its address at Mozilla's.
    package struct Listing: Codable, Hashable, Sendable {
        package var shop: ExtensionShop
        package var id: String
        package init(_ shop: ExtensionShop, _ id: String) { (self.shop, self.id) = (shop, id) }

        /// The extension a shop's page is about.
        package init?(page: URL) {
            let parts = page.pathComponents.filter { $0 != "/" }
            switch page.host() {
            case "chromewebstore.google.com", "chrome.google.com":
                guard parts.contains("detail"), let id = parts.last(where: CRX.isID) else { return nil }
                self.init(.chrome, id)
            case "microsoftedge.microsoft.com":
                guard parts.contains("detail"), let id = parts.last(where: CRX.isID) else { return nil }
                self.init(.edge, id)
            case "addons.mozilla.org":
                guard let at = parts.firstIndex(of: "addon"), parts.indices.contains(at + 1) else { return nil }
                self.init(.firefox, parts[at + 1])
            default: return nil
            }
        }
        package var page: URL {
            switch shop {
            case .chrome: URL(string: "https://chromewebstore.google.com/detail/\(id)")!
            case .edge: URL(string: "https://microsoftedge.microsoft.com/addons/detail/\(id)")!
            case .firefox: URL(string: "https://addons.mozilla.org/firefox/addon/\(id)/")!
            }
        }
    }

    /// The version a shop has on offer.
    package struct Offer: Hashable, Sendable {
        package var version: String
        package var package: URL
        package var sha256: String?
        package init(version: String, package: URL, sha256: String?) { (self.version, self.package, self.sha256) = (version, package, sha256) }
    }

    /// Where to ask for the newest version of some extensions. Google's and Microsoft's answer for many at once.
    package static func question(_ listings: [Listing], base: String? = nil) -> URL? {
        guard let first = listings.first, listings.allSatisfy({ $0.shop == first.shop }) else { return nil }
        switch first.shop {
        case .chrome, .edge:
            let door =
                base.map { $0 + "/crx" }
                ?? (first.shop == .chrome ? "https://clients2.google.com/service/update2/crx" : "https://edge.microsoft.com/extensionwebstorebase/v1/crx")
            // The shops hold back what needs a newer Chrome than the one that asks. What Tern lacks shows when it runs.
            let ask = listings.map { "&x=id%3D\($0.id)%26v%3D0%26uc" }.joined()
            return URL(string: "\(door)?response=updatecheck&prodversion=999.0.0.0&acceptformat=crx3\(ask)")
        case .firefox:
            guard listings.count == 1, let id = first.id.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed) else { return nil }
            return URL(string: "\(base ?? "https://addons.mozilla.org")/api/v5/addons/addon/\(id)/?app=firefox")
        }
    }

    /// Reads a shop's answer, by extension.
    package func offers(in answer: Data) -> [String: Offer] {
        switch self {
        case .chrome, .edge:
            let reader = UpdateAnswer(), parser = XMLParser(data: answer)
            parser.delegate = reader
            parser.parse()
            return reader.offers
        case .firefox:
            guard let json = try? JSON(parsing: answer), let version = json.current_version.version.string, let slug = json.slug.string,
                let address = json.current_version.file.url.string, let url = URL(string: address)
            else { return [:] }
            let hash = json.current_version.file["hash"].string.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
            return [slug: Offer(version: version, package: url, sha256: hash)]
        }
    }

    private final class UpdateAnswer: NSObject, XMLParserDelegate {
        var offers: [String: Offer] = [:]
        private var id: String?
        func parser(_ p: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            if name == "app" { id = attributes["appid"] }
            guard name == "updatecheck", attributes["status"] == "ok", let id, let version = attributes["version"],
                let url = attributes["codebase"].flatMap(URL.init(string:))
            else { return }
            offers[id] = Offer(version: version, package: url, sha256: attributes["hash_sha256"]?.lowercased())
        }
    }

    /// Whether one version is newer than another, number by number.
    package static func isNewer(_ a: String, than b: String) -> Bool {
        let a = a.split(separator: ".").map { Int($0) ?? 0 }, b = b.split(separator: ".").map { Int($0) ?? 0 }
        for n in 0..<max(a.count, b.count) {
            let x = n < a.count ? a[n] : 0, y = n < b.count ? b[n] : 0
            if x != y { return x > y }
        }
        return false
    }
}
