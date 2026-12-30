import CryptoKit
import Foundation

/// What `update.json` says about a version of Tern. It is signed with a key only the maintainers hold, and every copy has the
/// matching public key built in, so nobody along the way can slip in another app.
package struct Release: Codable, Equatable, Sendable {
    package var version: String
    /// The oldest macOS it runs on.
    package var minimum: String
    package var url: URL
    package var size: Int
    package var sha256: String
    package var notes: String

    package struct Unsigned: LocalizedError {
        package let errorDescription: String? = "The update is not signed by Tern’s makers, so it was left alone."
    }

    private struct Signed: Codable { var payload: Data, signature: Data }

    /// Describes an archive that is ready to be published.
    package init(_ archive: URL, version: String, minimum: String, at url: URL, notes: String) throws {
        (size, sha256) = try Self.measure(archive)
        self.version = version
        self.minimum = minimum
        self.url = url
        self.notes = notes
    }

    /// Reads a description only if its signature is right.
    package init(signed data: Data, by key: Curve25519.Signing.PublicKey) throws {
        guard let signed = try? JSONDecoder().decode(Signed.self, from: data), key.isValidSignature(signed.signature, for: signed.payload) else {
            throw Unsigned()
        }
        self = try JSONDecoder().decode(Self.self, from: signed.payload)
        guard version.wholeMatch(of: /\d+(\.\d+){1,3}/) != nil, url.scheme == "https" || url.host() == "localhost" else { throw Unsigned() }
    }

    package func signed(with key: Curve25519.Signing.PrivateKey) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = try encoder.encode(self)
        return try encoder.encode(Signed(payload: payload, signature: key.signature(for: payload)))
    }

    /// Whether a download is the file that was signed.
    package func describes(_ file: URL) throws -> Bool { try Self.measure(file) == (size, sha256) }

    private static func measure(_ file: URL) throws -> (size: Int, sha256: String) {
        var hash = SHA256(), size = 0
        let handle = try FileHandle(forReadingFrom: file)
        while let part = try autoreleasepool(invoking: { try handle.read(upToCount: 1 << 20) }), !part.isEmpty {
            hash.update(data: part)
            size += part.count
        }
        return (size, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
}
