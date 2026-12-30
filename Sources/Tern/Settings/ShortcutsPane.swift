import AppKit
import SwiftUI
import TernCore
import WebKit

struct ShortcutsPane: View {
    private let core = Core.shared
    @State private var find = ""
    @State private var waiting: String?
    @State private var note = ""
    var body: some View {
        let own = core.state.settings.shortcuts
        let all = MainMenu.each().filter { $0.item.representedObject is String && (find.isEmpty || $0.item.title.localizedCaseInsensitiveContains(find)) }
        Form {
            Section {
                TextField("Find", text: $find)
                Hint(text: note.isEmpty ? "Click a shortcut, then press the new keys. Press Delete to remove it, or Escape to leave it as it was." : note)
            }
            Section {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(all, id: \.item) { menu, i in
                            let name = i.representedObject as? String ?? "", keys = Keys.text(i.keyEquivalent, i.keyEquivalentModifierMask)
                            HStack {
                                Text(i.title.replacingOccurrences(of: "…", with: ""))
                                Text(menu).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                if own[name] != nil { Button("Reset") { change(name, nil) }.buttonStyle(.link) }
                                Button(waiting == name ? "Press keys…" : keys.isEmpty ? "None" : keys) { wait(for: name) }.frame(
                                    minWidth: 90, alignment: .trailing)
                            }.frame(height: 26)
                        }
                    }.padding(.trailing, 8)
                }.frame(height: 340)
            }
        }.onDisappear { stop() }
    }
    private func wait(for name: String) {
        (waiting, note) = (name, "")
        AppDelegate.shared.recorder = { e in
            stop()
            if e.keyCode == 53 { return }
            if e.keyCode == 51, e.modifierFlags.intersection([.command, .control, .option]).isEmpty { return change(name, "") }
            guard let new = Keys.pressed(e) else {
                note = "A shortcut needs ⌘, ⌃ or ⌥."
                return
            }
            if let other = MainMenu.user(of: new, except: name) {
                note = "\(new) is already used for \(other)."
                return
            }
            change(name, new)
        }
    }
    private func stop() {
        waiting = nil
        AppDelegate.shared.recorder = nil
    }
    private func change(_ name: String, _ keys: String?) {
        setting(\.shortcuts).wrappedValue[name] = keys
    }
}
