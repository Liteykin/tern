import CommonCrypto
import Foundation

/// A website credential extracted from another browser or exported CSV file.
package struct ImportedLogin: Equatable, Hashable, Sendable {
    package var site: String
    package var user: String
    package var password: String

    package init(site: String, user: String, password: String) {
        self.site = site
        self.user = user
        self.password = password
    }

    /// Normalizes a login URL into the site identifier Tern stores in its Keychain.
    package static func normalizedSite(from rawURL: String) -> String? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: candidate), let rawHost = url.host, !rawHost.isEmpty else { return nil }
        let host = rawHost.lowercased().replacingOccurrences(of: "www.", with: "", options: .anchored)
        guard !host.isEmpty else { return nil }
        if let port = url.port, port != 0, port != 443, port != 80 {
            return "\(host):\(port)"
        }
        return host
    }
}

/// Reads bookmarks and passwords from Chromium-based browsers (Chrome, Arc, Brave, Edge) without modifying their files.
package struct ChromeImport {
    package struct Report: Equatable, Sendable {
        package var tabs = 0, folders = 0
        package init(tabs: Int = 0, folders: Int = 0) { (self.tabs, self.folders) = (tabs, folders) }
    }
    package struct Failure: LocalizedError {
        package let errorDescription: String?
        package init(errorDescription: String?) { self.errorDescription = errorDescription }
    }

    private let folderName: String
    private var rootItems: [String] = []
    private var items: [String: Item] = [:]
    private var report = Report()

    /// Parses a Chromium `Bookmarks` JSON file (`roots.bookmark_bar`, `roots.other`, `roots.synced`).
    package init(_ data: Data, folderName: String = "Chrome") throws {
        self.folderName = folderName
        let file = try JSON(parsing: data)
        guard file.roots.object != nil else {
            throw Failure(errorDescription: "This file does not look like \(folderName) bookmarks.")
        }
        let sections: [(key: String, title: String)] = [
            ("bookmark_bar", "Bookmarks Bar"),
            ("other", "Other Bookmarks"),
            ("synced", "Mobile Bookmarks"),
        ]
        for section in sections {
            let node = file.roots[section.key]
            guard node.object != nil else { continue }
            if let id = convert(node, fallbackTitle: section.title) {
                rootItems.append(id)
            }
        }
        if report.tabs == 0 {
            throw Failure(errorDescription: "No bookmarks were found in \(folderName).")
        }
    }

    private mutating func convert(_ node: JSON, fallbackTitle: String? = nil) -> String? {
        let kind = node.type.string ?? ""
        if kind == "url" {
            guard let url = node.url.string, url.hasPrefix("http://") || url.hasPrefix("https://") else { return nil }
            let title = node.name.string ?? ""
            let item = Item(url: url, title: title, home: url)
            items[item.id] = item
            report.tabs += 1
            return item.id
        }
        if let children = node.children.array {
            let converted = children.compactMap { convert($0) }
            guard !converted.isEmpty else { return nil }
            let rawName = node.name.string ?? ""
            let name = rawName.isEmpty ? (fallbackTitle ?? "Folder") : rawName
            let folder = Item(.folder(.init(children: converted, open: false)), name: name)
            items[folder.id] = folder
            report.folders += 1
            return folder.id
        }
        return nil
    }

    /// Merges bookmarks into a pinned folder named after the browser in the current Space, skipping URLs already present.
    package func merge(into state: inout BrowserState) -> Report {
        guard !rootItems.isEmpty else { return Report() }
        let existingURLs = Set(state.items.values.compactMap { $0.tab?.home ?? $0.tab?.url })
        var freshItems: [String: Item] = [:]
        var freshReport = Report()

        func prune(_ id: String) -> String? {
            guard var item = items[id] else { return nil }
            if let tab = item.tab {
                guard !existingURLs.contains(tab.url) else { return nil }
                freshItems[id] = item
                freshReport.tabs += 1
                return id
            }
            if var folder = item.folder {
                folder.children = folder.children.compactMap(prune)
                guard !folder.children.isEmpty else { return nil }
                item.folder = folder
                freshItems[id] = item
                freshReport.folders += 1
                return id
            }
            return nil
        }

        let top = rootItems.compactMap(prune)
        guard !top.isEmpty else { return Report() }
        for (id, item) in freshItems { state.items[id] = item }
        let container = Item(.folder(.init(children: top, open: true)), name: folderName)
        state.items[container.id] = container
        state.edit(space: state.current) { $0.pinned.append(container.id) }
        state.repair()
        return freshReport
    }

    // MARK: Chromium Login Data (macOS v10 AES-128-CBC)

    /// Reads and decrypts logins from a Chromium `Login Data` SQLite database using the user's macOS Safe Storage password.
    package static func readPasswords(from file: URL, safeStoragePassword: String) throws -> [ImportedLogin] {
        let key = try deriveKey(from: safeStoragePassword)
        return try Database.withReadableCopy(of: file) { db in
            var logins: [ImportedLogin] = []
            var seen: Set<String> = []
            db.each(
                """
                SELECT COALESCE(origin_url, ''), COALESCE(action_url, ''), COALESCE(username_value, ''), password_value
                FROM logins
                WHERE COALESCE(blacklisted_by_user, 0) = 0
                """
            ) { row in
                let rawURL = row.text(0).isEmpty ? row.text(1) : row.text(0)
                guard let site = ImportedLogin.normalizedSite(from: rawURL) else { return }
                let user = row.text(2)
                let rawBytes = row.bytes(3)
                guard rawBytes.count > 0 else { return }
                let blob = Data(rawBytes)
                guard let password = decryptBlob(blob, key: key), !password.isEmpty else { return }
                let dedupeKey = "\(site)\n\(user)"
                if seen.insert(dedupeKey).inserted {
                    logins.append(ImportedLogin(site: site, user: user, password: password))
                }
            }
            return logins
        }
    }

    /// Derives Chromium's 16-byte macOS AES-128-CBC key (PBKDF2-HMAC-SHA1, salt `"saltysalt"`, 1003 rounds).
    package static func deriveKey(from safeStoragePassword: String) throws -> Data {
        let passwordBytes = Array(safeStoragePassword.utf8)
        let salt = Array("saltysalt".utf8)
        var key = [UInt8](repeating: 0, count: kCCKeySizeAES128)
        let status = passwordBytes.withUnsafeBytes { passBuf in
            salt.withUnsafeBytes { saltBuf in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passBuf.baseAddress?.assumingMemoryBound(to: Int8.self),
                    passwordBytes.count,
                    saltBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                    1003,
                    &key,
                    key.count)
            }
        }
        guard status == kCCSuccess else { throw Failure(errorDescription: "Could not derive decryption key.") }
        return Data(key)
    }

    /// Encrypts a password in Chromium macOS `v10` format (used in tests to verify decryption against authentic ciphertext).
    package static func encryptV10(_ plaintext: String, safeStoragePassword: String) throws -> Data {
        let key = try deriveKey(from: safeStoragePassword)
        let input = Data(plaintext.utf8)
        let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
        var out = Data(count: input.count + kCCBlockSizeAES128)
        var outLen = 0
        let status = out.withUnsafeMutableBytes { outBuf in
            input.withUnsafeBytes { inBuf in
                key.withUnsafeBytes { keyBuf in
                    iv.withUnsafeBytes { ivBuf in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBuf.baseAddress, key.count,
                            ivBuf.baseAddress,
                            inBuf.baseAddress, input.count,
                            outBuf.baseAddress, outBuf.count,
                            &outLen)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw Failure(errorDescription: "Encryption failed.") }
        var result = Data("v10".utf8)
        result.append(out.prefix(outLen))
        return result
    }

    private static func decryptBlob(_ blob: Data, key: Data) -> String? {
        let v10 = Data("v10".utf8)
        guard blob.starts(with: v10) else {
            return String(data: blob, encoding: .utf8)
        }
        let ciphertext = Data(blob.dropFirst(3))
        guard !ciphertext.isEmpty, ciphertext.count % kCCBlockSizeAES128 == 0 else { return nil }
        let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
        var out = Data(count: ciphertext.count + kCCBlockSizeAES128)
        var outLen = 0
        let status = out.withUnsafeMutableBytes { outBuf in
            ciphertext.withUnsafeBytes { inBuf in
                key.withUnsafeBytes { keyBuf in
                    iv.withUnsafeBytes { ivBuf in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBuf.baseAddress, key.count,
                            ivBuf.baseAddress,
                            inBuf.baseAddress, ciphertext.count,
                            outBuf.baseAddress, outBuf.count,
                            &outLen)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return String(data: out.prefix(outLen), encoding: .utf8)
    }
}

/// Parses password CSV exports from Chrome, Safari / Apple Passwords, Arc, 1Password, Bitwarden, and Firefox.
package enum PasswordCSV {
    package static func parse(_ rawText: String) -> [ImportedLogin] {
        // Strip leading UTF-8 BOM that Safari, Firefox, and Excel often prepend to CSV exports.
        let text = rawText.hasPrefix("\u{FEFF}") ? String(rawText.dropFirst()) : rawText
        let rows = table(text)
        guard let head = rows.first?.map({ $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }) else { return [] }
        func column(_ names: [String]) -> Int? { head.firstIndex { names.contains($0) } }
        guard let urlCol = column(["url", "website", "login_uri", "origin", "site"]),
            let userCol = column(["username", "login_username", "user name", "user", "email"]),
            let passCol = column(["password", "login_password"])
        else { return [] }

        var logins: [ImportedLogin] = []
        var seen: Set<String> = []
        for row in rows.dropFirst() {
            guard row.count > max(urlCol, userCol, passCol) else { continue }
            let password = row[passCol]
            guard !password.isEmpty else { continue }
            // Apple Passwords can export comma- or space-separated URLs in one cell; pick the first valid host.
            let rawCell = row[urlCol]
            let firstURL = rawCell.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? rawCell
            guard let site = ImportedLogin.normalizedSite(from: firstURL) else { continue }
            let user = row[userCol]
            let key = "\(site)\n\(user)"
            if seen.insert(key).inserted {
                logins.append(ImportedLogin(site: site, user: user, password: password))
            }
        }
        return logins
    }

    /// Splits RFC-4180 comma-separated text, handling quoted commas, escaped quotes, and embedded newlines.
    package static func table(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], cell = "", quoted = false
        let all = Array(text.replacingOccurrences(of: "\r\n", with: "\n"))
        var i = 0
        while i < all.count {
            let c = all[i]
            if quoted {
                if c == "\"" {
                    if i + 1 < all.count, all[i + 1] == "\"" {
                        cell.append(c)
                        i += 1
                    } else {
                        quoted = false
                    }
                } else {
                    cell.append(c)
                }
            } else if c == "\"" {
                quoted = true
            } else if c == "," {
                row.append(cell)
                cell = ""
            } else if c == "\n" {
                rows.append(row + [cell])
                (row, cell) = ([], "")
            } else {
                cell.append(c)
            }
            i += 1
        }
        if !cell.isEmpty || !row.isEmpty { rows.append(row + [cell]) }
        return rows
    }
}
