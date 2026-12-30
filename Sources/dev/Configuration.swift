import Foundation

func variable(_ name: String) -> String? { ProcessInfo.processInfo.environment[name].flatMap { $0.isEmpty ? nil : $0 } }

/// What a build is made of: release.conf, and variables that override it.
struct Configuration {
    /// The app's identity.
    var id: String
    /// `owner/name` on GitHub, or nothing.
    var repository: String
    var publicKey: String
    var version: String?
    var architectures: [String]
    var folder: URL
    /// The certificate to sign with. Without one the app is signed for this Mac only.
    var signer: String?
    /// Tries out the rules Apple sets for released apps.
    var isHardened: Bool
    /// Where updates are described, and where their files are, when that is not GitHub.
    var feed: String?
    var base: String?

    init() throws {
        let lines = try String(contentsOf: URL(filePath: "release.conf"), encoding: .utf8).split(separator: "\n")
        let pairs = lines.filter { !$0.hasPrefix("#") }.map {
            $0.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        }
        func setting(_ name: String) -> String { variable(name) ?? pairs.first { $0.count == 2 && $0[0] == name }?[1] ?? "" }

        var system = utsname()
        uname(&system)
        let here = withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }

        id = setting("TERN_ID")
        repository = setting("TERN_REPO")
        publicKey = setting("TERN_PUBLIC_KEY")
        version = variable("TERN_VERSION")
        architectures = variable("TERN_ARCHS")?.split(separator: " ").map(String.init) ?? [here]
        folder = URL(filePath: variable("TERN_OUT") ?? "build")
        signer = variable("TERN_SIGN_AS")
        isHardened = variable("TERN_HARDENED") != nil
        feed = variable("TERN_FEED")
        base = variable("TERN_BASE")
    }
}
