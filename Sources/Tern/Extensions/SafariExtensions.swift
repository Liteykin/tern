import AppKit
import TernCore
import WebKit

/// Extensions for Safari come inside apps. Tern runs those that are written the way Chrome's and Firefox's are.
@available(macOS 15.4, *)
enum SafariExtensions {
    struct Found: Identifiable, Hashable {
        /// The extension inside its app.
        var bundle: URL
        var id: String
        var name: String
        var app: String
    }
    /// Looks through the apps on this Mac.
    @concurrent static func all(in folders: [URL] = [URL(filePath: "/Applications"), .homeDirectory.appending(path: "Applications")]) async -> [Found] {
        let files = FileManager.default
        func inside(_ folder: URL) -> [URL] { (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] }
        let top = folders.flatMap(inside),
            apps =
                top.filter { $0.pathExtension == "app" }
                + top.filter { $0.hasDirectoryPath && $0.pathExtension.isEmpty }.flatMap(inside).filter { $0.pathExtension == "app" }
        return apps.flatMap { app in
            inside(app.appending(path: "Contents/PlugIns")).compactMap { plugin -> Found? in
                guard plugin.pathExtension == "appex", let b = Bundle(url: plugin), let kind = b.object(forInfoDictionaryKey: "NSExtension") as? [String: Any],
                    kind["NSExtensionPointIdentifier"] as? String == "com.apple.Safari.web-extension", let id = b.bundleIdentifier
                else { return nil }
                let name = (try? ExtensionManifest(in: b.resourceURL ?? plugin).name) ?? b.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? id
                return Found(bundle: plugin, id: id.lowercased(), name: name, app: app.deletingPathExtension().lastPathComponent)
            }
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

@available(macOS 15.4, *)
extension Extensions {
    /// Adds an extension from an app. It stays there, and the app keeps it up to date.
    @discardableResult func add(_ s: SafariExtensions.Found, in window: NSWindow? = nil) async throws -> AddOn? {
        guard let bundle = Bundle(url: s.bundle), let inside = bundle.resourceURL else { throw ExtensionManifest.Unreadable() }
        let manifest = try ExtensionManifest(in: inside)
        guard await welcomes(manifest, note: "\n\nIt belongs to the app \(s.app). What it does through that app only works in Safari.", in: window) else {
            return nil
        }
        return try await adopt(
            AddOn.Record(id: s.id, app: s.bundle.path, name: s.name, version: manifest.version, isPinned: manifest.hasButton, isVouched: true))
    }
}
