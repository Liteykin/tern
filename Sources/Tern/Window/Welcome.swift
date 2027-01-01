import SwiftUI

struct Welcome: View {
    let win: WindowModel
    var body: some View {
        let browsers = Core.browserSources.map(\.name)
        Card(width: 440) {
            VStack(alignment: .leading, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 60, height: 60)
                Text("Welcome to Tern").font(.system(size: 20, weight: .semibold))
                Text(
                    Core.hasArcData
                        ? "Tern can bring over your Spaces, bookmarks, history, and passwords from \(browsers.joined(separator: ", ")). Your other browsers’ files stay untouched."
                        : "Tern can bring over your bookmarks, history, and passwords from Chrome, Safari, or exported files. Your other browsers’ files stay untouched."
                )
                .font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Choose Browser…") { win.overlay = .importBrowser(nil) }
                    Spacer()
                    Button("Start Fresh") { win.overlay = nil }
                    if Core.hasArcData {
                        Button("Bring Over Arc") { win.importArc() }.keyboardShortcut(.defaultAction)
                    } else {
                        Button("Import Data…") { win.overlay = .importBrowser(nil) }.keyboardShortcut(.defaultAction)
                    }
                }.padding(.top, 6)
            }.padding(24)
        }
    }
}
