import AppKit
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
        refresh()
    }
    func refresh() { if list != nil { list = vault.all() } }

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
        if save, let h = held { win.say(vault.save(h.login, h.password) ? "Login saved in your Keychain" : "The Keychain did not accept this login") }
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

    /// Reads the file that Apple's Passwords app, Chrome and most password managers export.
    func bring(_ text: String) -> Int {
        let rows = Self.table(text)
        guard let head = rows.first?.map({ $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }) else { return 0 }
        func column(_ names: [String]) -> Int? { head.firstIndex { names.contains($0) } }
        guard let u = column(["url", "website", "login_uri"]), let n = column(["username", "login_username", "user name"]),
            let p = column(["password", "login_password"])
        else { return 0 }
        return rows.dropFirst().filter { r in
            guard r.count > max(u, n, p), !r[p].isEmpty, let host = URL(string: r[u].contains("://") ? r[u] : "https://" + r[u])?.host else { return false }
            return vault.save(Login(site: host.replacingOccurrences(of: "www.", with: "", options: .anchored), user: r[n]), r[p])
        }.count
    }

    /// Splits comma-separated text, with quoted fields that may hold commas, quotes and new lines.
    static func table(_ text: String) -> [[String]] {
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
