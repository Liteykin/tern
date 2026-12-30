import CryptoKit
import Foundation
import Security
import TernCore

/// Packs and signs extensions the way Chrome's store does, with keys that are worth nothing.
package struct ExtensionMaker: Sendable {
    private let ecdsa: P256.Signing.PrivateKey
    /// The number picks the maker. The same number always gives the same ID.
    package init(_ maker: UInt8 = 1) throws { ecdsa = try P256.Signing.PrivateKey(rawRepresentation: Data(repeating: maker, count: 32)) }
    package var id: String { CRX.id(for: ecdsa.publicKey.derRepresentation) }

    package func sign(_ zip: Data) throws -> Data {
        let key = ecdsa.publicKey.derRepresentation
        return Self.pack(zip, key: key, field: 3) { try! ecdsa.signature(for: $0).derRepresentation }
    }
    /// The older kind of key, which most extensions still have.
    package static func signOldStyle(_ zip: Data) -> (id: String, package: Data) {
        let secret = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil)!
        let bare = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(secret)!, nil)! as Data
        // What says that the bytes that follow are an RSA key of this length.
        let wrapping = Data([
            0x30, 0x82, 0x01, 0x22, 0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00, 0x03, 0x82, 0x01, 0x0F, 0x00,
        ])
        let key = wrapping + bare
        return (
            CRX.id(for: key),
            pack(zip, key: key, field: 2) { SecKeyCreateSignature(secret, .rsaSignatureMessagePKCS1v15SHA256, $0 as CFData, nil)! as Data }
        )
    }

    private static func pack(_ zip: Data, key: Data, field: Int, sign: (Data) -> Data) -> Data {
        let about = self.field(1, Data(SHA256.hash(data: key).prefix(16)))
        let signature = sign(Data("CRX3 SignedData\0".utf8) + number(about.count) + about + zip)
        let header = self.field(field, self.field(1, key) + self.field(2, signature)) + self.field(10_000, about)
        return Data("Cr24".utf8) + number(3) + number(header.count) + header + zip
    }
    private static func number(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).littleEndian) { Data($0) } }
    private static func field(_ number: Int, _ value: Data) -> Data { count(number << 3 | 2) + count(value.count) + value }
    private static func count(_ n: Int) -> Data {
        var n = n, out = Data()
        while n > 127 {
            out.append(UInt8(n & 127) | 128)
            n >>= 7
        }
        out.append(UInt8(n))
        return out
    }
}

/// A store with two extensions. One answers in Chrome's words, the other in Firefox's.
package struct TestShop: Sendable {
    private let chrome: Data, firefox: Data
    package static let chromeID = try! ExtensionMaker().id

    /// Packs the extensions in a folder.
    package init(_ folder: URL, scratch: URL) async throws {
        func zip(_ name: String) async throws -> Data {
            let file = scratch.appending(path: "\(name).zip")
            _ = try await Child.run(URL(filePath: "/usr/bin/ditto"), ["-c", "-k", "--norsrc", folder.appending(path: name).path, file.path])
            return try Data(contentsOf: file)
        }
        chrome = try await ExtensionMaker().sign(zip("everything"))
        firefox = try await zip("firefox")
    }

    package func answer(_ path: String, _ query: String, base: String) -> WebServer.Response {
        func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        switch path {
        case "/shop/crx":
            let apps = query.components(separatedBy: "x=id%3D").dropFirst().map { String($0.prefix(32)) }.map { id in
                id == Self.chromeID
                    ? "<app appid=\"\(id)\" status=\"ok\"><updatecheck codebase=\"\(base)/shop/everything.crx\" hash_sha256=\"\(hash(chrome))\" status=\"ok\" version=\"1.0\"/></app>"
                    : id.hasPrefix("bbbb")
                        ? "<app appid=\"\(id)\" status=\"ok\"><updatecheck codebase=\"\(base)/shop/everything.crx\" hash_sha256=\"\(hash(chrome))\" status=\"ok\" version=\"1.0\"/></app>"
                        : "<app appid=\"\(id)\" status=\"error-unknownApplication\"/>"
            }
            return .init(
                "text/xml", "<?xml version=\"1.0\"?><gupdate xmlns=\"http://www.google.com/update2/response\" protocol=\"2.0\">\(apps.joined())</gupdate>")
        case "/shop/everything.crx": return .init("application/x-chrome-extension", chrome)
        case "/shop/firefox.xpi": return .init("application/x-xpinstall", firefox)
        case "/shop/api/v5/addons/addon/from-firefox/":
            let file: JSON = ["url": .string("\(base)/shop/firefox.xpi"), "hash": .string("sha256:" + hash(firefox))]
            return .init(
                "application/json",
                (["slug": "from-firefox", "guid": "test@tern.example", "current_version": ["version": "2.0", "file": file]] as JSON).encoded)
        default: return .status(404)
        }
    }
}
