import CryptoKit
import Foundation

/// Lends a build machine the certificate that signs releases, and takes it away again.
enum Certificate {
    /// GitHub empties this folder after each job.
    private static var folder: URL? { variable("RUNNER_TEMP").map { URL(filePath: $0) } }

    static func add() async throws {
        guard let folder, let variables = variable("GITHUB_ENV") else { throw Failure("This is only for GitHub's build machines.") }
        guard let certificate = variable("APPLE_CERTIFICATE") else {
            if variable("TERN_UNSIGNED") == "yes" { return }
            throw Failure(
                "::error::No Apple certificate. macOS will block the app for everyone who downloads it. Set the variable TERN_UNSIGNED to yes to publish anyway."
            )
        }
        guard let bytes = Data(base64Encoded: certificate, options: .ignoreUnknownCharacters) else { throw Failure("APPLE_CERTIFICATE is not base64.") }
        let chain = folder.appending(path: "release.keychain-db").path, file = folder.appending(path: "certificate.p12")
        let password = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }

        try await Shell.text(["security", "create-keychain", "-p", password, chain])
        try await Shell.text(["security", "set-keychain-settings", "-lut", "7200", chain])
        try await Shell.text(["security", "unlock-keychain", "-p", password, chain])
        try keep(bytes, in: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try await Shell.text(["security", "import", file.path, "-k", chain, "-P", variable("APPLE_CERTIFICATE_PASSWORD") ?? "", "-T", "/usr/bin/codesign"])
        try await Shell.text(["security", "set-key-partition-list", "-S", "apple-tool:,apple:", "-s", "-k", password, chain])
        try await Shell.text(["security", "list-keychains", "-d", "user", "-s", chain, "login.keychain-db"])

        var exported = ["TERN_SIGN_AS": try await identity(in: chain)]
        if let key = variable("APPLE_NOTARY_KEY") {
            let file = folder.appending(path: "notary.p8")
            try keep(Data("\(key)\n".utf8), in: file)
            exported["TERN_NOTARY_KEY"] = file.path
        }
        // The steps that follow find these among their variables.
        let handle = try FileHandle(forWritingTo: URL(filePath: variables))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(exported.map { "\($0)=\($1)\n" }.joined().utf8))
    }

    static func remove() async {
        guard let folder else { return }
        // Either may be missing, if the job ended early.
        _ = try? await Shell.text(["security", "delete-keychain", folder.appending(path: "release.keychain-db").path])
        try? FileManager.default.removeItem(at: folder.appending(path: "notary.p8"))
    }

    /// The name of the certificate in a keychain.
    private static func identity(in chain: String) async throws -> String {
        let list = try await Shell.text(["security", "find-identity", "-v", "-p", "codesigning", chain])
        guard let name = list.firstMatch(of: /"(Developer ID Application[^"]*)"/)?.1 else {
            throw Failure("The certificate is not a Developer ID Application certificate.")
        }
        return String(name)
    }

    /// Writes something that nobody else on the machine may read.
    private static func keep(_ data: Data, in file: URL) throws {
        guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw Failure("\(file.path) could not be written.")
        }
    }
}
