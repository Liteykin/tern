import AppKit
import SwiftUI
import TernCore
import WebKit

struct ConnectionsPane: View {
    private let core = Core.shared
    @State private var refused = false
    var body: some View {
        Form {
            Section("Calendar") {
                Toggle(
                    "Show my next meeting in the sidebar",
                    isOn: Binding {
                        core.state.settings.calendar
                    } set: { on in
                        Task { await calendar(on) }
                    })
                Hint(
                    text: refused
                        ? "macOS did not allow it. You can change that in System Settings, under Privacy & Security, Calendars."
                        : "Reads the calendars set up on this Mac, including Google and Outlook accounts you added there.")
            }
            Section("Music and video") {
                Toggle("Show Music and Spotify in the sidebar", isOn: setting(\.musicApps))
                Toggle("Float a playing video when I leave its tab", isOn: setting(\.autoPip))
            }
            Section("This Mac") { Toggle("Let Spotlight find my pinned tabs", isOn: setting(\.spotlight)) }
            Section("GitHub and news") {
                LabeledContent("Folders that fill themselves") {
                    Button("New Folder…") {
                        let w = AppDelegate.shared.browserWindow(for: .shared)
                        w.makeKeyAndOrderFront(nil)
                        w.model.overlay = .feed
                    }
                }
                Hint(text: "GitHub folders use the login in their Space. No key or token is needed.")
            }
            ServersSection()
        }
    }
    private func calendar(_ on: Bool) async {
        refused = on ? await !Agenda.shared.start() : false
        setting(\.calendar).wrappedValue = on && !refused
    }
}
