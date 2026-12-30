import SwiftUI
import TernCore

/// A short list of emoji, with the system's full picker one click away.
struct EmojiPicker: View {
    @Binding var choice: String
    @FocusState private var typing: Bool
    private static let common = "🏠 💼 📚 🎮 🎵 🎬 🛒 ✈️ 🌿 🧪 🔨 🎨 🎓 ❤️ 📈 📰 💻 ⭐️ ☕️ 🍜 🏋️ 🐦 🐙 🌊 🔥 ⚡️ 🧭 📷 💡 🗂️".split(separator: " ").map(String.init)
    var body: some View {
        VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 10), spacing: 8) {
                ForEach(Self.common, id: \.self) { e in
                    Button {
                        choice = e
                    } label: {
                        Text(e).font(.system(size: 17)).frame(width: 30, height: 30)
                            .background(.primary.opacity(choice == e ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            HStack {
                TextField(
                    "Any emoji",
                    text: Binding {
                        choice.first?.isASCII == false ? choice : ""
                    } set: { v in
                        if let c = v.last, !c.isASCII { choice = String(c) }
                    }
                )
                .textFieldStyle(.roundedBorder).focused($typing)
                Button("All Emoji…") {
                    typing = true
                    NSApp.orderFrontCharacterPalette(nil)
                }
            }
        }
    }
}

struct IconEditor: View {
    let win: WindowModel
    let core: Core
    let id: String
    @State private var choice = ""
    var body: some View {
        Card(width: 400) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Change Icon").font(.system(size: 17, weight: .semibold))
                EmojiPicker(choice: $choice)
                HStack {
                    Button("Use Original") { set(nil) }.disabled((core.state.items[id]?.icon ?? "").isEmpty)
                    Spacer()
                    Button("Cancel") { win.overlay = nil }.keyboardShortcut(.cancelAction)
                    Button("Save") { set(choice) }.keyboardShortcut(.defaultAction).disabled(choice.isEmpty)
                }
            }.padding(22)
        }.onAppear { choice = core.state.items[id]?.icon ?? "" }
    }
    private func set(_ icon: String?) {
        core.change { $0.items[id]?.icon = icon }
        win.overlay = nil
    }
}
