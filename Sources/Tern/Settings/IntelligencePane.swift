import AppKit
import SwiftUI
import TernCore
import WebKit

struct IntelligencePane: View {
    private let core = Core.shared
    var body: some View {
        Form {
            Section("Apple Intelligence") {
                Toggle("Sum up a link when I hold Shift over it", isOn: setting(\.linkSummaries))
                Toggle("Shorten long titles when I pin a tab", isOn: setting(\.tidyTitles))
                Toggle("Rename downloads with unreadable names", isOn: setting(\.tidyDownloads))
                Hint(
                    text: Intelligence.isReady
                        ? "The model built into this Mac does all of this, so nothing you read is sent anywhere. To ask about a page, press ⌘F, type a question, then ⌘↩. To sum up a link, Tern fetches its page without your logins."
                        : "These need Apple Intelligence, on macOS 26 or later.")
            }.disabled(!Intelligence.isReady)
            Section("History") {
                Toggle("Find pages by what they are about", isOn: setting(\.pageMemory))
                Hint(
                    text:
                        "Describe a page in the History column or the search bar. For every page you read, Tern keeps a row of numbers that stands for its subject, and never its text. They stay on this Mac and go when you clear your history."
                )
            }
        }
    }
}
