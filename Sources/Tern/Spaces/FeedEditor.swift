import SwiftUI
import TernCore

/// Sets up a folder that keeps itself filled.
struct FeedEditor: View {
    let win: WindowModel
    let core: Core
    @State private var choice = Feeds.github[0].0
    @State private var address = ""
    var body: some View {
        Card(width: 420) {
            VStack(alignment: .leading, spacing: 16) {
                Text("New Self-Filling Folder").font(.system(size: 17, weight: .semibold))
                Picker("Fill it with", selection: $choice) {
                    Section("GitHub") { ForEach(Feeds.github, id: \.0) { Text($0.1).tag($0.0) } }
                    Section("Web") { Text("A news feed").tag("feed") }
                }.pickerStyle(.inline)
                if choice == "feed" {
                    TextField("Feed address", text: $address).textFieldStyle(.roundedBorder).onSubmit(save)
                } else {
                    Text("Uses the GitHub login in this Space.").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { win.overlay = nil }.keyboardShortcut(.cancelAction)
                    Button("Create", action: save).keyboardShortcut(.defaultAction).disabled(choice == "feed" && url == nil)
                }
            }.padding(22)
        }
    }
    private var url: URL? {
        let t = address.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : URL(string: t.contains("://") ? t : "https://" + t).flatMap { $0.host == nil ? nil : $0 }
    }
    private func save() {
        guard let source = choice == "feed" ? url?.absoluteString : "github:" + choice else { return }
        let name = Feeds.github.first { $0.0 == choice }?.1 ?? url?.host ?? "Feed"
        if let id = core.change({ $0.newFolder(name, in: win.spaceID, feed: source) }) { Task { await Feeds.shared.refresh(id, in: core) } }
        win.overlay = nil
    }
}
