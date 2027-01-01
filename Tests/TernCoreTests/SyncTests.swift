import CryptoKit
import Foundation
import TernCore
import Testing

struct SyncTests {
    @Test func twoDevicesConvergeOnSpacesTabsAndDeletions() throws {
        let cloudFolder = try TemporaryFolder()
        let cloud = try SyncDirectory(root: cloudFolder.url)
        let t0 = Date.now.addingTimeInterval(-600)

        // Mac A sets up a Space and two pinned tabs.
        var macA = BrowserState()
        let homeID = macA.current
        let tabA = macA.openTab("https://apple.com", title: "Apple", in: homeID, select: true)!
        macA.togglePin(tabA)
        let tabDelete = macA.openTab("https://temporary.example", title: "Temp", in: homeID)!
        macA.togglePin(tabDelete)
        var metaA = SyncMetadata(deviceID: "mac-a", updatedAt: t0.addingTimeInterval(10))

        // Sync Mac A -> iCloud.
        let stepA1 = try cloud.syncState(local: macA, metadata: metaA)
        macA = stepA1.state
        metaA = stepA1.metadata

        // Brand-new Mac B (fresh default Home) pulls from iCloud without creating a duplicate Home Space.
        var macB = BrowserState()
        macB.settings.downloadFolder = "/Users/b/CustomDownloads"
        var metaB = SyncMetadata(deviceID: "mac-b", updatedAt: t0)
        let stepB1 = try cloud.syncState(local: macB, metadata: metaB)
        #expect(stepB1.localChanged)
        #expect(stepB1.state.spaces.count == 1)
        #expect(stepB1.state.items[tabA]?.tab?.url == "https://apple.com")
        #expect(stepB1.state.items[tabDelete] != nil)
        #expect(stepB1.state.settings.downloadFolder == "/Users/b/CustomDownloads", "machine-specific download folder stays local")
        macB = stepB1.state
        metaB = stepB1.metadata

        // Mac B adds a Work Space while Mac A deletes `tabDelete`.
        let workID = macB.add(Space(title: "Work", icon: "briefcase"))
        let tabB = macB.openTab("https://github.com", title: "GitHub", in: workID, select: true)!
        macB.togglePin(tabB)
        metaB.updatedAt = Date.now.addingTimeInterval(1)

        let beforeDelete = macA
        macA.discard(tabDelete)
        let deleteTime = Date.now.addingTimeInterval(2)
        metaA.updatedAt = deleteTime
        metaA.recordDeletions(from: beforeDelete, to: macA, at: deleteTime)

        // Both sync through iCloud and converge.
        let stepB2 = try cloud.syncState(local: macB, metadata: metaB)
        macB = stepB2.state
        metaB = stepB2.metadata
        let stepA2 = try cloud.syncState(local: macA, metadata: metaA)
        macA = stepA2.state
        metaA = stepA2.metadata
        let stepB3 = try cloud.syncState(local: macB, metadata: metaB)
        macB = stepB3.state

        #expect(macA.spaces.count == 2 && macB.spaces.count == 2)
        #expect(macA.items[tabA] != nil && macA.items[tabB] != nil && macA.items[tabDelete] == nil)
        #expect(macB.items[tabA] != nil && macB.items[tabB] != nil && macB.items[tabDelete] == nil)
    }

    @Test func historyAndNotesSyncPerDeviceWithoutConflicts() throws {
        let cloudFolder = try TemporaryFolder()
        let cloud = try SyncDirectory(root: cloudFolder.url)
        let folderA = try TemporaryFolder(), folderB = try TemporaryFolder()
        let historyA = try History(folder: folderA.url), historyB = try History(folder: folderB.url)
        let t0 = Date.now.addingTimeInterval(-600)

        historyA.visit("https://swift.org", title: "Swift", at: t0)
        historyA.visit("https://example.com/old", title: "Old", at: t0.addingTimeInterval(10))
        historyA.setNote("note-1", "<p>Draft from Mac A</p>", updatedAt: t0)

        historyB.visit("https://swift.org", title: "Swift.org", at: t0.addingTimeInterval(50))
        historyB.visit("https://developer.apple.com", title: "Apple Developer", at: t0.addingTimeInterval(60))
        historyB.setNote("note-1", "<p>Updated on Mac B</p>", updatedAt: t0.addingTimeInterval(50))

        try cloud.syncHistory(historyA, deviceID: "mac-a")
        try cloud.syncNotes(historyA)
        try cloud.syncHistory(historyB, deviceID: "mac-b")
        try cloud.syncNotes(historyB)
        try cloud.syncHistory(historyA, deviceID: "mac-a")
        try cloud.syncNotes(historyA)

        #expect(historyA.page("https://developer.apple.com")?.title == "Apple Developer")
        #expect(historyA.page("https://swift.org")?.title == "Swift.org")
        #expect(historyB.page("https://example.com/old")?.title == "Old")
        #expect(historyA.note("note-1") == "<p>Updated on Mac B</p>")
        #expect(cloud.peerDeviceCount(excluding: "mac-a") == 1)

        // Deletion tombstone propagates from Mac A to Mac B.
        historyA.forget("https://example.com/old", at: t0.addingTimeInterval(200))
        try cloud.syncHistory(historyA, deviceID: "mac-a")
        try cloud.syncHistory(historyB, deviceID: "mac-b")
        #expect(historyB.page("https://example.com/old") == nil)
    }

    @Test func encryptedPasswordVaultProtectsAndMergesAcrossDevices() throws {
        let cloudFolder = try TemporaryFolder()
        let cloud = try SyncDirectory(root: cloudFolder.url)
        let t0 = Date.now.addingTimeInterval(-600)

        // Test random 256-bit key round-trip formatting.
        let randomKey = EncryptedVault.generateKey()
        let formatted = EncryptedVault.format(randomKey)
        #expect(try EncryptedVault.parseKey(formatted) == randomKey)

        // Test PBKDF2 passphrase derivation and AES-256-GCM encryption.
        let kdf = PasswordEnvelope.KDF(salt: EncryptedVault.randomSalt(), iterations: 120_000)
        let key = try EncryptedVault.deriveKey(passphrase: "correct-horse-battery-staple", salt: kdf.salt, iterations: kdf.iterations)
        let wrongKey = try EncryptedVault.deriveKey(passphrase: "wrong-passphrase", salt: kdf.salt, iterations: kdf.iterations)

        let macA = [
            SyncedLogin(site: "github.com", user: "mark", password: "secret-a-password", updatedAt: t0.addingTimeInterval(100)),
            SyncedLogin(site: "old.example", user: "mark", password: nil, updatedAt: t0.addingTimeInterval(200), deleted: true),
        ]
        let macB = [
            SyncedLogin(site: "github.com", user: "mark", password: "newer-b-password", updatedAt: t0.addingTimeInterval(150)),
            SyncedLogin(site: "old.example", user: "mark", password: "stale-password", updatedAt: t0.addingTimeInterval(50)),
            SyncedLogin(site: "icloud.com", user: "mark@icloud.com", password: "apple-pass", updatedAt: t0.addingTimeInterval(160)),
        ]

        _ = try cloud.syncPasswords(local: macA, key: key, kdf: kdf)

        // Verify the on-disk file in iCloud Drive is encrypted and never holds plaintext passwords.
        let raw = try Data(contentsOf: cloudFolder.file("passwords.vault"))
        let rawText = String(decoding: raw, as: UTF8.self)
        #expect(!rawText.contains("secret-a-password"))
        #expect(!rawText.contains("github.com"))
        #expect(throws: EncryptedVault.Failure.self) { _ = try EncryptedVault.open(raw, key: wrongKey) }

        // Mac B syncs and merges.
        let resB = try cloud.syncPasswords(local: macB, key: key, kdf: kdf)
        let byKey = Dictionary(uniqueKeysWithValues: resB.merged.map { ($0.key, $0) })
        #expect(byKey["github.com\nmark"]?.password == "newer-b-password")
        #expect(byKey["old.example\nmark"]?.deleted == true && byKey["old.example\nmark"]?.password == nil)
        #expect(byKey["icloud.com\nmark@icloud.com"]?.password == "apple-pass")
    }

    @Test func safariHistoryAndBookmarksImportCleanly() throws {
        let folder = try TemporaryFolder()
        let safariDB = folder.file("History.db")
        try Database(file: safariDB).execute(
            """
            CREATE TABLE history_items (id INTEGER PRIMARY KEY AUTOINCREMENT, url TEXT NOT NULL UNIQUE, visit_count INTEGER NOT NULL);
            CREATE TABLE history_visits (id INTEGER PRIMARY KEY AUTOINCREMENT, history_item INTEGER NOT NULL, visit_time REAL NOT NULL, title TEXT NULL);
            INSERT INTO history_items VALUES (1, 'https://webkit.org/', 4), (2, 'https://swift.org/', 2), (3, 'about:blank', 1);
            INSERT INTO history_visits VALUES (1, 1, 757382400.0, 'WebKit'), (2, 2, 757382500.0, 'Swift.org'), (3, 3, 757382600.0, 'Blank');
            """)

        let history = try History(folder: nil)
        #expect(history.addFromSafari(file: safariDB) == 2)
        let webkit = try #require(history.page("https://webkit.org/"))
        #expect(webkit.title == "WebKit" && webkit.count == 4 && webkit.last == .at(757_382_400 + 978_307_200))

        // Safari Bookmarks.plist import & idempotency.
        let plist: [String: Any] = [
            "WebBookmarkType": "WebBookmarkTypeList",
            "Children": [
                [
                    "WebBookmarkType": "WebBookmarkTypeList",
                    "Title": "BookmarksBar",
                    "Children": [
                        [
                            "WebBookmarkType": "WebBookmarkTypeLeaf",
                            "URLString": "https://webkit.org/",
                            "URIDictionary": ["title": "WebKit"],
                        ]
                    ],
                ],
                [
                    "WebBookmarkType": "WebBookmarkTypeList",
                    "Title": "com.apple.ReadingList",
                    "Children": [
                        [
                            "WebBookmarkType": "WebBookmarkTypeLeaf",
                            "URLString": "https://developer.apple.com/",
                            "URIDictionary": ["title": "Apple Developer"],
                        ]
                    ],
                ],
            ],
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        var state = BrowserState()
        let report1 = try SafariImport(plistData).merge(into: &state)
        #expect(report1.tabs == 2 && report1.folders == 2)
        let report2 = try SafariImport(plistData).merge(into: &state)
        #expect(report2.tabs == 0, "importing Safari bookmarks twice does not duplicate tabs")
    }
}
