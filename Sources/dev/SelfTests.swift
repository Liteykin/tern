import Foundation
import TernTestKit

/// Runs the core's tests, and drives the app through its suites against pages served from this Mac.
struct SelfTests {
    static let all = ["core", "basics", "web", "pointer", "windows", "services", "extras", "extensions", "assistants", "model"]
    /// These judge nothing. They show what browsing costs.
    static let measuring = ["one-site", "many-sites", "going-back", "own-memory", "speed"]

    private let configuration: Configuration
    private let scratch: Scratch
    private let site: WebServer
    private let limit: Duration
    /// Some checks are about timing, so the Mac must not be too busy for them.
    private let hands: Int

    init() async throws {
        configuration = try Configuration()
        limit = .seconds(Int(variable("TERN_LIMIT") ?? "") ?? 60)
        hands = Int(variable("TERN_JOBS") ?? "") ?? min(max(ProcessInfo.processInfo.activeProcessorCount / 3, 1), 4)
        let packing = try Scratch("shop-\(ProcessInfo.processInfo.processIdentifier)")
        let pages = TestSite(
            pages: URL(filePath: "Tests/Fixtures/Pages"), shop: try await TestShop(URL(filePath: "Tests/Fixtures/Extensions"), scratch: packing.folder))
        site = try WebServer(port: UInt16(variable("TERN_TEST_PORT") ?? "") ?? 0) { pages.answer($0) }
        scratch = try Scratch("test-\(site.port)")
        try FileManager.default.createDirectory(at: scratch("downloads"), withIntermediateDirectories: true)
    }

    func run(_ suites: [String]) async throws {
        if suites.contains("core") { try await Shell.run(["swift", "build", "--build-tests"]) }
        let failed = try await withThrowingTaskGroup(of: (suite: String, passed: Bool).self) { group in
            var waiting = suites[...], failed: [String] = []
            for _ in 0..<hands { if let suite = waiting.popFirst() { group.addTask { try await play(suite) } } }
            while let (suite, passed) = try await group.next() {
                if !passed { failed.append(suite) }
                if let suite = waiting.popFirst() { group.addTask { try await play(suite) } }
            }
            return failed
        }
        if !failed.isEmpty { throw Failure("Did not pass: \(failed.joined(separator: ", "))") }
    }

    private func play(_ suite: String) async throws -> (suite: String, passed: Bool) {
        let began = ContinuousClock.now
        let (log, passed) = suite == "core" ? await core() : try await app(suite)
        print("== \(suite), \((ContinuousClock.now - began).formatted(.units(allowed: [.seconds])))\n\(log.trimmingCharacters(in: .whitespacesAndNewlines))")
        if !passed { print("\(suite) did not pass") }
        return (suite, passed)
    }

    private func core() async -> (log: String, passed: Bool) {
        do { return (try await Shell.text(["swift", "test", "--skip-build"]).split(separator: "\n").last.map(String.init) ?? "", true) } catch {
            return (error.localizedDescription, false)
        }
    }

    private func app(_ suite: String) async throws -> (log: String, passed: Bool) {
        let me = URL(filePath: CommandLine.arguments[0]), log = scratch("\(suite).log"), profile = TrialProfile(suite, of: configuration.id)
        let app = try LaunchedApp(
            configuration.folder.appending(path: "Tern.app/Contents/MacOS/Tern"),
            [
                "TERN_SELF_TEST": "\(site.port)",
                "TERN_SUITE": suite,
                "TERN_PROFILE": profile.name,
                "TERN_TEST_TOOL": me.path,
                "TERN_TEST_EXTENSIONS": URL(filePath: "Tests/Fixtures/Extensions").path,
                "TERN_SHOP_ID": TestShop.chromeID,
                "TERN_SHOP": "http://localhost:\(site.port)/shop",
                "TERN_DOWNLOADS": scratch("downloads").path,
            ], log: log)
        let code = await app.finish(within: limit)
        await profile.forget()
        var said = try String(contentsOf: log, encoding: .utf8)
        if code == nil { said += "was stopped after \(limit.formatted())\n" } else if code != 0 { said += "ended with \(code!)\n" }
        return (said, code == 0)
    }
}
