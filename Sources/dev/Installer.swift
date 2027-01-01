import AppKit
import CryptoKit
import Foundation
import TernCore

/// Builds, signs, installs, uninstalls and diagnoses Tern on this Mac.
enum Installer {
    private static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    /// Builds `Tern.app`, signs it with a local Apple certificate when available so macOS preserves
    /// permissions and Keychain access across rebuilds, and installs it atomically into `/Applications`.
    static func install(open: Bool, adHoc: Bool, destination: URL?) async throws {
        var config = try Configuration()
        if !adHoc, config.signer == nil {
            config.signer = await detectLocalIdentity()
        }
        let targetDir = try resolveDestination(destination)
        let targetApp = targetDir.appending(path: "Tern.app")

        print("Signing: \(config.signer ?? "ad-hoc (local only)")")
        let built = try await AppBundle(config).build()
        try await Shell.text(["codesign", "--verify", "--deep", "--strict", built.path])

        await quitRunning(bundleID: config.id)

        let files = FileManager.default
        let oldIconHash = try? sha256(of: targetApp.appending(path: "Contents/Resources/Tern.icns"))
        let newIconHash = try? sha256(of: built.appending(path: "Contents/Resources/Tern.icns"))
        let iconChanged = oldIconHash != newIconHash

        let staging = targetDir.appending(path: ".Tern-install-\(getpid()).app")
        try? files.removeItem(at: staging)
        try await Shell.text(["ditto", built.path, staging.path])
        stripQuarantine(at: staging)

        if files.fileExists(atPath: targetApp.path) {
            if renamex_np(staging.path, targetApp.path, UInt32(RENAME_SWAP)) == 0 {
                try? files.removeItem(at: staging)
            } else {
                _ = try files.replaceItemAt(targetApp, withItemAt: staging)
            }
        } else {
            try files.moveItem(at: staging, to: targetApp)
        }

        // Bump bundle mtime and notify LaunchServices + IconServices so Finder and Dock show the latest icon immediately.
        try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: targetApp.path)
        NSWorkspace.shared.noteFileSystemChanged(targetApp.path)
        _ = try? await Shell.text([lsregister, "-f", "-R", "-trusted", targetApp.path])
        if iconChanged {
            _ = try? await Shell.text(["killall", "iconservicesagent"])
            _ = try? await Shell.text(["killall", "Dock"])
        }
        print("Installed \(targetApp.path)")

        if open {
            try await Shell.run(["/usr/bin/open", targetApp.path])
        }
    }

    static func uninstall(destination: URL?) async throws {
        let config = try Configuration()
        await quitRunning(bundleID: config.id)

        let candidates: [URL] =
            if let destination {
                [destination.appending(path: "Tern.app")]
            } else {
                [
                    URL(filePath: "/Applications/Tern.app"),
                    FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications/Tern.app"),
                ]
            }
        var removed = 0
        for app in candidates where FileManager.default.fileExists(atPath: app.path) {
            _ = try? await Shell.text([lsregister, "-u", app.path])
            try FileManager.default.removeItem(at: app)
            print("Removed \(app.path)")
            removed += 1
        }
        if removed == 0 { print("Tern.app is not installed.") }
    }

    /// Builds a drag-and-drop DMG locally without needing a release update key.
    static func dmg(version: String?, adHoc: Bool) async throws {
        var config = try Configuration()
        if !adHoc, config.signer == nil { config.signer = await detectLocalIdentity() }
        if let version { config.version = version }
        let dist = URL(filePath: variable("TERN_DIST") ?? "dist")
        try FileManager.default.createDirectory(at: dist, withIntermediateDirectories: true)
        let app = try await AppBundle(config).build()
        let plistVersion = try? await Shell.text(["plutil", "-extract", "CFBundleShortVersionString", "raw", app.appending(path: "Contents/Info.plist").path])
        let ver = config.version ?? plistVersion ?? "dev"
        let image = dist.appending(path: "Tern-\(ver).dmg")
        try? FileManager.default.removeItem(at: image)
        try await Publication(config).press(app, image, nil)
        let digest = try sha256(of: image)
        print("Built \(image.relativePath)")
        print("SHA-256: \(digest)")
    }

    /// Checks toolchain, signing identities, installed app, iCloud Drive, and Safari access.
    static func doctor() async throws {
        let config = try Configuration()
        let files = FileManager.default
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let xcode = (try? await Shell.text(["xcodebuild", "-version"]))?.replacingOccurrences(of: "\n", with: " · ") ?? "missing"
        let swift = (try? await Shell.text(["swift", "--version"]))?.split(separator: "\n").first.map(String.init) ?? "missing"
        let identity = await detectLocalIdentity()
        let installed = [URL(filePath: "/Applications/Tern.app"), files.homeDirectoryForCurrentUser.appending(path: "Applications/Tern.app")].first {
            files.fileExists(atPath: $0.path)
        }
        let cloudDocs = URL.libraryDirectory.appending(path: "Mobile Documents/com~apple~CloudDocs")
        var isDir: ObjCBool = false
        let hasICloudDrive = files.fileExists(atPath: cloudDocs.path, isDirectory: &isDir) && isDir.boolValue
        let hasSafariHistory = files.isReadableFile(atPath: URL.libraryDirectory.appending(path: "Safari/History.db").path)
        let hasSafariBookmarks = files.isReadableFile(atPath: URL.libraryDirectory.appending(path: "Safari/Bookmarks.plist").path)

        print("Tern Environment Check")
        print("  macOS:            \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) (\(config.architectures.joined(separator: ", ")))")
        print("  Xcode:            \(xcode)")
        print("  Swift:            \(swift)")
        print("  Bundle ID:        \(config.id)")
        print("  Repository:       \(config.repository.isEmpty ? "(unset)" : config.repository)")
        print("  Update key:       \(config.publicKey.isEmpty ? "not configured (run: swift run dev new-key <file>)" : "configured")")
        print("  Signing identity: \(identity ?? "none found (will use ad-hoc signing)")")
        if let installed {
            let ver =
                (try? await Shell.text(["plutil", "-extract", "CFBundleShortVersionString", "raw", installed.appending(path: "Contents/Info.plist").path]))
                ?? "?"
            let valid = (try? await Shell.text(["codesign", "--verify", "--deep", "--strict", installed.path])) != nil
            print("  Installed app:    \(installed.path) (v\(ver), signature \(valid ? "valid" : "invalid"))")
        } else {
            print("  Installed app:    not installed (run: swift run dev install --open)")
        }
        print("  iCloud Drive:     \(hasICloudDrive ? "available (\(cloudDocs.appending(path: "Tern").path))" : "unavailable")")
        print("  Safari history:   \(hasSafariHistory ? "readable" : "restricted (grant Full Disk Access to Tern for Safari sync)")")
        print("  Safari bookmarks: \(hasSafariBookmarks ? "readable" : "unavailable")")
    }

    /// Finds the best local signing identity (prefers Developer ID Application, then Apple Development).
    static func detectLocalIdentity() async -> String? {
        guard let output = try? await Shell.text(["security", "find-identity", "-v", "-p", "codesigning"]) else { return nil }
        if let match = output.firstMatch(of: /"(Developer ID Application:[^"]+)"/) { return String(match.1) }
        if let match = output.firstMatch(of: /"(Apple Development:[^"]+)"/) { return String(match.1) }
        return nil
    }

    static func sha256(of file: URL) throws -> String {
        var hasher = SHA256()
        let handle = try FileHandle(forReadingFrom: file)
        while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: 1 << 20) }), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func resolveDestination(_ explicit: URL?) throws -> URL {
        let files = FileManager.default
        if let explicit {
            try files.createDirectory(at: explicit, withIntermediateDirectories: true)
            return explicit
        }
        let system = URL(filePath: "/Applications")
        if files.isWritableFile(atPath: system.path) { return system }
        let user = files.homeDirectoryForCurrentUser.appending(path: "Applications")
        try files.createDirectory(at: user, withIntermediateDirectories: true)
        return user
    }

    private static func quitRunning(bundleID: String) async {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        guard !running.isEmpty else { return }
        for app in running { app.terminate() }
        for _ in 0..<40 {
            if running.allSatisfy(\.isTerminated) { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        for app in running where !app.isTerminated { app.forceTerminate() }
    }

    private static func stripQuarantine(at app: URL) {
        let all = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL)?.path } ?? []
        for path in all + [app.path] { removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW) }
    }
}
