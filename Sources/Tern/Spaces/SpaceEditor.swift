import SwiftUI
import TernCore

struct SpaceEditor: View {
    let win: WindowModel
    let core: Core
    let space: Space?
    @State private var title = ""
    @State private var icon = "sailboat"
    @State private var tint = 0
    @State private var custom: Theme?
    @State private var emoji = false
    @State private var separate = false
    @FocusState private var focused: Bool
    private let icons = [
        "house", "sailboat", "briefcase", "book", "gamecontroller", "music.note", "cart", "airplane", "leaf", "flask",
        "hammer", "paintbrush", "graduationcap", "heart", "chart.bar", "film", "newspaper", "terminal", "star", "cup.and.saucer",
    ]

    var body: some View {
        Card(width: 420) {
            VStack(alignment: .leading, spacing: 18) {
                Text(space == nil ? "New Space" : "Edit Space").font(.system(size: 17, weight: .semibold))
                TextField("Name", text: $title).textFieldStyle(.roundedBorder).controlSize(.large).focused($focused).onSubmit(save)
                Picker("Icon", selection: $emoji) {
                    Text("Symbols").tag(false)
                    Text("Emoji").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                if emoji {
                    EmojiPicker(choice: $icon)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 10), spacing: 8) {
                        ForEach(icons, id: \.self) { i in
                            Button {
                                icon = i
                            } label: {
                                Image(systemName: i).frame(width: 30, height: 30)
                                    .background(.primary.opacity(icon == i ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel(i)
                        }
                    }
                }
                HStack(spacing: 9) {
                    ForEach(Tint.all) { t in
                        Button {
                            tint = t.id
                            custom = nil
                        } label: {
                            Circle().fill(LinearGradient(colors: [t.top, t.bottom], startPoint: .top, endPoint: .bottom)).frame(width: 26, height: 26)
                                .overlay { Circle().stroke(.primary, lineWidth: tint == t.id && custom == nil ? 2 : 0).padding(-3) }
                        }.buttonStyle(.plain).help(t.name).accessibilityLabel(t.name)
                    }
                }
                HStack(spacing: 10) {
                    ColorPicker("Your own", selection: mix(\.top), supportsOpacity: false)
                    ColorPicker("Bottom colour", selection: mix(\.bottom), supportsOpacity: false).labelsHidden()
                    Spacer(minLength: 6)
                    Text("Texture")
                    Slider(
                        value: Binding {
                            custom?.grain ?? 0
                        } set: { v in
                            change { $0.grain = v }
                        }
                    ).frame(width: 110).accessibilityLabel("Texture")
                }.font(.system(size: 13))
                if space == nil { Toggle("Keep logins separate from other Spaces", isOn: $separate) }
                HStack {
                    Spacer()
                    Button("Cancel") { win.overlay = nil }.keyboardShortcut(.cancelAction)
                    Button(space == nil ? "Create" : "Save", action: save).keyboardShortcut(.defaultAction)
                }
            }.padding(22)
        }
        .onAppear {
            if let space {
                (title, icon, tint, custom, emoji) = (
                    space.title, space.icon, ((space.tint % 10) + 10) % 10, space.custom, !(space.icon.first?.isASCII ?? true)
                )
            } else {
                tint = core.state.spaces.count % 10
            }
            focused = true
        }
    }

    /// Editing a colour starts from the preset that was chosen.
    private func change(_ edit: (inout Theme) -> Void) {
        let t = Tint.at(tint)
        var c = custom ?? Theme(top: t.top.hex, bottom: t.bottom.hex)
        edit(&c)
        custom = c
    }
    private func mix(_ part: WritableKeyPath<Theme, Int>) -> Binding<Color> {
        let t = Tint.at(tint)
        return Binding {
            Color(hex: (custom ?? Theme(top: t.top.hex, bottom: t.bottom.hex))[keyPath: part])
        } set: { v in
            change { $0[keyPath: part] = v.hex }
        }
    }

    private func save() {
        let name = title.trimmingCharacters(in: .whitespaces)
        if let space {
            core.change { $0.edit(space: space.id) { ($0.title, $0.icon, $0.tint, $0.custom) = (name.isEmpty ? $0.title : name, icon, tint, custom) } }
        } else {
            let new = Space(
                title: name.isEmpty ? "New Space" : name, icon: icon, tint: tint, custom: custom, profile: separate ? UUID().uuidString : win.space.profile)
            core.change { _ = $0.add(new) }
            win.show(space: new.id)
        }
        win.overlay = nil
    }
}
