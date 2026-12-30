import AppKit
import SwiftUI
import TernCore

/// A form made from what a tool wants, with its answer below.
struct ToolPanel: View {
    let win: WindowModel
    let server: Server, tool: MCPClient.Tool
    @State private var values: [String: String] = [:]
    @State private var outcome: MCPClient.Outcome?
    @State private var problem = ""
    @State private var running: Task<Void, Never>?
    var body: some View {
        Card(width: 520) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(tool.title).font(.system(size: 17, weight: .semibold))
                        Spacer()
                        Text(server.name).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    if !tool.about.isEmpty { Text(tool.about).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(4).help(tool.about) }
                }
                if !tool.fields.isEmpty {
                    ScrollView { VStack(alignment: .leading, spacing: 10) { ForEach(tool.fields) { field($0) } }.padding(1) }.frame(maxHeight: 260).fixedSize(
                        horizontal: false, vertical: true)
                }
                if !problem.isEmpty { Text(problem).font(.system(size: 12)).foregroundStyle(.red).textSelection(.enabled) }
                if let o = outcome {
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(o.pictures.compactMap(NSImage.init(data:)).enumerated()), id: \.offset) {
                                Image(nsImage: $0.element).resizable().scaledToFit().frame(maxHeight: 240)
                            }
                            Text(o.text.isEmpty && o.pictures.isEmpty ? "Done." : o.text).font(.system(size: 13)).foregroundStyle(o.failed ? .red : .primary)
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if !tool.readsOnly { Text("This can make changes.").font(.system(size: 12)).foregroundStyle(.secondary) }
                    if let o = outcome, !o.text.isEmpty {
                        Button("Copy") {
                            WindowModel.clipboard.clearContents()
                            WindowModel.clipboard.setString(o.text, forType: .string)
                            win.say("Copied")
                        }
                    }
                    Spacer()
                    if running != nil { ProgressView().controlSize(.small) }
                    Button(outcome == nil ? "Cancel" : "Done") {
                        running?.cancel()
                        win.overlay = nil
                        win.focusPage()
                    }.keyboardShortcut(.cancelAction)
                    Button("Run", action: run).keyboardShortcut(.defaultAction).disabled(running != nil)
                }
            }.padding(22)
        }
        .onAppear {
            for f in tool.fields {
                // The page on screen is the likeliest thing to send.
                values[f.name] =
                    ["url", "uri", "link", "address"].contains(f.name.lowercased()) && f.start.isEmpty ? win.page?.url?.absoluteString ?? "" : f.start
            }
            if tool.readsOnly, !tool.fields.contains(where: \.isNeeded) { run() }
        }
    }
    @ViewBuilder private func field(_ f: ToolField) -> some View {
        let v = Binding {
            values[f.name] ?? ""
        } set: {
            values[f.name] = $0
        }
        VStack(alignment: .leading, spacing: 4) {
            if f.kind == .flag {
                Toggle(
                    f.title,
                    isOn: Binding {
                        v.wrappedValue == "true"
                    } set: {
                        v.wrappedValue = $0 ? "true" : "false"
                    }
                ).toggleStyle(.checkbox)
            } else {
                Text(f.isNeeded ? f.title : f.title + " (optional)").font(.system(size: 12, weight: .medium))
                if case .choice(let all) = f.kind {
                    Picker(f.title, selection: v) {
                        if !f.isNeeded || v.wrappedValue.isEmpty { Text("Choose").tag("") }
                        ForEach(all, id: \.self) { Text($0).tag($0) }
                    }.labelsHidden()
                } else {
                    TextField(f.kind == .json ? "JSON" : "", text: v, axis: f.kind == .long || f.kind == .json ? .vertical : .horizontal).lineLimit(1...5)
                        .textFieldStyle(.roundedBorder)
                }
            }
            if !f.hint.isEmpty { Text(f.hint).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2).help(f.hint) }
        }
    }
    private func run() {
        problem = ""
        do {
            var given: [String: JSON] = [:]
            for f in tool.fields { given[f.name] = try f.value(values[f.name] ?? "") }
            let arguments = JSON.object(given)
            running = Task {
                do {
                    let o = try await Servers.shared.run(tool, of: server, arguments)
                    if !Task.isCancelled { outcome = o }
                } catch {
                    if !Task.isCancelled {
                        outcome = nil
                        problem = error.localizedDescription
                    }
                }
                running = nil
            }
        } catch { problem = error.localizedDescription }
    }
}
