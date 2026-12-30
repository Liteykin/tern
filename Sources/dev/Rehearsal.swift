import CryptoKit
import Foundation
import TernCore
import TernTestKit

/// Plays an update from start to finish on this Mac, with a throwaway key and a throwaway app identity: an old copy finds a new one,
/// checks it, trades places with it and opens it. Before that come updates that must be refused. Nothing is published, and no other copy of Tern is touched.
struct Rehearsal {
    private static let id = "local.tern.rehearsal", old = "0.0.1", new = "0.0.2"

    private let scratch: Scratch
    private let server: WebServer
    private let configuration: Configuration
    private let key = Curve25519.Signing.PrivateKey()
    private let profile = TrialProfile("Rehearsal", of: id)
    private let results = Results()

    private actor Results {
        private(set) var failed = 0
        func note(_ what: String, _ passed: Bool, _ got: String) {
            print(passed ? "ok    \(what)" : "FAIL  \(what): got '\(got)'")
            if !passed { failed += 1 }
        }
    }

    /// The installed copy.
    private var place: URL { scratch("Applications/Tern.app") }
    private var update: URL { scratch("dist/update.json") }
    private var archive: URL { scratch("dist/Tern-\(Self.new).zip") }
    private var report: String { ((try? String(contentsOf: scratch("report"), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    static func play() async throws {
        let rehearsal = try Rehearsal()
        do { try await rehearsal.run() } catch {
            await rehearsal.cleanUp()
            throw error
        }
        await rehearsal.cleanUp()
        guard await rehearsal.results.failed == 0 else { throw Failure("The update does not work.") }
        print("The update works")
    }

    private init() throws {
        let scratch = try Scratch("rehearsal"), files = FileManager.default
        for name in ["Applications", "dist"] { try files.createDirectory(at: scratch(name), withIntermediateDirectories: true) }
        let shelf = scratch("dist")
        server = try WebServer { request in
            guard let body = try? Data(contentsOf: shelf.appending(path: request.path)) else { return .status(404) }
            return .init("application/octet-stream", body)
        }
        var plan = try Configuration()
        plan.id = Self.id
        plan.repository = "example/tern"
        plan.publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        plan.isHardened = true
        plan.base = "http://localhost:\(server.port)"
        plan.feed = "http://localhost:\(server.port)/update.json"
        self.scratch = scratch
        configuration = plan
    }

    private func run() async throws {
        print("Building")
        try await Publication(configuration).make(Self.new, notes: "What is new", key: key, in: scratch("dist"))
        // The old copy is the same app under an older version.
        try await Shell.text(["ditto", scratch("dist/build/Tern.app").path, place.path])
        try await Shell.text(["plutil", "-replace", "CFBundleShortVersionString", "-string", Self.old, place.appending(path: "Contents/Info.plist").path])
        try await AppBundle(configuration).sign(place)
        try copy(update, scratch("good.json"))
        try copy(archive, scratch("good.zip"))
        try await refusals()
        try await acceptance()
    }

    // MARK: Updates that must be refused

    private func refusals() async throws {
        guard var parts = try JSONSerialization.jsonObject(with: Data(contentsOf: scratch("good.json"))) as? [String: String],
            let payload = parts["payload"].flatMap({ Data(base64Encoded: $0) })
        else {
            throw Failure("The update has no description.")
        }
        parts["payload"] = Data(String(decoding: payload, as: UTF8.self).replacing(Self.new, with: "9.9.9").utf8).base64EncodedString()
        try JSONEncoder().encode(parts).write(to: update)
        try await refuses("a changed description", because: "not signed")
        try offer(Self.new, by: Curve25519.Signing.PrivateKey())
        try await refuses("another key", because: "not signed")
        try offer(Self.old)
        try await refuses("the version it already is", because: "up to date")
        try offer(Self.new, minimum: "99.0")
        try await refuses("one for a later macOS", because: "up to date")

        try copy(scratch("good.json"), update)
        let handle = try FileHandle(forWritingTo: archive)
        try handle.seek(toOffset: 2000)
        try handle.write(contentsOf: Data("x".utf8))
        try handle.close()
        try await refuses("a damaged download", because: "damaged")

        try await Shell.text(["ditto", "-x", "-k", scratch("good.zip").path, scratch("fake").path])
        let app = scratch("fake/Tern.app"), icon = try FileHandle(forWritingTo: app.appending(path: "Contents/Resources/Tern.icns"))
        try icon.seekToEnd()
        try icon.write(contentsOf: Data("x".utf8))
        try icon.close()
        try await refuses("an app changed after signing", app)
        try await Shell.text(["plutil", "-replace", "CFBundleIdentifier", "-string", "local.other", app.appending(path: "Contents/Info.plist").path])
        try await Shell.text(["codesign", "--force", "--sign", "-", app.path])
        try await refuses("another app", app)

        try FileManager.default.removeItem(at: update)
        try await refuses("a server that is gone", because: "Could not reach")
    }

    /// Describes the archive that is there now.
    private func offer(_ version: String, minimum: String = "14.0", by signer: Curve25519.Signing.PrivateKey? = nil) throws {
        guard let address = URL(string: "http://localhost:\(server.port)/\(archive.lastPathComponent)") else { return }
        try Release(archive, version: version, minimum: minimum, at: address, notes: "").signed(with: signer ?? key).write(to: update)
    }

    private func refuses(_ what: String, _ app: URL) async throws {
        try FileManager.default.removeItem(at: archive)
        try await Publication.pack(app, archive)
        try offer(Self.new)
        try await refuses(what, because: "not a newer copy")
    }

    private func refuses(_ what: String, because reason: String) async throws {
        try await start(changesOver: true)
        let version = await version
        await results.note("turns down \(what)", report.contains(reason), report)
        await results.note("  and stays as it was", version == Self.old, version)
    }

    // MARK: One that is good

    private func acceptance() async throws {
        try copy(scratch("good.json"), update)
        try copy(scratch("good.zip"), archive)
        try await start(changesOver: false)
        await results.note("finds a good update", report.contains("ready \(Self.new): What is new"), report)
        var version = await version
        await results.note("  and waits until Tern quits", version == Self.old, version)

        try await start(changesOver: true)
        for _ in 0..<100 where !report.contains("running") { try await Task.sleep(for: .milliseconds(100)) }
        version = await self.version
        await results.note("has the new version in place after a restart", version == Self.new, version)
        await results.note("  and runs it from the same place", report.contains("running \(Self.new) in ") && report.hasSuffix(place.path), report)
        let whole = (try? await Shell.text(["codesign", "--verify", "--deep", "--strict", place.path])) != nil
        await results.note("  and it is whole", whole, "a broken signature")
        let marks = try await Shell.text(["xattr", "-r", place.path])
        await results.note("  and macOS does not hold it back", !marks.contains("quarantine"), marks)
        let beside = try FileManager.default.contentsOfDirectory(atPath: scratch("Applications").path)
        await results.note("  and nothing is left beside it", beside == ["Tern.app"], beside.joined(separator: " "))
    }

    // MARK: The installed copy

    private var version: String {
        get async {
            (try? await Shell.text(["plutil", "-extract", "CFBundleShortVersionString", "raw", place.appending(path: "Contents/Info.plist").path])) ?? ""
        }
    }

    /// Starts the installed copy and waits for what it writes down.
    private func start(changesOver: Bool) async throws {
        try? FileManager.default.removeItem(at: scratch("report"))
        var variables = [
            "TERN_SELF_TEST": "\(server.port)", "TERN_SUITE": "update", "TERN_FROM": Self.old, "TERN_REPORT": scratch("report").path,
            "TERN_PROFILE": profile.name,
        ]
        if changesOver { variables["TERN_RESTART"] = "1" }
        let app = try LaunchedApp(place.appending(path: "Contents/MacOS/Tern"), variables, log: scratch("app.log"))
        guard await app.finish(within: .seconds(60)) != nil else { throw Failure("The app did not end by itself.") }
    }

    private func copy(_ from: URL, _ to: URL) throws {
        try? FileManager.default.removeItem(at: to)
        try FileManager.default.copyItem(at: from, to: to)
    }

    private func cleanUp() async {
        let register = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        _ = try? await Shell.text([register, "-u", place.path])
        await profile.forget()
        for kind in ["WebKit", "Caches", "HTTPStorages"] { try? FileManager.default.removeItem(at: URL.libraryDirectory.appending(path: "\(kind)/\(Self.id)")) }
    }
}
