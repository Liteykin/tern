import AppKit
import SwiftUI
import TernCore
import WebKit

/// The Assistants tab in Settings.
struct AssistantsPane: View {
    private let core = Core.shared
    private let assistant = Assistant.shared
    @State private var note = ""
    @State private var agents: [Agent] = []
    @State private var looked = false
    @State private var busy: String?
    @State private var news = ""
    /// macOS runs apps that were just downloaded from a place that is gone the next day.
    private var isMoved: Bool { Agent.program.contains("/AppTranslocation/") }

    /// Reads the settings of every agent, so it stays off the main thread.
    @concurrent private nonisolated static func look() async -> [Agent] { Agent.list() }

    private func change(_ agent: Agent) {
        busy = agent.id
        news = ""
        Task {
            let on = agent.state != .on
            do {
                try await Agent.connect(agent.id, on)
                let more = core.state.settings.assistants == "off" ? " Choose above what assistants may do." : ""
                news = on ? "\(agent.name) can use Tern the next time it starts.\(more)" : "\(agent.name) no longer knows about Tern."
            } catch { news = error.localizedDescription }
            agents = await Self.look()
            busy = nil
        }
    }

    var body: some View {
        Form {
            Section {
                Picker(
                    "Assistants may",
                    selection: Binding {
                        core.state.settings.assistants
                    } set: { v in
                        var s = core.state.settings
                        s.assistants = v
                        core.save(s)
                    }
                ) {
                    Text("Do nothing").tag("off")
                    Text("Read my tabs and pages").tag("read")
                    Text("Read and do things for me").tag("full")
                }
                Text(
                    "Lets LLM apps on this Mac use Tern through MCP, with the sites you are signed in to. Tern asks you the first time each one connects. Private windows and saved passwords stay out of reach."
                )
                .font(.caption).foregroundStyle(.secondary)
            }
            Section("Agents on this Mac") {
                if isMoved { Text("Move Tern to your Applications folder first, so that agents can find it again.").font(.caption).foregroundStyle(.secondary) }
                ForEach(agents) { a in
                    LabeledContent {
                        if busy == a.id {
                            ProgressView().controlSize(.small)
                        } else if a.state == .other {
                            Text("Has another “tern”").foregroundStyle(.secondary)
                        } else {
                            Button(a.state == .on ? "Disconnect" : a.state == .old ? "Reconnect" : "Connect") { change(a) }.disabled(
                                busy != nil || (isMoved && a.state != .on)
                            )
                            .accessibilityLabel("\(a.state == .on ? "Disconnect" : "Connect") \(a.name)")
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(a.name)
                            if a.state == .on { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Connected") }
                        }
                    }.help("Changes one entry in \(a.file) and nothing else")
                }
                if agents.isEmpty { Text(looked ? "None found. Any other agent can be set up below." : "Looking…").foregroundStyle(.secondary) }
                if !news.isEmpty { Text(news).font(.caption).foregroundStyle(.secondary) }
            }
            .task {
                agents = await Self.look()
                looked = true
            }
            Section("Set up any other agent") {
                LabeledContent("Agents that only have a shell") {
                    Button("Copy Instructions") {
                        copy(
                            "To use my web browser, run: '\(Agent.program)' run '<JavaScript>'. For the functions it offers, run: '\(Agent.program)' functions")
                    }
                }
                LabeledContent("By command, as in Claude Code") {
                    Button("Copy Command") { copy("claude mcp add --scope user tern -- '\(Agent.program)' mcp") }
                }
                LabeledContent("By settings file") {
                    Button("Copy Settings") { copy("{\n  \"mcpServers\": {\n    \"tern\": { \"command\": \"\(Agent.program)\", \"args\": [\"mcp\"] }\n  }\n}") }
                }
                if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            if !assistant.known.isEmpty {
                Section("Always allowed") {
                    ForEach(assistant.known, id: \.self) { n in LabeledContent(n) { Button("Remove") { assistant.known.removeAll { $0 == n } } } }
                }
            }
        }
    }
    private func copy(_ t: String) {
        WindowModel.clipboard.clearContents()
        WindowModel.clipboard.setString(t, forType: .string)
        note = "Copied."
    }
}
