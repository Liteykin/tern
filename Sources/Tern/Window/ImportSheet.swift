import AppKit
import SwiftUI
import TernCore
import UniformTypeIdentifiers

/// Unified import modal for bringing bookmarks/tabs, browsing history, and passwords from Chrome, Safari, Arc, or exported files.
struct ImportSheet: View {
    let win: WindowModel
    let core: Core
    var initialBrowser: String?

    @State private var sources: [Core.BrowserSource] = Core.browserSources
    @State private var selectedID = "chrome"
    @State private var wantBookmarks = true
    @State private var wantHistory = true
    @State private var wantPasswords = true
    @State private var status = ""
    @State private var isError = false
    @State private var busy = false
    @Namespace private var pill

    private var selected: Core.BrowserSource? {
        sources.first { $0.id == selectedID } ?? sources.first
    }

    var body: some View {
        Card(width: 480) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Image(systemName: "square.and.arrow.down.on.square").font(.system(size: 18, weight: .semibold)).foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Import from Another Browser").font(.system(size: 16, weight: .semibold))
                        Text("Your other browser’s files are only read and never modified.").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                // Browser selector pills
                if !sources.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(sources) { source in
                            let on = source.id == selected?.id
                            Button {
                                withAnimation(.snappy(duration: 0.18)) {
                                    selectedID = source.id
                                    status = ""
                                    isError = false
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: source.symbol).font(.system(size: 12, weight: .medium))
                                    Text(source.name).font(.system(size: 13, weight: on ? .semibold : .regular))
                                }
                                .padding(.horizontal, 12).frame(height: 30)
                                .background {
                                    if on {
                                        RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.16))
                                            .matchedGeometryEffect(id: "importBrowserPill", in: pill)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(TactileButtonStyle())
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(4)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                }

                if let source = selected {
                    VStack(alignment: .leading, spacing: 10) {
                        if source.isSafari, source.needsFullDiskAccess {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(
                                    "macOS protects Safari’s database behind Full Disk Access. Grant Full Disk Access to import directly, or import a Safari export (.zip from File → Export Browsing Data to File…)."
                                )
                                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                HStack(spacing: 8) {
                                    Button("Open Full Disk Access…") { openFullDiskAccess() }
                                    Button("Refresh") {
                                        sources = Core.browserSources
                                        status = ""
                                    }
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                        } else {
                            Toggle(isOn: $wantBookmarks) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(source.hasArcSidebar ? "Spaces, folders, and tabs" : source.isSafari ? "Bookmarks and Reading List" : "Bookmarks")
                                        .font(.system(size: 13, weight: .medium))
                                    Text(
                                        source.hasBookmarks
                                            ? (source.hasArcSidebar ? "Copies your Arc Spaces and sidebar hierarchy" : "Adds a pinned \(source.name) folder")
                                            : "Not found for \(source.name)"
                                    )
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                            }
                            .disabled(!source.hasBookmarks)

                            Toggle(isOn: $wantHistory) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Browsing history").font(.system(size: 13, weight: .medium))
                                    Text(
                                        source.hasHistory
                                            ? "Merges visited pages across \(source.historyFiles.count == 1 ? "1 profile" : "\(source.historyFiles.count) profiles")"
                                            : "Not found for \(source.name)"
                                    )
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                            }
                            .disabled(!source.hasHistory)
                        }

                        if source.hasDirectPasswords {
                            Toggle(isOn: $wantPasswords) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Saved passwords").font(.system(size: 13, weight: .medium))
                                    Text("macOS will ask you to allow Keychain access to \(source.name) Safe Storage, then save logins into Tern’s Keychain.")
                                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        } else if source.isSafari {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Safari & Apple Passwords").font(.system(size: 13, weight: .medium))
                                Text(
                                    "In Apple Passwords, choose File → Export to transfer directly to Tern (macOS 26+) or export a CSV / Safari .zip archive and import it below."
                                )
                                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                Button("Open Apple Passwords") { openApplePasswords() }
                            }
                            .padding(.top, 2)
                        }
                    }
                }

                if !status.isEmpty {
                    Text(status)
                        .font(.system(size: 12))
                        .foregroundStyle(isError ? Color.red : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Button("Import from File…") { importFromFile() }
                        .help("Import a Safari .zip export, password .csv, bookmarks .html/.json/.plist, or history .json/.db")
                    Spacer()
                    Button("Close") { win.dismiss() }.keyboardShortcut(.cancelAction)
                    if let source = selected, canDirectImport(source) {
                        Button(busy ? "Importing…" : "Import from \(source.name)") { runDirectImport(source) }
                            .keyboardShortcut(.defaultAction)
                            .disabled(busy)
                    }
                }
                .padding(.top, 4)
            }
            .padding(22)
        }
        .onAppear {
            sources = Core.browserSources
            if let initial = initialBrowser, sources.contains(where: { $0.id == initial }) {
                selectedID = initial
            } else if let first = sources.first {
                selectedID = first.id
            }
        }
    }

    private func canDirectImport(_ source: Core.BrowserSource) -> Bool {
        (wantBookmarks && source.hasBookmarks) || (wantHistory && source.hasHistory) || (wantPasswords && source.hasDirectPasswords)
    }

    private func runDirectImport(_ source: Core.BrowserSource) {
        busy = true
        status = ""
        isError = false
        var summary: [String] = []
        var errors: [String] = []

        if wantBookmarks, source.hasBookmarks {
            do {
                if source.hasArcSidebar {
                    let report = try core.importArc()
                    if report.spaces > 0 {
                        win.spaceID = core.state.current
                        summary.append("\(report.tabs) tabs and \(report.folders) folders")
                    } else {
                        summary.append("Arc Spaces already imported")
                    }
                } else if source.isSafari {
                    let report = try core.importSafariBookmarks()
                    summary.append(report.tabs == 0 ? "Safari bookmarks already imported" : "\(report.tabs) bookmarks")
                } else {
                    let report = try core.importChromeBookmarks(from: source.bookmarkFiles, folderName: source.name)
                    summary.append(report.tabs == 0 ? "\(source.name) bookmarks already imported" : "\(report.tabs) bookmarks")
                }
            } catch {
                errors.append("Bookmarks: \(error.localizedDescription)")
            }
        }

        if wantHistory, source.hasHistory {
            let pages = core.importHistory(source.historyFiles)
            summary.append("\(pages) pages of history")
        }

        if wantPasswords, source.hasDirectPasswords, let service = source.keychainService, let account = source.keychainAccount {
            do {
                let count = try Passwords.shared.importFromChromium(files: source.loginDataFiles, service: service, account: account)
                summary.append(count == 0 ? "0 new passwords" : "\(count) passwords")
            } catch {
                errors.append(error.localizedDescription)
            }
        }

        busy = false
        if !errors.isEmpty, summary.isEmpty {
            isError = true
            status = errors.joined(separator: " ")
        } else if !errors.isEmpty {
            isError = false
            status = "Imported \(summary.joined(separator: ", ")) from \(source.name). Note: \(errors.joined(separator: " "))"
        } else if !summary.isEmpty {
            let message = "Imported \(summary.joined(separator: ", ")) from \(source.name)."
            status = message
            win.say(message)
        } else {
            status = "Select at least one item to import."
        }
    }

    private func importFromFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip, .commaSeparatedText, .html, .json, .propertyList]
        panel.message = "Choose a Safari export (.zip), password CSV (.csv), bookmarks (.html, .json, .plist), or Safari History.json."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        status = ""
        isError = false
        let ext = url.pathExtension.lowercased()
        do {
            switch ext {
            case "zip":
                let report = try core.importSafariArchive(url)
                var parts: [String] = []
                if report.tabs > 0 { parts.append("\(report.tabs) bookmarks") }
                if report.history > 0 { parts.append("\(report.history) pages of history") }
                if report.passwords > 0 { parts.append("\(report.passwords) passwords") }
                status =
                    parts.isEmpty
                    ? "No new bookmarks, history, or passwords were found in that archive."
                    : "Imported \(parts.joined(separator: ", ")). Delete the exported archive once you are done."
                if !parts.isEmpty { win.say(status) }
            case "csv":
                let text = try String(contentsOf: url, encoding: .utf8)
                let count = Passwords.shared.bring(text)
                status =
                    count == 0
                    ? "No logins were found in that CSV file."
                    : "Imported \(count) logins into Tern’s Keychain. Delete the plain-text CSV file now."
                if count > 0 { win.say("Imported \(count) logins") }
            case "html", "htm", "plist":
                let report = try core.importBookmarksFile(url, folderName: selected?.name ?? "Imported Bookmarks")
                status =
                    report.tabs == 0
                    ? "Those bookmarks are already in Tern."
                    : "Imported \(report.tabs) bookmarks in \(report.folders) folders."
                if report.tabs > 0 { win.say(status) }
            case "json":
                let data = try Data(contentsOf: url)
                if let visits = try? SafariImport.parseHistoryJSON(data), !visits.isEmpty {
                    let count = core.history.add(visits: visits)
                    if count > 0, !core.isPrivate { ICloudSync.shared.scheduleHistorySync() }
                    status = "Imported \(count) pages of history."
                    win.say(status)
                } else {
                    let report = try core.importBookmarksFile(url, folderName: selected?.name ?? "Chrome")
                    status =
                        report.tabs == 0
                        ? "Those bookmarks are already in Tern."
                        : "Imported \(report.tabs) bookmarks in \(report.folders) folders."
                    if report.tabs > 0 { win.say(status) }
                }
            default:
                isError = true
                status = "Unsupported file type."
            }
        } catch {
            isError = true
            status = "Import failed: \(error.localizedDescription)"
        }
    }

    private func openFullDiskAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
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
