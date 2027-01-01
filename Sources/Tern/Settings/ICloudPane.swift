import AppKit
import SwiftUI
import TernCore

/// The iCloud tab in Settings: sync Spaces, tabs, history, notes, passwords, and Safari iCloud history natively.
struct ICloudPane: View {
    private let core = Core.shared
    private let sync = ICloudSync.shared
    @State private var note = ""
    @State private var passphrase = ""
    @State private var confirmPassphrase = ""
    @State private var importKeyText = ""
    @State private var showingPassphraseSetup = false
    @State private var showingKeyImport = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: sync.isAvailable ? "icloud.fill" : "icloud.slash")
                        .font(.system(size: 22))
                        .foregroundStyle(sync.isAvailable ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sync.transport.label).font(.headline)
                        Text(statusSummary).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if sync.isSyncing {
                        ProgressView().controlSize(.small)
                    } else if sync.isAvailable {
                        Button("Sync Now") { Task { await sync.syncNow() } }
                    }
                    if let folder = sync.folderURL {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                    }
                }
                if let error = sync.lastError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }

            Section("Sync with iCloud") {
                Toggle("Spaces, tabs, folders, archive and settings", isOn: setting(\.iCloudSync))
                    .disabled(!sync.isAvailable)
                Toggle("Browsing history and notes", isOn: setting(\.iCloudHistory))
                    .disabled(!sync.isAvailable)
                Toggle("Saved passwords", isOn: setting(\.iCloudPasswords))
                    .disabled(!sync.isAvailable && !sync.usesNativeKeychainSync)
                Hint(text: "Passwords use \(sync.passwordTransportLabel). History syncs one file per Mac so devices merge cleanly without conflicts.")
            }

            if core.state.settings.iCloudPasswords, !sync.usesNativeKeychainSync {
                Section("Encrypted Password Vault") {
                    if sync.hasSyncKey {
                        LabeledContent("Encryption key") {
                            HStack(spacing: 8) {
                                Text("Stored in this Mac’s Keychain").foregroundStyle(.secondary)
                                Button("Copy Sync Key") { Task { await copyKey() } }
                                Button("Set Passphrase…") { showingPassphraseSetup = true }
                            }
                        }
                    } else {
                        if sync.remoteVaultNeedsPassphrase {
                            Hint(
                                text:
                                    "An encrypted password vault already exists in your iCloud Drive. Enter its passphrase to unlock and merge it on this Mac.")
                        } else {
                            Hint(
                                text:
                                    "Set a sync passphrase or generate a 256-bit key so your passwords are encrypted with AES-256-GCM before touching iCloud Drive."
                            )
                        }
                        HStack(spacing: 8) {
                            Button(sync.remoteVaultNeedsPassphrase ? "Unlock with Passphrase…" : "Set Passphrase…") {
                                showingPassphraseSetup = true
                            }.buttonStyle(.borderedProminent)
                            if !sync.remoteVaultNeedsPassphrase {
                                Button("Generate Sync Key") { Task { await generateKey() } }
                            }
                            Button("Enter Sync Key…") { showingKeyImport = true }
                        }
                    }

                    if showingPassphraseSetup {
                        VStack(alignment: .leading, spacing: 8) {
                            SecureField("Sync passphrase", text: $passphrase).textFieldStyle(.roundedBorder)
                            if !sync.remoteVaultNeedsPassphrase {
                                SecureField("Confirm passphrase", text: $confirmPassphrase).textFieldStyle(.roundedBorder)
                            }
                            HStack {
                                Button("Cancel") { resetForms() }
                                Spacer()
                                Button(sync.remoteVaultNeedsPassphrase ? "Unlock" : "Save Passphrase") {
                                    Task { await savePassphrase() }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(passphrase.count < 8 || (!sync.remoteVaultNeedsPassphrase && passphrase != confirmPassphrase))
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    if showingKeyImport {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("Paste 256-bit sync key from another Mac", text: $importKeyText).textFieldStyle(.roundedBorder)
                            HStack {
                                Button("Cancel") { resetForms() }
                                Spacer()
                                Button("Unlock Vault") { Task { await importKey() } }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(importKeyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            Section("Safari & Apple Passwords") {
                Toggle("Import Safari iCloud history automatically", isOn: setting(\.syncSafariHistory))
                if core.state.settings.syncSafariHistory, !sync.safariHistoryAccessible {
                    HStack {
                        Hint(text: "macOS requires Full Disk Access for Tern to read Safari’s iCloud-synced History.db.")
                        Spacer()
                        Button("Open Full Disk Access…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                } else {
                    Hint(
                        text:
                            "Pages synced from iPhone, iPad and Mac Safari are merged into Tern’s history and command bar. Apple restricts direct Safari AutoFill and Passkeys to browsers holding Apple’s private browser entitlement; use Passwords settings to exchange credentials with Apple Passwords."
                    )
                }
            }

            if !note.isEmpty { Hint(text: note) }
        }
        .onAppear { sync.refreshEnvironment() }
    }

    private var statusSummary: String {
        guard sync.isAvailable else { return "Turn on iCloud Drive in System Settings to sync across your Macs." }
        var parts: [String] = []
        if let last = sync.lastSynced {
            parts.append("Last synced \(last.formatted(.relative(presentation: .named)))")
        } else {
            parts.append("Ready")
        }
        if sync.peerDevices > 0 {
            parts.append("\(sync.peerDevices) other \(sync.peerDevices == 1 ? "Mac" : "Macs") connected")
        }
        return parts.joined(separator: " · ")
    }

    private func resetForms() {
        passphrase = ""
        confirmPassphrase = ""
        importKeyText = ""
        showingPassphraseSetup = false
        showingKeyImport = false
    }

    private func savePassphrase() async {
        do {
            try await sync.configurePassphrase(passphrase)
            note = "Encrypted iCloud password vault is active."
            resetForms()
        } catch {
            note = error.localizedDescription
        }
    }

    private func generateKey() async {
        do {
            let formatted = try await sync.generateAndSaveSyncKey()
            let board = WindowModel.clipboard
            board.clearContents()
            board.setString(formatted, forType: .string)
            board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
            note = "Generated a 256-bit sync key and copied it to your clipboard. Save it in Apple Passwords to link another Mac."
        } catch {
            note = error.localizedDescription
        }
    }

    private func importKey() async {
        do {
            try await sync.importSyncKey(importKeyText)
            note = "Unlocked and merged your iCloud password vault."
            resetForms()
        } catch {
            note = error.localizedDescription
        }
    }

    private func copyKey() async {
        guard let formatted = await sync.revealFormattedSyncKey() else {
            note = "Touch ID or Mac password is required to copy the sync key."
            return
        }
        let board = WindowModel.clipboard
        board.clearContents()
        board.setString(formatted, forType: .string)
        board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        let change = board.changeCount
        note = "Sync key copied. The clipboard clears in one minute."
        try? await Task.sleep(for: .seconds(60))
        if board.changeCount == change { board.clearContents() }
    }
}
