import Network
import TernCore
import WebKit

/// Sends the browser's traffic through another server when an extension asks for it. The one that asked last decides.
final class Proxies {
    static let shared = Proxies()
    private var asked: [(id: String, value: JSON, routes: [ProxyConfiguration])] = []
    var routes: [ProxyConfiguration] { asked.last?.routes ?? [] }

    func state(for id: String) -> JSON {
        guard let last = asked.last else { return ["value": ["mode": "system"], "levelOfControl": "controllable_by_this_extension"] }
        return ["value": last.value, "levelOfControl": .string(last.id == id ? "controlled_by_this_extension" : "controlled_by_other_extensions")]
    }
    func set(_ value: JSON, for id: String) throws {
        let new = try Self.read(value)
        asked.removeAll { $0.id == id }
        asked.append((id, value, new))
        apply()
    }
    func clear(_ id: String) {
        guard asked.contains(where: { $0.id == id }) else { return }
        asked.removeAll { $0.id == id }
        apply()
    }
    private func apply() { for store in Engine.allStores { store.proxyConfigurations = routes } }

    static func read(_ value: JSON) throws -> [ProxyConfiguration] {
        switch value.mode.string {
        case "system", "direct", nil: return []
        case "fixed_servers":
            let rules = value.rules, server = [rules.singleProxy, rules.proxyForHttps, rules.fallbackProxy, rules.proxyForHttp].first { !$0.isNull } ?? .null
            let scheme = server.scheme.string ?? "http", number = server.port.int ?? ["https": 443, "socks5": 1080, "socks4": 1080][scheme] ?? 80
            guard let host = server.host.string, !host.isEmpty, let port = NWEndpoint.Port(rawValue: UInt16(clamping: number)) else {
                throw Oops("Invalid proxy settings.")
            }
            let endpoint = NWEndpoint.hostPort(host: .init(host), port: port)
            var route: ProxyConfiguration
            switch scheme {
            case "socks5": route = ProxyConfiguration(socksv5Proxy: endpoint)
            case "http": route = ProxyConfiguration(httpCONNECTProxy: endpoint)
            case "https": route = ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: .init())
            default: throw Oops("Tern cannot use \(scheme) proxies.")
            }
            route.excludedDomains = (rules.bypassList.array ?? []).compactMap(\.string).map {
                $0.replacing("*.", with: "").replacing("<local>", with: "localhost")
            }
            return [route]
        // Such a script decides for every address anew, for which WebKit has no door.
        default: throw Oops("Tern cannot use proxy scripts. Name a server instead.")
        }
    }
}
