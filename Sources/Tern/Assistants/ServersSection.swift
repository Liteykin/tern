import AppKit
import SwiftUI
import TernCore

/// The MCP servers in Settings, under Connections.
struct ServersSection: View {
    private let servers = Servers.shared
    @State private var adding = false
    @State private var name = ""
    @State private var place = ""
    @State private var token = ""
    @State private var problem = ""
    @State private var busy = false
    var body: some View {
        Section("MCP servers") {
            ForEach(servers.all) { s in
                LabeledContent {
                    Button("Refresh") { Task { await servers.refresh(s) } }
                    Button("Remove") { servers.remove(s) }
                } label: {
                    Text(s.name)
                    Text(servers.trouble[s.id] ?? "\(s.tools.count) \(s.tools.count == 1 ? "tool" : "tools") · \(s.place)").lineLimit(1).truncationMode(.middle)
                        .help(s.place)
                }
            }
            if adding {
                TextField("Name", text: $name)
                TextField("Address or command", text: $place, prompt: Text("https://… or npx …"))
                if place.hasPrefix("http") { SecureField("Access token, if it needs one", text: $token) }
                if !problem.isEmpty { Text(problem).font(.caption).foregroundStyle(.red) }
                HStack {
                    if busy { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Cancel") { reset() }
                    Button("Add") { Task { await add() } }.disabled(busy || name.isEmpty || place.isEmpty)
                }
            } else {
                Button("Add Server…") { adding = true }
            }
            Text("Their tools show up in the command bar as you type. A command runs a program on this Mac, so only add ones you trust.").font(.caption)
                .foregroundStyle(.secondary)
        }
    }
    private func add() async {
        busy = true
        problem = ""
        do {
            try await servers.add(name: name, place: place, token: token)
            reset()
        } catch { problem = error.localizedDescription }
        busy = false
    }
    private func reset() { (name, place, token, problem, adding) = ("", "", "", "", false) }
}
