import CryptoKit
import Foundation
import TernCore

/// The key that signs updates. Only its public half may be known to others.
enum UpdateKey {
    /// Writes a new key to a file and returns its public half. It never writes over one: losing a key cuts off everyone who already has Tern.
    static func make(at file: URL) throws -> String {
        let key = Curve25519.Signing.PrivateKey()
        try Data(key.rawRepresentation.base64EncodedString().utf8).write(to: file, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return key.publicKey.rawRepresentation.base64EncodedString()
    }

    static func read(_ text: String?) throws -> Curve25519.Signing.PrivateKey {
        guard let text, let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
            let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw)
        else {
            throw Failure("TERN_UPDATE_KEY is missing or not a key.")
        }
        return key
    }
}

/// Everything a release needs: a ZIP that running copies update from, a disk image for new users, and the signed update.json.
struct Publication {
    let configuration: Configuration
    init(_ configuration: Configuration) { self.configuration = configuration }

    /// What the change log says under a version's heading.
    static func notes(for version: String) throws -> String {
        let lines = try String(contentsOf: URL(filePath: "CHANGELOG.md"), encoding: .utf8).components(separatedBy: "\n")
        let said = lines.drop { $0 != "## \(version)" }.dropFirst().prefix { !$0.hasPrefix("## ") }.joined(separator: "\n").trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !said.isEmpty else { throw Failure("CHANGELOG.md says nothing under \"## \(version)\".") }
        return said
    }

    static func pack(_ app: URL, _ archive: URL) async throws { try await Shell.text(["ditto", "-c", "-k", "--keepParent", app.path, archive.path]) }

    func make(_ version: String, notes: String) async throws {
        try await make(version, notes: notes, key: UpdateKey.read(variable("TERN_UPDATE_KEY")), in: URL(filePath: variable("TERN_DIST") ?? "dist"))
    }

    func make(_ version: String, notes: String, key: Curve25519.Signing.PrivateKey, in folder: URL) async throws {
        guard version.wholeMatch(of: /\d+\.\d+\.\d+/) != nil else { throw Failure("Give a version like 1.2.0.") }
        guard !configuration.repository.isEmpty, !configuration.publicKey.isEmpty else { throw Failure("Fill in release.conf first; see docs/releasing.md.") }
        // Running copies would turn down anything signed with another key.
        guard key.publicKey.rawRepresentation.base64EncodedString() == configuration.publicKey else {
            throw Failure("The update key does not match the public key in release.conf.")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let notary = try Notary()
        var plan = configuration
        plan.version = version
        plan.folder = folder.appending(path: "build")
        let app = try await AppBundle(plan).build()
        if let notary {
            let copy = plan.folder.appending(path: "check.zip")
            try await Self.pack(app, copy)
            try await notary.check(copy, for: app)
        }
        try await Shell.text(["codesign", "--verify", "--deep", "--strict", app.path])

        let archive = folder.appending(path: "Tern-\(version).zip"), image = folder.appending(path: "Tern-\(version).dmg"),
            update = folder.appending(path: "update.json"), sums = folder.appending(path: "SHA256SUMS"), cask = folder.appending(path: "tern.rb")
        for old in [archive, image, update, sums, cask] { try? FileManager.default.removeItem(at: old) }
        async let packed: Void = Self.pack(app, archive)
        async let pressed: Void = press(app, image, notary)
        _ = try await (packed, pressed)

        let base = configuration.base ?? "https://github.com/\(configuration.repository)/releases/download/v\(version)"
        let minimum = try await Shell.text(["plutil", "-extract", "LSMinimumSystemVersion", "raw", app.appending(path: "Contents/Info.plist").path])
        guard let address = URL(string: "\(base)/\(archive.lastPathComponent)") else { throw Failure("\(base) is not an address.") }
        try Release(archive, version: version, minimum: minimum, at: address, notes: notes).signed(with: key).write(to: update)
        guard try Release(signed: Data(contentsOf: update), by: key.publicKey).describes(archive) else { throw Failure("The signature is for another file.") }

        let checksums =
            try [archive, image, update].map { file in
                "\(try Installer.sha256(of: file))  \(file.lastPathComponent)"
            }.joined(separator: "\n") + "\n"
        try Data(checksums.utf8).write(to: sums)

        let dmgHash = try Installer.sha256(of: image)
        try Data(Self.homebrewCask(version: version, sha256: dmgHash, repo: configuration.repository).utf8).write(to: cask)

        for file in [archive, image, update, sums, cask] { print(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, "bytes ", file.relativePath) }
    }

    /// Generates a modern Homebrew Cask stanza for this release.
    static func homebrewCask(version: String, sha256: String, repo: String) -> String {
        """
        cask "tern" do
          version "\(version)"
          sha256 "\(sha256)"

          url "https://github.com/\(repo)/releases/download/v#{version}/Tern-#{version}.dmg"
          name "Tern"
          desc "Calm, fast native macOS browser with tabs in a sidebar"
          homepage "https://github.com/\(repo)"

          livecheck do
            url :url
            strategy :github_latest
          end

          depends_on macos: ">= :sonoma"

          app "Tern.app"

          zap trash: [
            "~/Library/Application Support/Tern",
            "~/Library/Caches/\(repo.split(separator: "/").first.map { "com.\($0.lowercased()).tern" } ?? "com.liteykin.tern")",
            "~/Library/Preferences/\(repo.split(separator: "/").first.map { "com.\($0.lowercased()).tern" } ?? "com.liteykin.tern").plist",
          ]
        end
        """
    }

    /// Makes the disk image, with a shortcut to the Applications folder to drag the app onto.
    func press(_ app: URL, _ image: URL, _ notary: Notary?) async throws {
        let scratch = try Scratch("image")
        try await Shell.text(["ditto", app.path, scratch("Tern.app").path])
        try FileManager.default.createSymbolicLink(at: scratch("Applications"), withDestinationURL: URL(filePath: "/Applications"))
        try await Shell.text(["hdiutil", "create", "-quiet", "-volname", "Tern", "-format", "ULFO", "-srcfolder", scratch.folder.path, image.path])
        if let signer = configuration.signer { try await Shell.text(["codesign", "--sign", signer, "--timestamp", image.path]) }
        try await notary?.check(image, for: image)
    }
}

/// Apple's check of released apps.
struct Notary {
    private let access: [String]

    /// Nothing without a key, for releases that go out unchecked.
    init?() throws {
        guard let key = variable("TERN_NOTARY_KEY") else { return nil }
        guard let id = variable("TERN_NOTARY_ID"), let issuer = variable("TERN_NOTARY_ISSUER") else {
            throw Failure("TERN_NOTARY_ID and TERN_NOTARY_ISSUER belong to TERN_NOTARY_KEY.")
        }
        access = ["--key", key, "--key-id", id, "--issuer", issuer]
    }

    /// Has Apple check a file, and attaches the result to an app or an image.
    func check(_ file: URL, for target: URL) async throws {
        try await Shell.run(["xcrun", "notarytool", "submit", file.path, "--wait", "--timeout", "30m"] + access)
        try await Shell.run(["xcrun", "stapler", "staple", target.path])
    }
}
