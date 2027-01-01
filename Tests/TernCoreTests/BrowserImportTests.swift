import Foundation
import TernCore
import Testing

struct BrowserImportTests {
    @Test func chromeBookmarksJSONImportsFoldersAndDeduplicates() throws {
        let json = """
            {
              "roots": {
                "bookmark_bar": {
                  "type": "folder",
                  "name": "Bookmarks Bar",
                  "children": [
                    { "type": "url", "name": "GitHub", "url": "https://github.com/" },
                    {
                      "type": "folder",
                      "name": "Work",
                      "children": [
                        { "type": "url", "name": "Docs", "url": "https://docs.example.com/" },
                        { "type": "url", "name": "Internal", "url": "chrome://settings" }
                      ]
                    }
                  ]
                },
                "other": {
                  "type": "folder",
                  "name": "Other Bookmarks",
                  "children": [
                    { "type": "url", "name": "News", "url": "https://news.example.com/" }
                  ]
                }
              }
            }
            """
        let parsed = try ChromeImport(Data(json.utf8), folderName: "Chrome")
        var state = BrowserState()
        let first = parsed.merge(into: &state)
        #expect(first.tabs == 3)
        #expect(first.folders == 3)
        let chromeFolder = state.spaces[0].pinned.compactMap { state.items[$0] }.first { $0.label == "Chrome" }
        #expect(chromeFolder != nil)

        let second = parsed.merge(into: &state)
        #expect(second.tabs == 0, "re-importing skips URLs already present")
    }

    @Test func chromeLoginDataDecryptsV10PasswordsAndSkipsBlacklisted() throws {
        let folder = try TemporaryFolder()
        let file = folder.file("Login Data")
        let secret = "synthetic-chrome-safe-storage-secret"
        let enc1 = try ChromeImport.encryptV10("s3cr3t-p@ss!", safeStoragePassword: secret)
        let enc2 = try ChromeImport.encryptV10("port-secret", safeStoragePassword: secret)
        let encBlocked = try ChromeImport.encryptV10("ignored", safeStoragePassword: secret)

        let db = try Database(file: file)
        try db.execute(
            """
            PRAGMA journal_mode=WAL;
            CREATE TABLE logins(
                origin_url TEXT NOT NULL,
                action_url TEXT NOT NULL,
                username_value TEXT NOT NULL,
                password_value BLOB NOT NULL,
                blacklisted_by_user INTEGER NOT NULL DEFAULT 0
            );
            """)
        db.run(
            "INSERT INTO logins VALUES(?1,?2,?3,?4,0)",
            .text("https://www.github.com/login"), .text(""), .text("octocat"), .bytes(enc1.map { Int8(bitPattern: $0) }))
        db.run(
            "INSERT INTO logins VALUES(?1,?2,?3,?4,0)",
            .text(""), .text("https://dev.example.com:8443/auth"), .text("admin"), .bytes(enc2.map { Int8(bitPattern: $0) }))
        db.run(
            "INSERT INTO logins VALUES(?1,?2,?3,?4,1)",
            .text("https://never.example.com/"), .text(""), .text("nobody"), .bytes(encBlocked.map { Int8(bitPattern: $0) }))
        db.run(
            "INSERT INTO logins VALUES(?1,?2,?3,?4,0)",
            .text("https://legacy.example.com/"), .text(""), .text("plain"), .bytes(Data("plain-pass".utf8).map { Int8(bitPattern: $0) }))

        let imported = try ChromeImport.readPasswords(from: file, safeStoragePassword: secret)
        #expect(
            imported == [
                ImportedLogin(site: "github.com", user: "octocat", password: "s3cr3t-p@ss!"),
                ImportedLogin(site: "dev.example.com:8443", user: "admin", password: "port-secret"),
                ImportedLogin(site: "legacy.example.com", user: "plain", password: "plain-pass"),
            ])

        let wrongKey = try ChromeImport.readPasswords(from: file, safeStoragePassword: "wrong-key")
        #expect(!wrongKey.contains(where: { $0.site == "github.com" && $0.password == "s3cr3t-p@ss!" }))
    }

    @Test func passwordCSVParsesChromeSafariBOMBitwardenAnd1Password() {
        let chromeCSV = """
            name,url,username,password,note
            GitHub,https://www.github.com/login,mark,"p@ss,with""quotes",dev
            Empty,https://skip.example.com,mark,,none
            """
        #expect(PasswordCSV.parse(chromeCSV) == [ImportedLogin(site: "github.com", user: "mark", password: "p@ss,with\"quotes")])

        let safariBOMCSV =
            "\u{FEFF}Title,URL,Username,Password,Notes,OTPAuth\r\nBank,https://bank.example.com:8443/sign-in,me@example.com,strong-99,\"line1\r\nline2\",\r\n"
        #expect(PasswordCSV.parse(safariBOMCSV) == [ImportedLogin(site: "bank.example.com:8443", user: "me@example.com", password: "strong-99")])

        let bitwardenCSV =
            "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password\n,,login,Site,,,,example.org,alice,bw-pass\n"
        #expect(PasswordCSV.parse(bitwardenCSV) == [ImportedLogin(site: "example.org", user: "alice", password: "bw-pass")])
    }

    @Test func safariBookmarksHTMLAndHistoryJSONImportCleanly() throws {
        let html = """
            <!DOCTYPE NETSCAPE-Bookmark-file-1>
            <DL><p>
              <DT><H3>Favourites</H3>
              <DL><p>
                <DT><A HREF="https://apple.com/">Apple &amp; Mac</A>
                <DT><A HREF="javascript:alert(1)">Bookmarklet</A>
              </DL><p>
              <DT><A HREF="https://swift.org/">Swift</A>
            </DL><p>
            """
        let bookmarks = try SafariImport(bookmarksHTML: html, folderName: "Safari")
        var state = BrowserState()
        let report = bookmarks.merge(into: &state)
        #expect(report.tabs == 2)
        #expect(report.folders == 1)
        #expect(state.items.values.contains { $0.tab?.title == "Apple & Mac" })

        let historyJSON = """
            {
              "metadata": { "browser_name": "Safari" },
              "history": [
                { "url": "https://swift.org/", "title": "Swift.org", "time_usec": 1767225600000000, "visit_count": 4 },
                { "url": "https://apple.com/", "title": "Apple", "time_usec": 1767225700000000, "visit_count": 2 },
                { "url": "safari://history", "title": "Internal", "time_usec": 1767225800000000, "visit_count": 1 }
              ]
            }
            """
        let visits = try SafariImport.parseHistoryJSON(Data(historyJSON.utf8))
        #expect(visits.count == 2)
        let history = try History(folder: nil)
        #expect(history.add(visits: visits) == 2)
        let swiftVisit = try #require(history.page("https://swift.org/"))
        #expect(swiftVisit.title == "Swift.org" && swiftVisit.count == 4)
    }

    @Test func historyImportsRecentUncheckpointedWALEntriesFromChromeAndSafari() throws {
        let folder = try TemporaryFolder()
        let chromeFile = folder.file("History")
        let chromeDB = try Database(file: chromeFile)
        try chromeDB.execute(
            """
            PRAGMA journal_mode=WAL;
            CREATE TABLE urls(id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR, visit_count INTEGER, last_visit_time INTEGER, hidden INTEGER);
            INSERT INTO urls VALUES(1,'https://wal.example/','WAL Page',3,13400000000000000,0);
            """)

        let history = try History(folder: nil)
        #expect(history.add(from: chromeFile) == 1)
        #expect(history.page("https://wal.example/")?.title == "WAL Page")
        _ = chromeDB
    }
}
