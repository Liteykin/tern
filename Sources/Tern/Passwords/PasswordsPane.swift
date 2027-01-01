import AppKit
import LocalAuthentication
import Security
import SwiftUI
import TernCore
import UniformTypeIdentifiers
import WebKit

/// The Passwords tab in Settings.
struct PasswordsPane: View {
    private let logins = Passwords.shared
    @State private var note = ""
    @State private var find = ""
    /// A password on show, which only one can be.
    @State private var seen: (login: Login, password: String)?
    @State private var doomed: Login?
    private var shown: [Login] { (logins.list ?? []).filter { find.isEmpty || $0.id.localizedCaseInsensitiveContains(find) } }

    var body: some View {
        Form {
            Section {
                Toggle(
                    "Offer to save and fill logins",
                    isOn: Binding {
                        Core.shared.state.settings.savePasswords
                    } set: { v in
                        var s = Core.shared.state.settings
                        s.savePasswords = v
                        Core.shared.save(s)
                    })
                Text("Kept in this Mac’s Keychain and filled after Touch ID.").font(.caption).foregroundStyle(.secondary)
                LabeledContent("Apple Passwords & iCloud") {
                    HStack(spacing: 8) {
                        Button("Open Passwords App") { openApplePasswords() }
                        Button("iCloud Sync…") { SettingsTabs.show("iCloud") }
                    }
                }
            }
            Section("Saved in Tern") { if logins.list == nil { locked } else { list } }
        }
        .onDisappear { logins.lock() }
        .onChange(of: logins.list == nil) { (seen, find, note, doomed) = (nil, "", "", nil) }
        .onReceive(DistributedNotificationCenter.default().publisher(for: .init("com.apple.screenIsLocked"))) { _ in logins.lock() }
        .confirmationDialog(
            "Delete the login for \(doomed?.site ?? "")?",
            isPresented: Binding {
                doomed != nil
            } set: {
                if !$0 { doomed = nil }
            }
        ) {
            Button("Delete", role: .destructive) { if let d = doomed { logins.delete(d) } }
        } message: {
            Text("It is removed from the Keychain. This cannot be undone.")
        }
    }

    private var locked: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.fill").font(.system(size: 26)).foregroundStyle(.secondary)
            Text("Your passwords are locked").font(.headline)
            Button("Unlock…") { Task { await logins.open() } }.buttonStyle(.borderedProminent)
        }.frame(maxWidth: .infinity).frame(height: 340)
    }
    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Find", text: $find, prompt: Text("Find a site or user name")).labelsHidden().textFieldStyle(.roundedBorder)
                Menu("Import") {
                    ForEach(Core.browserSources.filter(\.hasDirectPasswords)) { source in
                        Button("From \(source.name)…") { importFromBrowser(source) }
                    }
                    Button("From Safari / Apple Passwords…") { openSafariPasswordImport() }
                    Divider()
                    Button("From CSV or Safari Export (.zip)…") { bring() }
                }
                Menu("Export") {
                    Button("Export CSV…") { exportCSV() }
                    if #available(macOS 26.0, *) {
                        Button("Transfer to Apple Passwords…") { Task { await exportNative() } }
                    }
                }
                Button("Lock") { logins.lock() }
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shown) { l in
                        row(l)
                        Divider()
                    }
                }
            }
            // The window turns scrolling off for its forms, which are always shown whole. This list is not.
            .scrollDisabled(false)
            .overlay { if shown.isEmpty { Text(logins.list?.isEmpty != false ? "Nothing here yet" : "Nothing matches").foregroundStyle(.secondary) } }
            Text(
                note.isEmpty
                    ? "Import directly from Chrome or Arc, transfer from Apple Passwords (macOS 26+), or import a Chrome / Safari CSV or .zip export." : note
            ).font(.caption)
                .foregroundStyle(.secondary)
        }.frame(height: 340)
    }
    private func row(_ l: Login) -> some View {
        HStack(spacing: 10) {
            SiteIcon(url: URL(string: "https://" + l.site), size: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(l.site).lineLimit(1)
                Text(l.user.isEmpty ? "No user name" : l.user).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            if let seen, seen.login == l { Text(seen.password).font(.system(.body, design: .monospaced)).textSelection(.enabled).lineLimit(1) }
            button(seen?.login == l ? "eye.slash" : "eye", seen?.login == l ? "Hide Password" : "Show Password") {
                seen = seen?.login == l ? nil : logins.vault.password(l).map { (l, $0) }
            }
            button("doc.on.doc", "Copy Password") { Task { await copy(l) } }
            button("trash", "Delete") { doomed = l }
        }.frame(height: 44)
            .contextMenu {
                Button("Copy User Name") {
                    WindowModel.clipboard.clearContents()
                    WindowModel.clipboard.setString(l.user, forType: .string)
                }
                Button("Copy Password") { Task { await copy(l) } }
            }
    }
    private func button(_ symbol: String, _ title: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: symbol).frame(width: 24, height: 24).contentShape(Rectangle()) }.buttonStyle(.borderless).help(title)
            .accessibilityLabel(title)
    }

    private func copy(_ l: Login) async {
        guard let p = logins.vault.password(l) else { return note = "The Keychain did not hand over that password." }
        let b = WindowModel.clipboard
        b.clearContents()
        b.setString(p, forType: .string)
        // Asks clipboard managers not to keep it.
        b.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        let n = b.changeCount
        note = "Copied. The clipboard is cleared in a minute."
        try? await Task.sleep(for: .seconds(60))
        if b.changeCount == n { b.clearContents() }
    }
    private func bring() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.commaSeparatedText, .zip]
        guard p.runModal() == .OK, let u = p.url else { return }
        if u.pathExtension.lowercased() == "zip" {
            do {
                let report = try Core.shared.importSafariArchive(u)
                logins.refresh()
                note =
                    report.passwords == 0
                    ? "No passwords were found in that Safari export archive."
                    : "Brought over \(report.passwords) logins from Safari export. Delete the plain-text archive now."
            } catch {
                note = "Could not import archive: \(error.localizedDescription)"
            }
            return
        }
        guard let text = try? String(contentsOf: u, encoding: .utf8) else { return }
        let n = logins.bring(text)
        logins.refresh()
        note = n == 0 ? "No logins were found in that file." : "Brought over \(n) logins. The file still holds them in plain text, so delete it now."
    }
    private func importFromBrowser(_ source: Core.BrowserSource) {
        guard let service = source.keychainService, let account = source.keychainAccount else { return }
        do {
            let n = try logins.importFromChromium(files: source.loginDataFiles, service: service, account: account)
            logins.refresh()
            note = n == 0 ? "No new logins were found in \(source.name)." : "Brought over \(n) logins directly from \(source.name)."
        } catch {
            note = error.localizedDescription
        }
    }
    private func openSafariPasswordImport() {
        let win = AppDelegate.shared.browserWindow(for: .shared)
        win.bringForward()
        win.model.overlay = .importBrowser("safari")
    }
    private func exportCSV() {
        let p = NSSavePanel()
        p.allowedContentTypes = [.commaSeparatedText]
        p.nameFieldStringValue = "Tern Passwords.csv"
        guard p.runModal() == .OK, let u = p.url else { return }
        do {
            try Data(logins.exportCSV().utf8).write(to: u, options: .atomic)
            note = "Exported logins as CSV. Import into Apple Passwords, then delete the plain-text file."
        } catch {
            note = "Could not write CSV: \(error.localizedDescription)"
        }
    }
    @available(macOS 26.0, *)
    private func exportNative() async {
        guard let window = NSApp.keyWindow else { return }
        do {
            let count = try await logins.exportToApplePasswords(anchor: window)
            note = count == 0 ? "There are no logins to transfer." : "Transferred \(count) logins via Credential Exchange."
        } catch {
            note = "Could not transfer credentials: \(error.localizedDescription)"
        }
    }
    private func openApplePasswords() {
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Passwords") {
            NSWorkspace.shared.openApplication(at: app, configuration: .init())
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.Passwords-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
