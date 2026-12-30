import SwiftUI

struct Welcome: View {
    let win: WindowModel
    var body: some View {
        Card(width: 420) {
            VStack(alignment: .leading, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 60, height: 60)
                Text("Welcome to Tern").font(.system(size: 20, weight: .semibold))
                Text(
                    "Your Arc sidebar is still on this Mac. Tern can copy its Spaces, folders, favourites, tabs and history. Arc’s own files stay as they are."
                )
                .font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Start Fresh") { win.overlay = nil }
                    Button("Bring Over My Tabs") { win.importArc() }.keyboardShortcut(.defaultAction)
                }.padding(.top, 6)
            }.padding(24)
        }
    }
}
