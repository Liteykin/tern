import AppKit
import AuthenticationServices
import LocalAuthentication
import Security
import SwiftUI
import TernCore
import WebKit

/// Offers to save logins, and fills them after Touch ID or the Mac's password.
@MainActor @Observable final class Passwords: NSObject, WKScriptMessageHandler {
    static let shared = Passwords()
    @ObservationIgnored var vault: any Vault = Keychain()
    /// Asks for Touch ID. Replaced in the self-test, which has no finger.
    @ObservationIgnored var unlock: (String) async -> Bool = { reason in
        let c = LAContext()
        c.touchIDAuthenticationAllowableReuseDuration = 60
        return (try? await c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
    /// What Settings lists. Nothing is read from the Keychain until the Mac's owner has unlocked it, and it locks itself again.
    private(set) var list: [Login]?
    @ObservationIgnored private var locking: Task<Void, Never>?
    func open() async {
        guard list == nil, await unlock("show your saved passwords") else { return }
        list = vault.all()
        locking = Task { [weak self] in if (try? await Task.sleep(for: .seconds(300))) != nil { self?.lock() } }
    }
    func lock() {
        locking?.cancel()
        list = nil
    }
    func delete(_ l: Login) {
        vault.remove(l)
        recordChange(for: l, deleted: true)
        refresh()
        if !Core.isTrial { ICloudSync.shared.schedulePasswordSync() }
    }
    func refresh() { if list != nil { list = vault.all() } }

    /// Configures whether the local Keychain also uses Apple's native iCloud Keychain when entitled.
    func applySyncPreference(_ enabled: Bool) {
        guard vault is Keychain else { return }
        vault = Keychain(syncWithICloudKeychain: enabled)
    }

    // MARK: Sync metadata (timestamps & tombstones only — never stores passwords on disk)

    private struct LoginStamp: Codable {
        var updatedAt: Date
        var deleted: Bool
    }

    private var stampsFile: URL { Core.folder.appending(path: "password-sync.json") }

    private func loadStamps() -> [String: LoginStamp] {
        guard let data = try? Data(contentsOf: stampsFile), let map = try? JSONDecoder().decode([String: LoginStamp].self, from: data) else { return [:] }
        return map
    }

    private func saveStamps(_ stamps: [String: LoginStamp]) {
        guard !Core.isTrial else { return }
        try? FileManager.default.createDirectory(at: Core.folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(stamps) { try? data.write(to: stampsFile, options: .atomic) }
    }

    private func recordChange(for login: Login, deleted: Bool, at date: Date = .now) {
        guard !Core.isTrial else { return }
        var stamps = loadStamps()
        stamps[login.id] = LoginStamp(updatedAt: date, deleted: deleted)
        saveStamps(stamps)
    }

    /// Exports local logins plus deletion tombstones for end-to-end encrypted iCloud sync.
    func syncedRecords() -> [SyncedLogin] {
        let stamps = loadStamps()
        var records: [SyncedLogin] = []
        var seen: Set<String> = []
        for login in vault.all() {
            seen.insert(login.id)
            guard let pass = vault.password(login) else { continue }
            let updatedAt = stamps[login.id]?.updatedAt ?? Date(timeIntervalSince1970: 1)
            records.append(SyncedLogin(site: login.site, user: login.user, password: pass, updatedAt: updatedAt, deleted: false))
        }
        for (key, stamp) in stamps where stamp.deleted && !seen.contains(key) {
            let parts = key.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 else { continue }
            records.append(SyncedLogin(site: parts[0], user: parts[1], password: nil, updatedAt: stamp.updatedAt, deleted: true))
        }
        return records
    }

    /// Applies merged logins coming from iCloud into the local Keychain.
    func applySyncedRecords(_ merged: [SyncedLogin]) {
        var stamps = loadStamps()
        for record in merged {
            let login = Login(site: record.site, user: record.user)
            if record.deleted {
                if vault.password(login) != nil { vault.remove(login) }
                stamps[login.id] = LoginStamp(updatedAt: record.updatedAt, deleted: true)
            } else if let pass = record.password {
                if vault.password(login) != pass { _ = vault.save(login, pass) }
                stamps[login.id] = LoginStamp(updatedAt: record.updatedAt, deleted: false)
            }
        }
        saveStamps(stamps)
        refresh()
    }

    @ObservationIgnored private var held: (tab: String, login: Login, password: String, at: Date)?
    @ObservationIgnored private var field: (tab: String, frame: WKFrameInfo, site: String)?
    private var never: [String] {
        get { Core.defaults.stringArray(forKey: "neverSaveLogins") ?? [] }
        set { Core.defaults.set(newValue, forKey: "neverSaveLogins") }
    }

    /// Runs apart from the page's own scripts, which cannot see or call it.
    static let script = WKUserScript(
        source: """
            (() => {
              const kind = (e, ...t) => e instanceof HTMLInputElement && t.includes(e.type);
              const pass = () => [...document.querySelectorAll('input[type=password]')].filter(e => e.offsetParent);
              const near = p => [...(p.form || document).querySelectorAll('input')].filter(e => kind(e, 'text', 'email', 'tel') && e.offsetParent && e.compareDocumentPosition(p) & 4).pop();
              const wants = e => kind(e, 'password') || (kind(e, 'text', 'email', 'tel') && (/username|email/.test(e.autocomplete) || pass().some(p => near(p) === e)));
              const say = m => webkit.messageHandlers.ternLogin.postMessage(m);
              document.addEventListener('focusin', e => { if (!wants(e.target)) return; const r = e.target.getBoundingClientRect();
                say({ kind: 'focus', x: r.left, y: r.bottom, fresh: e.target.autocomplete === 'new-password' }); }, true);
              document.addEventListener('focusout', e => { if (wants(e.target)) say({ kind: 'blur' }); }, true);
              const sent = () => { const p = pass().find(e => e.value); if (p) say({ kind: 'sent', user: near(p)?.value || '', password: p.value }); };
              addEventListener('submit', sent, true);
              addEventListener('keydown', e => { if (e.key === 'Enter' && kind(e.target, 'password')) sent(); }, true);
              addEventListener('click', e => { if (e.target.closest?.('button, input[type=submit], [role=button]')) sent(); }, true);
            })()
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)

    /// The site a login belongs to, as WebKit reports it. The page has no say in this.
    private static func site(_ f: WKFrameInfo) -> String? {
        let o = f.securityOrigin
        guard o.protocol == "https" || ["localhost", "127.0.0.1"].contains(o.host), !o.host.isEmpty else { return nil }
        let host = o.host.replacingOccurrences(of: "www.", with: "", options: .anchored)
        return o.port == 0 || o.port == 443 ? host : "\(host):\(o.port)"
    }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let web = m.webView, let tab = (web.navigationDelegate as? WebTab), let win = tab.window, tab.core?.isPrivate == false,
            let body = m.body as? [String: Any], let site = Self.site(m.frameInfo)
        else { return }
        switch body["kind"] as? String {
        case "focus":
            let known = vault.all().filter { $0.site == site }, fresh = body["fresh"] as? Bool == true
            guard !known.isEmpty || fresh else { return }
            field = (tab.id, m.frameInfo, site)
            var at: CGPoint?
            if m.frameInfo.isMainFrame, let x = body["x"] as? Double, let y = body["y"] as? Double, let root = web.window?.contentView {
                let p = web.convert(NSPoint(x: x * web.pageZoom, y: y * web.pageZoom), to: nil)
                at = CGPoint(x: p.x, y: root.bounds.height - p.y)
            }
            win.login = LoginCard(kind: .choose(known, canSuggest: fresh), tab: tab.id, at: at)
        case "blur":
            // The click that picks an account also takes the focus, so let it land first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { if case .choose = win.login?.kind, win.login?.tab == tab.id { win.login = nil } }
        case "sent":
            guard let p = body["password"] as? String, let u = body["user"] as? String, !p.isEmpty, !never.contains(site) else { return }
            held = (tab.id, Login(site: site, user: u), p, Date())
            // Sites that sign in without loading a page: the field going away is the sign.
            Task {
                try? await Task.sleep(for: .seconds(2))
                let gone =
                    try? await web.callAsyncJavaScript(
                        "return ![...document.querySelectorAll('input[type=password]')].some(e => e.offsetParent)", arguments: [:], in: nil,
                        contentWorld: .defaultClient) as? Bool
                if gone == true { offer(tab) }
            }
        default: break
        }
    }

    /// Called when a page has loaded after a login was sent.
    func loaded(_ tab: WebTab) {
        if held?.tab == tab.id { offer(tab) }
    }
    private func offer(_ tab: WebTab) {
        guard let h = held, h.tab == tab.id, Date().timeIntervalSince(h.at) < 20 else { return }
        let old = vault.password(h.login)
        guard old != h.password else {
            held = nil
            return
        }
        tab.window?.login = LoginCard(kind: .save(h.login, isNew: old == nil), tab: tab.id)
    }

    func answer(_ win: WindowModel, save: Bool, never site: String? = nil) {
        if save, let h = held {
            let ok = vault.save(h.login, h.password)
            if ok {
                recordChange(for: h.login, deleted: false)
                if !Core.isTrial { ICloudSync.shared.schedulePasswordSync() }
            }
            win.say(ok ? "Login saved in your Keychain" : "The Keychain did not accept this login")
        }
        if let site { never.append(site) }
        held = nil
        win.login = nil
    }

    func fill(_ l: Login, _ win: WindowModel) async {
        // The field may have moved to another site while the list was open.
        guard let f = field, f.site == l.site, win.login?.tab == f.tab, let tab = win.holding(f.tab) else { return }
        win.login = nil
        // A script an assistant left behind could read the password as it lands.
        guard !tab.isScripted else { return win.say("An assistant has run scripts here. Reload the page first.") }
        guard await unlock("fill in your login for \(l.site)"), let p = vault.password(l) else { return }
        tab.filledIn = f.frame
        await put(["user": l.user, "password": p], tab.web, f.frame)
    }

    /// Makes a password, fills it in and lets the usual offer to save follow.
    func suggest(_ win: WindowModel) async {
        guard let f = field, let tab = win.holding(f.tab) else { return }
        win.login = nil
        guard !tab.isScripted else { return win.say("An assistant has run scripts here. Reload the page first.") }
        tab.filledIn = f.frame
        await put(["user": "", "password": Self.make()], tab.web, f.frame)
    }
    private func put(_ what: [String: Any], _ web: WKWebView, _ frame: WKFrameInfo) async {
        _ = try? await web.callAsyncJavaScript(
            """
            const set = (e, v) => { Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(e, v);
              for (const t of ['input', 'change']) e.dispatchEvent(new Event(t, { bubbles: true })); };
            const all = [...document.querySelectorAll('input')].filter(e => e.offsetParent), pass = all.filter(e => e.type === 'password');
            const name = pass[0] ? all.filter(e => ['text', 'email', 'tel'].includes(e.type) && e.compareDocumentPosition(pass[0]) & 4).pop() : document.activeElement;
            if (user && name instanceof HTMLInputElement) set(name, user);
            const into = user || !pass.some(e => !e.value) ? pass.slice(0, 1) : pass.filter(e => !e.value);
            window.ternFilled = into; into.forEach(e => set(e, password));
            """, arguments: what, in: frame, contentWorld: .defaultClient)
    }

    static func make() -> String {
        let letters = Array("abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var g = SystemRandomNumberGenerator()
        repeat {
            let p = (0..<3).map { _ in String((0..<6).map { _ in letters.randomElement(using: &g)! }) }.joined(separator: "-")
            if p.contains(where: \.isNumber), p.contains(where: \.isUppercase), p.contains(where: \.isLowercase) { return p }
        } while true
    }

    // MARK: Bringing logins over

    struct ImportError: LocalizedError {
        let errorDescription: String?
    }

    /// Saves parsed logins into Tern's Keychain vault and triggers encrypted iCloud sync.
    func importLogins(_ imported: [ImportedLogin]) -> Int {
        var count = 0
        for item in imported {
            guard !item.site.isEmpty, !item.password.isEmpty else { continue }
            let login = Login(site: item.site, user: item.user)
            if vault.save(login, item.password) {
                recordChange(for: login, deleted: false)
                count += 1
            }
        }
        if count > 0 {
            refresh()
            if !Core.isTrial { ICloudSync.shared.schedulePasswordSync() }
        }
        return count
    }

    /// Reads the CSV file that Apple's Passwords app, Safari, Chrome, Arc, 1Password, Bitwarden, and Firefox export.
    func bring(_ text: String) -> Int {
        importLogins(PasswordCSV.parse(text))
    }

    /// Directly imports passwords from a Chromium browser's `Login Data` database (Chrome, Arc, Brave, Edge)
    /// using macOS's standard Keychain consent prompt for that browser's Safe Storage key.
    func importFromChromium(files: [URL], service: String, account: String) throws -> Int {
        guard !Core.isTrial else { return 0 }
        guard !files.isEmpty else {
            throw ImportError(errorDescription: "No saved password database was found for \(account).")
        }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, let secret = String(data: data, encoding: .utf8), !secret.isEmpty else {
            if status == errSecUserCanceled || status == errSecAuthFailed {
                throw ImportError(
                    errorDescription:
                        "Keychain access was not granted for \(account). Export passwords as CSV from \(account) and choose Import from File instead.")
            }
            if status == errSecItemNotFound {
                throw ImportError(errorDescription: "No \(service) key was found in your Keychain.")
            }
            throw ImportError(errorDescription: "Could not unlock \(account) passwords (Keychain status \(status)).")
        }

        var all: [ImportedLogin] = []
        for file in files {
            if let rows = try? ChromeImport.readPasswords(from: file, safeStoragePassword: secret) {
                all.append(contentsOf: rows)
            }
        }
        return importLogins(all)
    }

    /// Exports all saved logins in Apple Passwords CSV format (`Title,URL,Username,Password,Notes`).
    func exportCSV() -> String {
        func quote(_ value: String) -> String {
            guard value.contains(",") || value.contains("\"") || value.contains("\n") else { return value }
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        var lines = ["Title,URL,Username,Password,Notes"]
        for login in vault.all() {
            guard let pass = vault.password(login) else { continue }
            lines.append([login.site, "https://\(login.site)", login.user, pass, ""].map(quote).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Native macOS 26+ Credential Exchange import (FIDO CXP) from Apple Passwords or another password manager.
    @available(macOS 26.0, *)
    func importFromCredentialExchange(_ activity: NSUserActivity) async throws -> Int {
        guard activity.activityType == ASCredentialExchangeActivity, let token = activity.userInfo?[ASCredentialImportToken] as? UUID else { return 0 }
        let manager = ASCredentialImportManager()
        let data = try await manager.importCredentials(token: token)
        var imported = 0
        for account in data.accounts {
            for item in account.items {
                let hosts = (item.scope?.urls ?? []).compactMap { $0.host?.replacingOccurrences(of: "www.", with: "", options: .anchored) }
                guard let site = hosts.first, !site.isEmpty else { continue }
                for credential in item.credentials {
                    if case .basicAuthentication(let auth) = credential, let password = auth.password?.value, !password.isEmpty {
                        let login = Login(site: site, user: auth.userName?.value ?? "")
                        if vault.save(login, password) {
                            recordChange(for: login, deleted: false)
                            imported += 1
                        }
                    }
                }
            }
        }
        if imported > 0 {
            refresh()
            if !Core.isTrial { ICloudSync.shared.schedulePasswordSync() }
        }
        return imported
    }

    /// Native macOS 26+ Credential Exchange export directly to Apple Passwords (no plaintext CSV file on disk).
    @available(macOS 26.0, *)
    func exportToApplePasswords(anchor: NSWindow) async throws -> Int {
        let all = vault.all()
        var items: [ASImportableItem] = []
        for login in all {
            guard let password = vault.password(login), let url = URL(string: "https://\(login.site)") else { continue }
            let auth = ASImportableCredential.BasicAuthentication(
                userName: ASImportableEditableField(id: nil, fieldType: .string, value: login.user),
                password: ASImportableEditableField(id: nil, fieldType: .concealedString, value: password))
            let item = ASImportableItem(
                id: Data(UUID().uuidString.utf8),
                created: .now,
                lastModified: .now,
                title: login.site,
                scope: ASImportableCredentialScope(urls: [url]),
                credentials: [.basicAuthentication(auth)])
            items.append(item)
        }
        guard !items.isEmpty else { return 0 }
        let manager = ASCredentialExportManager(presentationAnchor: anchor)
        let options = try await manager.requestExport()
        let account = ASImportableAccount(
            id: Data(UUID().uuidString.utf8),
            userName: NSUserName(),
            email: "",
            collections: [],
            items: items)
        let payload = ASExportedCredentialData(
            accounts: [account],
            formatVersion: options.formatVersion,
            exporterRelyingPartyIdentifier: Bundle.main.bundleIdentifier ?? "com.liteykin.tern",
            exporterDisplayName: "Tern",
            timestamp: .now)
        try await manager.exportCredentials(payload)
        return items.count
    }

    /// Splits comma-separated text, with quoted fields that may hold commas, quotes and new lines.
    static func table(_ text: String) -> [[String]] { PasswordCSV.table(text) }
}
