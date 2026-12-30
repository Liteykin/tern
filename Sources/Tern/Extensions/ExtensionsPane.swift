import AppKit
import SwiftUI
import TernCore
import WebKit

@available(macOS 15.4, *)
struct ExtensionsPane: View {
    private let all = Extensions.shared
    @State private var note = ""
    @State private var isBusy = false
    @State private var others: [OtherBrowsers.Found] = []
    @State private var safari: [SafariExtensions.Found] = []
    @AppStorage("extensionUpdates", store: Core.defaults) private var updates = true

    var body: some View {
        Form {
            Section {
                if all.all.isEmpty { Text("No extensions yet").foregroundStyle(.secondary) }
                ForEach(all.all) { ExtensionRow(addOn: $0, note: $note) }
            }
            Section {
                HStack {
                    ForEach([ExtensionShop.chrome, .firefox, .edge], id: \.self) { shop in Button(shop.title) { all.show(shop.home) } }
                    Spacer()
                    Button("From a File…") { Task { note = await all.choose(in: NSApp.keyWindow) } }
                }
                Hint(text: note.isEmpty ? "Find an extension in a store and press Add to Tern on its page. Files can be CRX, XPI, ZIP or a folder." : note)
            }
            let missing = others.filter { all[$0.listing] == nil }
            if !missing.isEmpty {
                Section("In Your Other Browsers") {
                    ForEach(missing) { o in
                        HStack {
                            if let i = o.icon.flatMap(NSImage.init(contentsOf:)) { Image(nsImage: i).resizable().frame(width: 20, height: 20) }
                            Text(o.name).lineLimit(1)
                            Text(o.browsers.formatted(.list(type: .and))).foregroundStyle(.secondary)
                            Spacer()
                            Button(all.adding.contains(o.listing) ? "Adding…" : "Add") { add(o.listing) }.disabled(all.adding.contains(o.listing))
                        }
                    }
                    Hint(text: "Tern gets its own copy from the store. What an extension saved in the other browser stays there.")
                }
            }
            let apps = safari.filter { all[$0.id] == nil }
            if !apps.isEmpty {
                Section("Safari Extensions on This Mac") {
                    ForEach(apps) { s in
                        HStack {
                            Text(s.name).lineLimit(1)
                            Text(s.app).foregroundStyle(.secondary)
                            Spacer()
                            Button("Add") { Task { await tell { try await all.add(s, in: NSApp.keyWindow) } } }
                        }
                    }
                }
            }
            Section {
                Toggle("Keep extensions up to date", isOn: $updates)
                HStack {
                    Button(isBusy ? "Looking…" : "Look for Updates") {
                        isBusy = true
                        Task {
                            do {
                                let n = try await all.update()
                                note = n == 0 ? "Everything is up to date." : n == 1 ? "1 extension was updated." : "\(n) extensions were updated."
                            } catch { note = error.localizedDescription }
                            isBusy = false
                        }
                    }.disabled(isBusy)
                    Spacer()
                }
                Hint(
                    text:
                        "Tern runs on WebKit. Most extensions made for Chrome and Firefox work, except those that steer pages like a debugger, record tabs, or block ads the old way."
                )
            }
        }.task {
            guard !Core.isTrial else { return }
            async let a = OtherBrowsers.extensions(), b = SafariExtensions.all()
            (others, safari) = await (a, b)
        }
    }
    private func add(_ listing: ExtensionShop.Listing) { Task { await tell { try await all.add(listing, in: NSApp.keyWindow) } } }
    private func tell(_ work: () async throws -> AddOn?) async {
        do { note = try await work().map { "Added \($0.name)." } ?? "" } catch { note = error.localizedDescription }
    }
}

@available(macOS 15.4, *)
private struct ExtensionRow: View {
    let addOn: AddOn
    @Binding var note: String
    @State private var isOpen = false
    private let all = Extensions.shared
    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            VStack(alignment: .leading, spacing: 8) {
                let powers = addOn.manifest?.powers ?? []
                if let text = addOn.manifest?.summary, !text.isEmpty { Text(text).foregroundStyle(.secondary) }
                ForEach(powers, id: \.self) { Text("•  \($0)").font(.callout) }
                ForEach(addOn.manifest?.limits ?? [], id: \.self) { Text("Does not work in Tern: \($0)").font(.callout).foregroundStyle(.secondary) }
                ForEach(addOn.record.blocked.sorted(), id: \.self) { host in
                    HStack {
                        Text("Does not run on \(host)").font(.callout)
                        Button("Allow") { if let url = URL(string: "https://\(host)/") { addOn.block(false, on: url) } }.buttonStyle(.link)
                    }
                }
                if !addOn.faults.isEmpty {
                    DisclosureGroup("Errors in its scripts") {
                        Text(addOn.faults.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled).frame(
                            maxWidth: .infinity, alignment: .leading)
                    }.font(.callout)
                }
                HStack {
                    Toggle(
                        "Button in the sidebar",
                        isOn: Binding {
                            addOn.record.isPinned
                        } set: {
                            addOn.record.isPinned = $0
                        }
                    ).toggleStyle(.checkbox)
                    Spacer()
                    if addOn.context?.optionsPageURL != nil { Button("Options") { addOn.openOptions() } }
                    Button("Remove") { all.remove(addOn) }
                }
            }.padding(.vertical, 4)
        } label: {
            HStack(spacing: 10) {
                ExtensionIcon(addOn: addOn, size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(addOn.name).lineLimit(1)
                        Text(addOn.record.version).foregroundStyle(.secondary).font(.caption)
                    }
                    if let problem = addOn.problem { Text(problem).font(.caption).foregroundStyle(.red).lineLimit(2) }
                    if let new = addOn.record.waiting, let listing = addOn.record.listing {
                        HStack(spacing: 6) {
                            Text("Version \(new) wants more permissions.").font(.caption)
                            Button("Review") { Task { do { _ = try await all.add(listing, in: NSApp.keyWindow) } catch { note = error.localizedDescription } } }
                                .buttonStyle(.link)
                                .font(.caption)
                        }
                    }
                }
                Spacer()
                Toggle(
                    "On",
                    isOn: Binding {
                        addOn.record.isOn
                    } set: { on in
                        Task { await all.set(addOn, on: on) }
                    }
                ).toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .accessibilityLabel("\(addOn.name) is on")
            }
        }
    }
}
