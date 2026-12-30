import CryptoKit
import Foundation
import Security

/// The package Chrome's store hands out: a ZIP behind a header that says who made it. An extension's ID is made from its
/// maker's key, so a package whose signature is right cannot pass itself off as another extension.
package struct CRX: Sendable {
    package let id: String
    package let archive: Data

    package struct Invalid: LocalizedError {
        package let errorDescription: String? = "This extension’s signature is not right, so it was left alone."
    }

    /// Reads a package only if it is signed by the maker its ID stands for.
    package init(_ file: Data) throws {
        let file = Data(file)
        guard file.starts(with: Data("Cr24".utf8)), file.count > 12, Self.number(file, 4) == 3 else { throw Invalid() }
        let size = Int(Self.number(file, 8))
        guard size < 1 << 20, file.count > 12 + size else { throw Invalid() }
        let archive = Data(file[(12 + size)...]), header = Fields(file[12..<(12 + size)])
        guard let about = header.first(10_000), let maker = Fields(about).first(1), maker.count == 16 else { throw Invalid() }

        var signed = Data("CRX3 SignedData\0".utf8)
        withUnsafeBytes(of: UInt32(about.count).littleEndian) { signed.append(contentsOf: $0) }
        var hash = SHA256()
        hash.update(data: signed)
        hash.update(data: about)
        hash.update(data: archive)
        let digest = hash.finalize()
        let isSigned = [(2, Self.isRSA), (3, Self.isECDSA)].contains { field, isRight in
            header.all(field).map(Fields.init).contains { proof in
                guard let key = proof.first(1), let signature = proof.first(2), SHA256.hash(data: key).prefix(16).elementsEqual(maker) else { return false }
                return isRight(key, signature, digest)
            }
        }
        guard isSigned else { throw Invalid() }
        id = Self.name(maker)
        self.archive = archive
    }

    /// The ID that belongs to a public key: 32 letters from a to p.
    package static func id(for key: Data) -> String { name(Data(SHA256.hash(data: key).prefix(16))) }
    private static func name(_ bytes: Data) -> String {
        String(String.UnicodeScalarView(bytes.flatMap { [$0 >> 4, $0 & 15] }.map { Unicode.Scalar(97 + $0) }))
    }
    package static func isID(_ text: some StringProtocol) -> Bool { text.count == 32 && text.unicodeScalars.allSatisfy { ("a"..."p").contains($0) } }

    private static func number(_ data: Data, _ at: Int) -> UInt32 { data[at..<(at + 4)].reversed().reduce(0) { $0 << 8 | UInt32($1) } }

    private static func isRSA(_ key: Data, _ signature: Data, _ digest: SHA256.Digest) -> Bool {
        // The Security framework wants the bare key, without the wrapping that says what kind it is.
        guard let bare = Wrapping.contents(of: key),
            let key = SecKeyCreateWithData(
                bare as CFData, [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil)
        else { return false }
        return SecKeyVerifySignature(key, .rsaSignatureDigestPKCS1v15SHA256, Data(digest) as CFData, signature as CFData, nil)
    }
    private static func isECDSA(_ key: Data, _ signature: Data, _ digest: SHA256.Digest) -> Bool {
        guard let key = try? P256.Signing.PublicKey(derRepresentation: key), let signature = try? P256.Signing.ECDSASignature(derRepresentation: signature)
        else { return false }
        return key.isValidSignature(signature, for: digest)
    }
}

/// Just enough of DER to unwrap a public key.
private enum Wrapping {
    /// The key inside `SEQUENCE { SEQUENCE { algorithm }, BIT STRING { key } }`.
    static func contents(of wrapped: Data) -> Data? {
        guard let (outer, _) = part(0x30, wrapped), let (_, rest) = part(0x30, outer), let (bits, _) = part(0x03, rest), bits.first == 0 else { return nil }
        return Data(bits.dropFirst())
    }
    private static func part(_ kind: UInt8, _ data: Data) -> (inside: Data, rest: Data)? {
        let data = Data(data)
        guard data.count > 1, data[0] == kind else { return nil }
        var at = 2, size = Int(data[1])
        if size > 127 {
            let more = size & 127
            guard (1...3).contains(more), data.count > 2 + more else { return nil }
            size = data[2..<(2 + more)].reduce(0) { $0 << 8 | Int($1) }
            at += more
        }
        guard data.count >= at + size else { return nil }
        return (Data(data[at..<(at + size)]), Data(data[(at + size)...]))
    }
}

/// The length-delimited fields of a protocol buffer.
private struct Fields {
    private var fields: [(number: Int, value: Data)] = []

    init(_ data: Data) {
        var rest = Data(data)[...]
        func number() -> UInt64? {
            var value: UInt64 = 0, shift: UInt64 = 0
            while let byte = rest.popFirst(), shift < 64 {
                value |= UInt64(byte & 127) << shift
                if byte < 128 { return value }
                shift += 7
            }
            return nil
        }
        while let tag = number() {
            switch tag & 7 {
            case 0: guard number() != nil else { return }
            case 2:
                guard let size = number(), size <= UInt64(rest.count) else { return }
                fields.append((Int(tag >> 3), Data(rest.prefix(Int(size)))))
                rest = rest.dropFirst(Int(size))
            default: return
            }
        }
    }
    func all(_ number: Int) -> [Data] { fields.filter { $0.number == number }.map(\.value) }
    func first(_ number: Int) -> Data? { all(number).first }
}
