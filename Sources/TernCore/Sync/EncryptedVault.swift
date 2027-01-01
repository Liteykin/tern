import CommonCrypto
import CryptoKit
import Foundation

/// One login record inside the encrypted iCloud password vault. Deletions stay as tombstones so they propagate across devices.
package struct SyncedLogin: Codable, Hashable, Sendable {
    package var site: String
    package var user: String
    package var password: String?
    package var updatedAt: Date
    package var deleted: Bool

    package var key: String { site + "\n" + user }

    package init(site: String, user: String, password: String?, updatedAt: Date = .now, deleted: Bool = false) {
        self.site = site
        self.user = user
        self.password = deleted ? nil : password
        self.updatedAt = updatedAt
        self.deleted = deleted
    }
}

/// Authenticated encrypted envelope written to iCloud Drive (`passwords.vault`).
package struct PasswordEnvelope: Codable, Equatable, Sendable {
    package struct KDF: Codable, Equatable, Sendable {
        package var salt: Data
        package var iterations: Int

        package init(salt: Data, iterations: Int = 600_000) {
            self.salt = salt
            self.iterations = iterations
        }
    }

    package var version: Int
    package var kdf: KDF?
    package var ciphertext: Data

    package init(version: Int = 1, kdf: KDF? = nil, ciphertext: Data) {
        self.version = version
        self.kdf = kdf
        self.ciphertext = ciphertext
    }
}

/// End-to-end AES-256-GCM encryption and conflict-free merge for synced passwords.
package enum EncryptedVault {
    package enum Failure: LocalizedError {
        case badKey, badPassphrase, corrupted, unsupportedVersion

        package var errorDescription: String? {
            switch self {
            case .badKey: "The sync key is not valid."
            case .badPassphrase: "The passphrase could not unlock the iCloud password vault."
            case .corrupted: "The encrypted iCloud password vault is damaged."
            case .unsupportedVersion: "This iCloud password vault was made by a newer version of Tern."
            }
        }
    }

    private static let aad = Data("tern.passwords.v1".utf8)
    private static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    /// Makes a new 256-bit random sync key.
    package static func generateKey() -> SymmetricKey { SymmetricKey(size: .bits256) }

    /// Random 32-byte salt for passphrase key derivation.
    package static func randomSalt() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    /// Formats a 256-bit key as groups of base-32 characters without ambiguous glyphs (`0/O`, `1/I`), easy to copy between Macs.
    package static func format(_ key: SymmetricKey) -> String {
        let bytes = key.withUnsafeBytes { Array($0) }
        var chars: [Character] = []
        var buffer = 0, bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                chars.append(alphabet[(buffer >> bits) & 31])
            }
        }
        if bits > 0 { chars.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return stride(from: 0, to: chars.count, by: 4).map { String(chars[$0..<min($0 + 4, chars.count)]) }.joined(separator: "-")
    }

    /// Parses a formatted sync key back into a 256-bit `SymmetricKey`.
    package static func parseKey(_ text: String) throws -> SymmetricKey {
        let clean = text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        var lookup: [Character: Int] = [:]
        for (index, char) in alphabet.enumerated() { lookup[char] = index }
        var bytes: [UInt8] = []
        var buffer = 0, bits = 0
        for char in clean {
            guard let value = lookup[char] else { throw Failure.badKey }
            buffer = (buffer << 5) | value
            bits += 5
            while bits >= 8 {
                bits -= 8
                bytes.append(UInt8((buffer >> bits) & 0xFF))
            }
        }
        guard bytes.count == 32 else { throw Failure.badKey }
        return SymmetricKey(data: bytes)
    }

    /// Derives a 256-bit key from a user passphrase using PBKDF2-HMAC-SHA256.
    package static func deriveKey(passphrase: String, salt: Data, iterations: Int = 600_000) throws -> SymmetricKey {
        guard !passphrase.isEmpty, salt.count >= 16, iterations >= 100_000 else { throw Failure.badPassphrase }
        let passwordBytes = Array(passphrase.utf8)
        let saltBytes = Array(salt)
        var derived = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2),
            passwordBytes.map { Int8(bitPattern: $0) }, passwordBytes.count,
            saltBytes, saltBytes.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
            UInt32(iterations),
            &derived, derived.count)
        guard status == kCCSuccess else { throw Failure.badPassphrase }
        return SymmetricKey(data: derived)
    }

    /// Encrypts login records into an authenticated JSON envelope ready for iCloud Drive.
    package static func seal(_ records: [SyncedLogin], key: SymmetricKey, kdf: PasswordEnvelope.KDF? = nil) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let plaintext = try encoder.encode(records.sorted { $0.key < $1.key })
        let sealed = try AES.GCM.seal(plaintext, using: key, authenticating: aad)
        guard let combined = sealed.combined else { throw Failure.corrupted }
        return try encoder.encode(PasswordEnvelope(version: 1, kdf: kdf, ciphertext: combined))
    }

    /// Reads envelope metadata (such as KDF salt) without decrypting.
    package static func peek(_ data: Data) throws -> PasswordEnvelope {
        guard let envelope = try? JSONDecoder().decode(PasswordEnvelope.self, from: data) else { throw Failure.corrupted }
        guard envelope.version == 1 else { throw Failure.unsupportedVersion }
        return envelope
    }

    /// Decrypts and authenticates an iCloud password vault envelope.
    package static func open(_ data: Data, key: SymmetricKey) throws -> [SyncedLogin] {
        let envelope = try peek(data)
        let box: AES.GCM.SealedBox
        do { box = try AES.GCM.SealedBox(combined: envelope.ciphertext) } catch { throw Failure.corrupted }
        let plaintext: Data
        do { plaintext = try AES.GCM.open(box, using: key, authenticating: aad) } catch { throw Failure.badPassphrase }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let records = try? decoder.decode([SyncedLogin].self, from: plaintext) else { throw Failure.corrupted }
        return records
    }

    /// Conflict-free per-login merge. Newer timestamp wins; tombstones older than 180 days are pruned.
    package static func merge(local: [SyncedLogin], remote: [SyncedLogin], now: Date = .now) -> [SyncedLogin] {
        var map: [String: SyncedLogin] = [:]
        for record in local + remote {
            if let existing = map[record.key] {
                if record.updatedAt > existing.updatedAt
                    || (record.updatedAt == existing.updatedAt && record.deleted && !existing.deleted)
                {
                    map[record.key] = record
                }
            } else {
                map[record.key] = record
            }
        }
        let cutoff = now.addingTimeInterval(-180 * 86_400)
        return map.values.filter { !$0.deleted || $0.updatedAt > cutoff }.sorted { $0.key < $1.key }
    }
}
