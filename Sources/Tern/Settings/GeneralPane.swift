import AppKit
import SwiftUI
import TernCore
import WebKit

struct GeneralPane: View {
    private let core = Core.shared
    @State private var note = ""
    var body: some View {
        Form {
            Section {
                LabeledContent("Default browser") { Button("Use Tern") { makeDefault() } }
                Picker("Appearance", selection: setting(\.appearance)) {
                    Text("Match the Mac").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                Toggle("Ask before quitting", isOn: setting(\.confirmQuit))
                if Updates.shared.isOffered {
                    Toggle("Keep Tern up to date", isOn: setting(\.updates)).help("Looks for a new version once a day and changes over when you quit")
                }
            }
            Section {
                Picker("Search with", selection: setting(\.searchEngine)) {
                    ForEach([("Google", "google"), ("DuckDuckGo", "ddg"), ("Kagi", "kagi"), ("Bing", "bing"), ("Ecosia", "ecosia")], id: \.1) {
                        Text($0.0).tag($0.1)
                    }
                }
                Toggle("Show suggestions as I type", isOn: setting(\.suggestions))
                if core.state.settings.suggestions {
                    Hint(text: "What you type in the command bar is sent to your search engine. Private windows never do this.")
                }
                Picker("Archive unused tabs after", selection: setting(\.archiveAfterHours)) {
                    ForEach([(12.0, "12 hours"), (24, "1 day"), (168, "7 days"), (720, "30 days"), (0, "Never")], id: \.0) { Text($0.1).tag($0.0) }
                }
                LabeledContent("Save downloads to") {
                    Button(core.state.settings.downloadFolder.isEmpty ? "Downloads" : (core.state.settings.downloadFolder as NSString).lastPathComponent) {
                        chooseFolder()
                    }
                }
            }
            Section("Search a site from the command bar") {
                Hint(
                    text:
                        "Type a site’s name and press Tab. YouTube, GitHub, Spotify, ChatGPT, Claude and many others are built in, and any other site works by its address."
                )
                SiteList(core: core)
            }
            Section("Bring over") {
                LabeledContent("Bookmarks, history, and passwords") {
                    Button("Import from Chrome, Safari, or Arc…") { openImporter(nil) }
                }
                if Core.hasArcData {
                    LabeledContent("Arc Spaces, folders, and tabs") { Button("From Arc") { importArc() } }
                }
                if let chrome = Core.browserSource(id: "chrome"), chrome.hasBookmarks {
                    LabeledContent("Chrome bookmarks") { Button("From Chrome") { importChromeBookmarks(chrome) } }
                }
                if Core.hasSafariBookmarks {
                    LabeledContent("Safari bookmarks and Reading List") { Button("From Safari") { importSafariBookmarks() } }
                }
                if !Core.otherHistories.isEmpty {
                    LabeledContent("History") {
                        HStack {
                            ForEach(Core.otherHistories, id: \.name) { h in
                                Button("From \(h.name)") { note = "Brought over \(core.importHistory(h.files)) pages." }
                            }
                        }
                    }
                }
            }
            if !note.isEmpty { Hint(text: note) }
        }
    }
    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        if p.runModal() == .OK, let u = p.url { setting(\.downloadFolder).wrappedValue = u.path }
    }
    private func importArc() {
        do {
            let new = try core.importArc()
            note = new.spaces == 0 ? "Your Arc Spaces are already here." : "Brought over \(new.tabs) tabs and \(new.folders) folders."
        } catch { note = "Could not read Arc’s sidebar: \(error.localizedDescription)" }
    }
    private func importSafariBookmarks() {
        do {
            let new = try core.importSafariBookmarks()
            note = new.tabs == 0 ? "Your Safari bookmarks are already here." : "Brought over \(new.tabs) bookmarks in \(new.folders) folders."
        } catch { note = "Could not read Safari’s bookmarks: \(error.localizedDescription)" }
    }
    private func importChromeBookmarks(_ chrome: Core.BrowserSource) {
        do {
            let new = try core.importChromeBookmarks(from: chrome.bookmarkFiles, folderName: chrome.name)
            note = new.tabs == 0 ? "Your Chrome bookmarks are already here." : "Brought over \(new.tabs) bookmarks in \(new.folders) folders."
        } catch { note = "Could not read Chrome’s bookmarks: \(error.localizedDescription)" }
    }
    private func openImporter(_ browser: String?) {
        let win = AppDelegate.shared.browserWindow(for: core)
        win.bringForward()
        win.model.overlay = .importBrowser(browser)
    }
    private func makeDefault() {
        Task {
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "https")
                note = "Tern now opens web links."
            } catch { note = "macOS did not change the default browser." }
        }
    }
}
