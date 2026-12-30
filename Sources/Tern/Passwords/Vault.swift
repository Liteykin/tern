import AppKit
import LocalAuthentication
import Security
import SwiftUI
import WebKit

struct Login: Hashable, Identifiable {
    var site: String
    var user: String
    var id: String { site + "\n" + user }
}

/// Where passwords are kept. The app uses the Keychain, and the self-test uses memory.
protocol Vault {
    func all() -> [Login]
    func password(_ l: Login) -> String?
    func save(_ l: Login, _ password: String) -> Bool
    func remove(_ l: Login)
}

/// Tern's own entries in the Mac's Keychain. It never looks at entries made by other apps.
struct Keychain: Vault {
    private static let maker = 0x5465_726E  // "Tern"
    private func query(_ l: Login? = nil) -> [CFString: Any] {
        var q: [CFString: Any] = [kSecClass: kSecClassInternetPassword, kSecAttrCreator: Self.maker]
        if let l {
            q[kSecAttrServer] = l.site
            q[kSecAttrAccount] = l.user
        }
        return q
    }
    func all() -> [Login] {
        var out: CFTypeRef?
        SecItemCopyMatching(query().merging([kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true]) { a, _ in a } as CFDictionary, &out)
        return (out as? [[CFString: Any]] ?? []).compactMap { a in
            guard let s = a[kSecAttrServer] as? String, let u = a[kSecAttrAccount] as? String else { return nil }
            return Login(site: s, user: u)
        }.sorted { ($0.site, $0.user) < ($1.site, $1.user) }
    }
    func password(_ l: Login) -> String? {
        var out: CFTypeRef?
        SecItemCopyMatching(query(l).merging([kSecReturnData: true]) { a, _ in a } as CFDictionary, &out)
        return (out as? Data).map { String(decoding: $0, as: UTF8.self) }
    }
    func save(_ l: Login, _ password: String) -> Bool {
        let data = Data(password.utf8)
        let changed = SecItemUpdate(query(l) as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard changed == errSecItemNotFound else { return changed == errSecSuccess }
        return SecItemAdd(query(l).merging([kSecValueData: data, kSecAttrLabel: "\(l.site) (Tern)"]) { a, _ in a } as CFDictionary, nil) == errSecSuccess
    }
    func remove(_ l: Login) { SecItemDelete(query(l) as CFDictionary) }
}
