import AppKit
import CryptoKit
import Observation
import WebKit

/// Site icons, kept by host. `www.` makes no difference.
@MainActor @Observable final class Icons {
    static let shared = Icons()
    private var images: [String: NSImage] = [:]
    @ObservationIgnored private var tried: Set<String> = []
    private let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Tern/Icons")
    private let session = URLSession(configuration: .ephemeral)

    func image(_ url: URL?) -> NSImage? {
        guard let host = Self.host(url) else { return nil }
        if let i = images[host] { return i }
        if tried.insert(host).inserted, let i = (NSImage(contentsOf: file(host)) ?? NSImage(contentsOf: file("www." + host))).map({ Self.shrink($0).0 }) {
            DispatchQueue.main.async { self.images[host] = i }
            return i
        }
        return nil
    }

    private static func host(_ url: URL?) -> String? { url?.host?.lowercased().replacingOccurrences(of: "www.", with: "", options: .anchored) }

    /// Gets the icon of a site that was never opened, such as one searched from the command bar. It is asked once, without cookies, and kept.
    @ObservationIgnored private var asked: Set<String> = []
    func fetch(_ home: URL?) async {
        guard let home, let host = Self.host(home), image(home) == nil, asked.insert(host).inserted,
            let root = URL(string: "/", relativeTo: home)?.absoluteURL
        else { return }
        let plain = await load(root.appendingPathComponent("favicon.ico"))
        if let plain, Self.pixels(plain) >= 32 { return keep(plain, host) }
        // The page may name a sharper one.
        if let (data, _) = try? await session.data(from: root), data.count < 4_000_000,
            let link = Self.link(in: String(decoding: data, as: UTF8.self), of: root), let sharp = await load(link)
        {
            return keep(sharp, host)
        }
        if let plain { keep(plain, host) }
    }
    private static func pixels(_ i: NSImage) -> Int { i.representations.map(\.pixelsWide).max() ?? 0 }
    /// The largest icon a page's source names, up to what is of use here.
    static func link(in page: String, of root: URL) -> URL? {
        let found = page.matches(of: /<link\b[^>]*>/.ignoresCase()).compactMap { m -> (Int, String)? in
            let tag = String(m.0)
            func value(_ name: String) -> String? {
                (try? Regex("\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))").ignoresCase()).flatMap { tag.firstMatch(of: $0) }.flatMap { m in
                    (1...3).compactMap { m.output[$0].substring.map(String.init) }.first
                }
            }
            guard let rel = value("rel")?.lowercased(), rel.split(separator: " ").contains(where: { $0 == "icon" || $0 == "apple-touch-icon" }),
                let href = value("href"), !href.isEmpty
            else { return nil }
            return (
                min(value("sizes").flatMap { Int($0.prefix { $0 != "x" }) } ?? (rel.contains("apple") ? 120 : 16), 180),
                href.replacingOccurrences(of: "&amp;", with: "&")
            )
        }
        return found.max { $0.0 < $1.0 }.flatMap { URL(string: $0.1, relativeTo: root)?.absoluteURL }
    }
    private func load(_ u: URL) async -> NSImage? {
        guard ["http", "https"].contains(u.scheme ?? ""), let (data, answer) = try? await session.data(from: u),
            (answer as? HTTPURLResponse)?.statusCode ?? 200 < 300,
            data.count < 2_000_000, let i = NSImage(data: data), i.isValid
        else { return nil }
        return i
    }
    private func keep(_ image: NSImage, _ host: String, onDisk: Bool = true) {
        let (small, png) = Self.shrink(image)
        images[host] = small
        guard onDisk, let png else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? png.write(to: file(host))
    }

    /// Sites offer icons of any size. The sidebar needs 32 points at most.
    private static func shrink(_ i: NSImage) -> (NSImage, Data?) {
        let n = 64
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let g = NSGraphicsContext(bitmapImageRep: rep)
        else { return (i, nil) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = g
        g.imageInterpolation = .high
        let k = CGFloat(n) / max(i.size.width, i.size.height, 1), w = i.size.width * k, h = i.size.height * k
        i.draw(in: NSRect(x: (CGFloat(n) - w) / 2, y: (CGFloat(n) - h) / 2, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        rep.size = NSSize(width: 32, height: 32)
        let small = NSImage(size: rep.size)
        small.addRepresentation(rep)
        return (small, rep.representation(using: .png, properties: [:]))
    }

    private func file(_ host: String) -> URL { folder.appendingPathComponent(host.replacingOccurrences(of: "/", with: "_") + ".png") }

    func find(in web: WKWebView, isPrivate: Bool) {
        guard let page = web.url, let host = Self.host(page), images[host] == nil else { return }
        let script = """
            (() => { const l = [...document.querySelectorAll('link[rel~="icon"],link[rel="apple-touch-icon"]')];
              const size = e => Math.min(parseInt((e.getAttribute('sizes') || '').split('x')[0]) || (e.rel.includes('apple') ? 120 : 16), 180);
              l.sort((a, b) => size(b) - size(a)); return l.length ? l[0].href : null; })()
            """
        Task {
            let found = (try? await web.evaluateJavaScript(script)) as? String
            for u in [found.flatMap { URL(string: $0) }, URL(string: "/favicon.ico", relativeTo: page)?.absoluteURL].compactMap({ $0 }) {
                if let image = await load(u) { return keep(image, host, onDisk: !isPrivate) }
            }
        }
    }
}
