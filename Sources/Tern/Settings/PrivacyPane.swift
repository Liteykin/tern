import AppKit
import SwiftUI
import TernCore
import WebKit

struct PrivacyPane: View {
    private let core = Core.shared
    @State private var note = ""
    var body: some View {
        Form {
            Section {
                Toggle("Block common ads and trackers", isOn: setting(\.blockTrackers))
                Hint(text: "Applies to tabs opened from now on.")
            }
            Section {
                LabeledContent("History") { Button("Clear…") { Task { await clearHistory() } } }
                LabeledContent("Cookies, logins and cached files") { Button("Clear…") { Task { await clearSites() } } }
                if !note.isEmpty { Hint(text: note) }
            }
        }
    }
    private func sure(_ title: String, _ text: String) async -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "Clear")
        a.addButton(withTitle: "Cancel")
        return await a.show(on: NSApp.keyWindow) == .alertFirstButtonReturn
    }
    private func clearHistory() async {
        guard await sure("Clear all history?", "Your tabs and archive stay. This cannot be undone.") else { return }
        core.history.clear()
        ICloudSync.shared.scheduleHistorySync()
        note = "History cleared."
    }
    private func clearSites() async {
        guard await sure("Clear data from every site?", "You will be signed out everywhere, in all Spaces. This cannot be undone.") else { return }
        for p in Set(core.state.spaces.map(\.profile)) {
            await Engine.store(core: core, profile: p).removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        }
        note = "Site data cleared."
    }
}
