import AppKit
import SwiftUI
import TernCore
import WebKit

struct AdvancedPane: View {
    private let core = Core.shared
    var body: some View {
        Form {
            Section {
                Toggle("Show the toolbar", isOn: setting(\.toolbar))
                Toggle("Show it on sites running on this Mac", isOn: setting(\.localToolbar))
            }
            Section {
                Picker("Memory", selection: setting(\.memory)) {
                    Text("Use the least").tag("least")
                    Text("Balanced").tag("balanced")
                    Text("Keep pages ready").tag("ready")
                }
                Hint(
                    text:
                        "Pages you have not looked at for a while go to sleep and use no memory. They load again where you left them. Pages that play sound, use the camera or hold unsent text stay awake."
                )
            }
        }
    }
}
