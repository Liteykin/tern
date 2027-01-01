import AppKit
import CryptoKit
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

/// Tern's own entries in the Mac's Keychain. Uses Apple's Data Protection / iCloud Keychain automatically when
/// the app carries a provisioning profile with `keychain-access-groups`, and the standard login Keychain otherwise.
struct Keychain: Vault {
    private static let maker = 0x5465_726E  // "Tern"
    private static let syncKeyService = "Tern.iCloudSyncKey"
    private static let syncKeyAccount = "master"

    /// True when the signed app bundle is entitled to use the Data Protection Keychain (`kSecAttrSynchronizable`).
    static let supportsICloudKeychain: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let groups = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) as? [String]
        let appID = SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) as? String
        return (groups?.isEmpty == false) || (appID?.isEmpty == false)
    }()

    /// Whether this Keychain instance should write items to Apple's iCloud Keychain.
    var syncWithICloudKeychain: Bool

    init(syncWithICloudKeychain: Bool = false) {
        self.syncWithICloudKeychain = syncWithICloudKeychain && Self.supportsICloudKeychain
    }

    private func query(_ l: Login? = nil, dataProtection: Bool? = nil) -> [CFString: Any] {
        let useDP = (dataProtection ?? syncWithICloudKeychain) && Self.supportsICloudKeychain
        var q: [CFString: Any] = [kSecClass: kSecClassInternetPassword, kSecAttrCreator: Self.maker]
        if useDP {
            q[kSecUseDataProtectionKeychain] = true
            q[kSecAttrSynchronizable] = true
        }
        if let l {
            q[kSecAttrServer] = l.site
            q[kSecAttrAccount] = l.user
        }
        return q
    }

    func all() -> [Login] {
        var found: Set<Login> = []
        let modes = syncWithICloudKeychain ? [true, false] : [false]
        for dp in modes {
            var out: CFTypeRef?
            SecItemCopyMatching(
                query(dataProtection: dp).merging([kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true]) { a, _ in a } as CFDictionary, &out)
            for a in out as? [[CFString: Any]] ?? [] {
                guard let s = a[kSecAttrServer] as? String, let u = a[kSecAttrAccount] as? String else { continue }
                found.insert(Login(site: s, user: u))
            }
        }
        return found.sorted { ($0.site, $0.user) < ($1.site, $1.user) }
    }

    func password(_ l: Login) -> String? {
        let modes = syncWithICloudKeychain ? [true, false] : [false]
        for dp in modes {
            var out: CFTypeRef?
            let status = SecItemCopyMatching(query(l, dataProtection: dp).merging([kSecReturnData: true]) { a, _ in a } as CFDictionary, &out)
            if status == errSecSuccess, let data = out as? Data { return String(decoding: data, as: UTF8.self) }
        }
        return nil
    }

    func save(_ l: Login, _ password: String) -> Bool {
        let data = Data(password.utf8)
        let q = query(l)
        let changed = SecItemUpdate(q as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard changed == errSecItemNotFound else { return changed == errSecSuccess }
        return SecItemAdd(q.merging([kSecValueData: data, kSecAttrLabel: "\(l.site) (Tern)"]) { a, _ in a } as CFDictionary, nil) == errSecSuccess
    }

    func remove(_ l: Login) {
        SecItemDelete(query(l, dataProtection: false) as CFDictionary)
        if Self.supportsICloudKeychain { SecItemDelete(query(l, dataProtection: true) as CFDictionary) }
    }

    // MARK: iCloud Password Vault Key (kept only in this Mac's Keychain)

    private static var syncKeyQuery: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: syncKeyService, kSecAttrAccount: syncKeyAccount]
    }

    static func loadSyncKey() -> SymmetricKey? {
        var out: CFTypeRef?
        let status = SecItemCopyMatching(syncKeyQuery.merging([kSecReturnData: true]) { a, _ in a } as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data, data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    @discardableResult static func saveSyncKey(_ key: SymmetricKey) -> Bool {
        let data = key.withUnsafeBytes { Data($0) }
        let updated = SecItemUpdate(syncKeyQuery as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard updated == errSecItemNotFound else { return updated == errSecSuccess }
        var attrs = syncKeyQuery
        attrs[kSecValueData] = data
        attrs[kSecAttrLabel] = "Tern iCloud Password Sync Key"
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }

    static func removeSyncKey() {
        SecItemDelete(syncKeyQuery as CFDictionary)
    }
}
