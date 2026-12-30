import AppKit
import CryptoKit
import SwiftUI
import TernCore

/// Keeps Tern up to date. Each release comes with a short description, signed with a key only its maintainers hold and matched against
/// the one built into this copy, so nobody along the way can slip in another app. A new version is checked, waits beside the app, and takes its place when Tern quits.
@MainActor @Observable final class Updates {
    static let shared = Updates()

    enum Problem: LocalizedError {
        case damaged, other, place, answer
        var errorDescription: String? {
            switch self {
            case .damaged: "The download was damaged. Tern will try again later."
            case .other: "The download is not a newer copy of this app, so it was left alone."
            case .place: "Tern cannot replace itself where it is now. Move it to the Applications folder and open it from there."
            case .answer: "Could not reach the update server."
            }
        }
    }
    enum Stage: Equatable {
        case none, busy
        case ready(Release)
    }

    private(set) var stage = Stage.none
    @ObservationIgnored private var waiting: URL?
    @ObservationIgnored private var schedule: NSBackgroundActivityScheduler?
    @ObservationIgnored private var restarts = false
    private let app = Bundle.main.bundleURL
    private let feed = (Bundle.main.object(forInfoDictionaryKey: "TernUpdateFeed") as? String).flatMap(URL.init(string:))
    private let key = (Bundle.main.object(forInfoDictionaryKey: "TernUpdateKey") as? String).flatMap { Data(base64Encoded: $0) }.flatMap {
        try? Curve25519.Signing.PublicKey(rawRepresentation: $0)
    }
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// Copies built from source have no address to ask.
    var isOffered: Bool { feed != nil && key != nil }
    var isRestarting: Bool { restarts }

    // MARK: Asking

    /// Looks once a day, at a moment that suits the Mac.
    func follow(_ on: Bool) {
        guard on, isOffered else {
            schedule?.invalidate()
            schedule = nil
            return
        }
        guard schedule == nil else { return }
        let day = 86_400.0, last = Core.defaults.double(forKey: "updateCheck")
        let s = NSBackgroundActivityScheduler(identifier: (Bundle.main.bundleIdentifier ?? "Tern") + ".updates")
        s.interval = min(day, max(60, last + day - Date().timeIntervalSince1970))
        s.tolerance = s.interval / 4
        s.qualityOfService = .utility
        s.schedule { done in
            Task { @MainActor in
                _ = try? await self.check()
                done(.finished)
                guard self.schedule != nil else { return }
                self.schedule = nil
                self.follow(true)
            }
        }
        schedule = s
    }

    /// Fetches a newer version if there is one, and says whether there is.
    func check() async throws -> Bool {
        if case .ready = stage { return true }
        guard let feed, let key, stage == .none else { return false }
        stage = .busy
        defer { if stage == .busy { stage = .none } }
        Core.defaults.set(Date().timeIntervalSince1970, forKey: "updateCheck")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        // The same for everyone, so that asking tells nothing about this Mac.
        func ask(_ u: URL) -> URLRequest {
            var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            r.setValue("Tern", forHTTPHeaderField: "User-Agent")
            return r
        }
        guard let (data, answer) = try? await session.data(for: ask(feed)), (answer as? HTTPURLResponse)?.statusCode == 200 else { throw Problem.answer }
        let release = try Release(signed: data, by: key)
        guard Self.isNewer(release.version, than: Self.version), !Self.isNewer(release.minimum, than: Self.system) else { return false }
        guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path), !app.path.contains("/AppTranslocation/") else {
            throw Problem.place
        }
        guard let (file, got) = try? await session.download(for: ask(release.url)), (got as? HTTPURLResponse)?.statusCode == 200 else { throw Problem.answer }
        defer { try? FileManager.default.removeItem(at: file) }
        let place = app
        waiting = try await Task.detached(priority: .utility) { try Self.unpack(file, release, for: place) }.value
        stage = .ready(release)
        return true
    }

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }
    private static var system: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// Unpacks a download beside the app, so that the two can trade places in one step, and makes sure it is what was promised.
    nonisolated static func unpack(_ file: URL, _ release: Release, for app: URL) throws -> URL {
        let files = FileManager.default
        guard try release.describes(file) else { throw Problem.damaged }
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        do {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", file.path, folder.path]
            try p.run()
            p.waitUntilExit()
            let found = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "app" }
            guard p.terminationStatus == 0, found.count == 1 else { throw Problem.damaged }
            try vouch(for: found[0], release, replacing: app)
            // macOS marks what apps download, and would not open it without asking. This one has just been checked more strictly than that.
            let all = files.enumerator(at: found[0], includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL)?.path } ?? []
            for path in all + [found[0].path] { removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW) }
            return found[0]
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }

    /// The new copy has to be this app in the version promised, whole, and signed by the same team if this one is signed by a team.
    nonisolated private static func vouch(for new: URL, _ release: Release, replacing old: URL) throws {
        func info(_ u: URL) -> [String: Any] { NSDictionary(contentsOf: u.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:] }
        let (a, b) = (info(old), info(new))
        guard let id = a["CFBundleIdentifier"] as? String, b["CFBundleIdentifier"] as? String == id,
            b["CFBundleShortVersionString"] as? String == release.version
        else { throw Problem.other }
        func code(_ u: URL) -> SecStaticCode? {
            var c: SecStaticCode?
            SecStaticCodeCreateWithPath(u as CFURL, [], &c)
            return c
        }
        var details: CFDictionary?, rule: SecRequirement?
        if let mine = code(old) { SecCodeCopySigningInformation(mine, SecCSFlags(rawValue: kSecCSSigningInformation), &details) }
        if let team = (details as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String {
            guard
                SecRequirementCreateWithString(
                    "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\"" as CFString, [], &rule) == errSecSuccess
            else { throw Problem.other }
        }
        let whole = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard let theirs = code(new), SecStaticCodeCheckValidity(theirs, whole, rule) == errSecSuccess else { throw Problem.other }
    }

    // MARK: Changing over

    /// Called as Tern quits. Old and new trade places in one step, so there is a whole app at every moment.
    func settle() {
        if case .ready = stage, let new = waiting {
            waiting = nil
            if Self.trade(new, app) { try? FileManager.default.removeItem(at: new.deletingLastPathComponent()) }
        }
        guard restarts else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Opens the app again once this one has gone, with the same profile if it was started with one.
        let profile = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("TERN_") }.flatMap { ["--env", "\($0.key)=\($0.value)"] }
        p.arguments =
            ["-c", "pid=$1; shift; while kill -0 $pid 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$@\"", "sh", "\(getpid())"] + profile + [app.path]
        try? p.run()
    }
    nonisolated static func trade(_ new: URL, _ old: URL) -> Bool {
        if renamex_np(new.path, old.path, UInt32(RENAME_SWAP)) == 0 { return true }
        // Some disks cannot swap.
        return (try? FileManager.default.replaceItemAt(old, withItemAt: new)) != nil
    }
    func restart() {
        restarts = true
        NSApp.terminate(nil)
    }

    /// The menu command: always answers.
    func ask() {
        Task {
            let a = NSAlert()
            do {
                if try await check(), case .ready(let r) = stage {
                    a.messageText = "Tern \(r.version) is ready"
                    a.informativeText = r.notes.isEmpty ? "It takes over when Tern restarts. Your tabs will be here." : r.notes
                    a.addButton(withTitle: "Restart Now")
                    a.addButton(withTitle: "When I Quit")
                    if a.runModal() == .alertFirstButtonReturn { restart() }
                    return
                }
                a.messageText = stage == .busy ? "Tern is already looking for a new version" : "Tern is up to date"
                a.informativeText = "This is version \(Self.version)."
            } catch {
                a.messageText = "Tern could not update itself"
                a.informativeText = error.localizedDescription
            }
            a.runModal()
        }
    }
}
