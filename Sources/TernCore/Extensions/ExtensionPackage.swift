import CryptoKit
import Foundation

/// Unpacks extensions and makes those written for Chrome and Firefox at home in WebKit.
package enum ExtensionPackage {
    package struct Damaged: LocalizedError {
        package let errorDescription: String? = "The file is damaged, or it is not an extension."
        package init() {}
    }

    /// Unpacks a CRX, XPI or ZIP, or copies a folder. Gives the ID if a signature vouches for it.
    package static func unpack(_ file: URL, into folder: URL) async throws -> String? {
        let files = FileManager.default
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: file.path, isDirectory: &isFolder) else { throw Damaged() }
        if isFolder.boolValue {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            for part in try files.contentsOfDirectory(at: file, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            where part.lastPathComponent != "node_modules" {
                try files.copyItem(at: part, to: folder.appending(path: part.lastPathComponent))
            }
            try keepInside(folder)
            return nil
        }
        var archive = file, id: String?
        let start = try FileHandle(forReadingFrom: file).read(upToCount: 4)
        if start == Data("Cr24".utf8) {
            let package = try CRX(Data(contentsOf: file))
            id = package.id
            archive = folder.deletingLastPathComponent().appending(path: UUID().uuidString + ".zip")
            try package.archive.write(to: archive)
        }
        defer { if archive != file { try? files.removeItem(at: archive) } }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let done = try await Child.run(URL(filePath: "/usr/bin/ditto"), ["-x", "-k", archive.path, folder.path])
        guard done.code == 0 else { throw Damaged() }
        try keepInside(folder)
        // People often zip the folder instead of what is in it.
        if !files.fileExists(atPath: folder.appending(path: "manifest.json").path) {
            let inside = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter {
                !["__MACOSX", ".DS_Store"].contains($0.lastPathComponent)
            }
            if inside.count == 1, files.fileExists(atPath: inside[0].appending(path: "manifest.json").path) {
                for part in try files.contentsOfDirectory(at: inside[0], includingPropertiesForKeys: nil) {
                    try files.moveItem(at: part, to: folder.appending(path: part.lastPathComponent))
                }
            }
        }
        return id
    }

    /// Links could lead out of the folder, so none may stay.
    private static func keepInside(_ folder: URL) throws {
        for case let file as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey]) ?? .init()
        where try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
            try FileManager.default.removeItem(at: file)
        }
    }

    package static func hasHash(_ file: URL, _ sha256: String) throws -> Bool {
        try SHA256.hash(data: Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined() == sha256.lowercased()
    }

    // MARK: Making it at home

    /// The command that wakes a sleeping extension when Tern has something to tell it.
    package static let wake = "tern-wake"

    /// The manifest as its maker wrote it.
    static let original = "tern/original.json"

    private static func script(_ bridge: String, for manifest: ExtensionManifest) -> String {
        let about: JSON = [
            "permissions": .array(manifest.permissions.sorted().map(JSON.string)), "optional": .array(manifest.optionalPermissions.sorted().map(JSON.string)),
            "background": manifest.background.map(JSON.string) ?? .null, "keyword": manifest.keyword.map(JSON.string) ?? .null, "wake": .string(wake),
        ]
        return bridge + "(\(about));\n"
    }

    /// Gives an extension that was added earlier the bridge of this version of Tern.
    package static func refresh(_ folder: URL, bridge: String) throws {
        let file = folder.appending(path: "tern/bridge.js"), new = try script(bridge, for: ExtensionManifest(in: folder))
        if try String(contentsOf: file, encoding: .utf8) != new { try new.write(to: file, atomically: true, encoding: .utf8) }
    }

    /// Puts Tern's bridge in front of everything the extension runs by itself: its background and its own pages. The bridge
    /// adds the features Chrome has and WebKit does not. What runs inside websites stays as it is.
    package static func adapt(_ folder: URL, bridge: String) throws {
        let files = FileManager.default
        try? files.removeItem(at: folder.appending(path: "tern"))
        let manifest = try ExtensionManifest(in: folder)
        var json = manifest.json
        try files.createDirectory(at: folder.appending(path: "tern"), withIntermediateDirectories: true)
        try json.encoded.write(to: folder.appending(path: original), options: .atomic)
        try script(bridge, for: manifest).write(to: folder.appending(path: "tern/bridge.js"), atomically: true, encoding: .utf8)

        // The bridge talks to Tern the way extensions talk to apps.
        var asked = json.permissions.array ?? []
        if !asked.contains("nativeMessaging") { asked.append("nativeMessaging") }
        if manifest.permissions.contains("userScripts"), !asked.contains("scripting") { asked.append("scripting") }
        json.permissions = .array(asked)
        json.commands[wake] = ["description": "Tern"]
        // WebKit reports a missing description as a mistake.
        if json["description"].string?.isEmpty != false { json["description"] = json.name }

        if let worker = json.background.service_worker.string {
            let file = folder.appending(path: worker), isModule = json.background.type.string == "module"
            let first = isModule ? "import \"/tern/bridge.js\";\n" : "importScripts(\"/tern/bridge.js\");\n"
            if inside(file, folder), var script = try? String(contentsOf: file, encoding: .utf8) {
                // Strict mode only counts on the first line.
                if !isModule, script.wholeMatch(of: /\s*["']use strict["'][\s\S]*/) != nil {
                    script = "\"use strict\";" + first + script
                } else {
                    script = first + script
                }
                try script.write(to: file, atomically: true, encoding: .utf8)
            }
            // Those that name both leave the choice to the browser. One is enough.
            json.background.scripts = .null
        } else if let scripts = json.background.scripts.array {
            json.background.scripts = .array(["tern/bridge.js"] + scripts)
        }

        // Sites that an extension talks to look for it where Chrome has it.
        if let sites = json.externally_connectable.matches.array, !sites.isEmpty {
            try "if (globalThis.browser?.runtime && !globalThis.chrome?.runtime) globalThis.chrome = { ...globalThis.chrome, runtime: browser.runtime };\n"
                .write(to: folder.appending(path: "tern/site.js"), atomically: true, encoding: .utf8)
            let script: JSON = ["matches": .array(sites), "js": ["tern/site.js"], "run_at": "document_start", "world": "MAIN", "all_frames": true]
            json.content_scripts = .array((json.content_scripts.array ?? []) + [script])
        }
        try json.encoded.write(to: folder.appending(path: "manifest.json"), options: .atomic)

        for case let page as URL in files.enumerator(at: folder, includingPropertiesForKeys: nil) ?? .init()
        where ["html", "htm"].contains(page.pathExtension.lowercased()) {
            // As single bytes, whatever the page's own encoding is.
            guard let data = try? Data(contentsOf: page), let text = String(data: data, encoding: .isoLatin1) else { continue }
            let marks = [#"(?i)<head(?:\s[^>]*)?>"#, #"(?i)<html(?:\s[^>]*)?>"#, #"(?i)<!doctype[^>]*>"#]
            let at = marks.lazy.compactMap { text.range(of: $0, options: .regularExpression)?.upperBound }.first
            var changed = text
            changed.insert(contentsOf: "<script src=\"/tern/bridge.js\"></script>", at: at ?? text.startIndex)
            try changed.data(using: .isoLatin1)?.write(to: page)
        }
    }
    private static func inside(_ file: URL, _ folder: URL) -> Bool { file.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") }
}
