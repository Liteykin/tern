import AppKit
import SwiftUI
import TernCore
import WebKit

struct LinksPane: View {
    private let core = Core.shared
    var body: some View {
        Form {
            Section {
                Picker("Open links from other apps in", selection: setting(\.outsideLinks)) {
                    Text("A Little Tern").tag("mini")
                    Text("A new tab").tag("tab")
                }
                Picker("Close Little Terns nobody uses after", selection: setting(\.littleHours)) {
                    ForEach([1.0, 6, 12, 24], id: \.self) { Text($0 == 1 ? "1 hour" : "\(Int($0)) hours").tag($0) }
                    Text("Never").tag(0.0)
                }
                Toggle("Preview links to other sites from pinned tabs", isOn: setting(\.linkPreviews))
                Toggle("Show a picture when the pointer rests on a tab", isOn: setting(\.hoverPreviews))
            }
            Section("Always open in a Space") { RuleList(core: core) }
        }
    }
}

/// Sites the user added, for searching with Tab.
struct SiteList: View {
    let core: Core
    var body: some View {
        ForEach(Array(core.state.settings.sites.enumerated()), id: \.offset) { n, s in
            HStack {
                SiteIcon(url: URL(string: s.url.replacingOccurrences(of: "%s", with: "")), size: 18)
                    .task(id: s.url) {
                        // Not while the address is still being typed.
                        guard s.url.contains("%s"), (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                        await Icons.shared.fetch(URL(string: s.url.replacingOccurrences(of: "%s", with: "")))
                    }
                TextField("Name", text: field(n, \.name), prompt: Text("Name")).labelsHidden().frame(width: 110)
                TextField("Short name", text: field(n, \.key), prompt: Text("Short")).labelsHidden().frame(width: 56)
                TextField("Address", text: field(n, \.url), prompt: Text(verbatim: "https://example.com/search?q=%s")).labelsHidden()
                    .foregroundStyle(s.url.isEmpty || (s.url.hasPrefix("http") && s.url.contains("%s")) ? .primary : Color.red).help(
                        "%s stands for the words to look for")
                Button {
                    change { $0.remove(at: n) }
                } label: {
                    Image(systemName: "minus.circle")
                }.buttonStyle(.plain).accessibilityLabel("Remove Site")
            }
        }
        Button("Add Site") { change { $0.append(OwnSite()) } }
    }
    private func field(_ n: Int, _ key: WritableKeyPath<OwnSite, String>) -> Binding<String> {
        Binding {
            core.state.settings.sites.indices.contains(n) ? core.state.settings.sites[n][keyPath: key] : ""
        } set: { new in
            change { if $0.indices.contains(n) { $0[n][keyPath: key] = new } }
        }
    }
    private func change(_ act: (inout [OwnSite]) -> Void) {
        var s = core.state.settings
        act(&s.sites)
        core.save(s)
    }
}

private struct RuleList: View {
    let core: Core
    var body: some View {
        ForEach(Array(core.state.rules.enumerated()), id: \.offset) { n, r in
            HStack {
                TextField("Address contains", text: Binding(get: { r.text }, set: { change(n, LinkRule(text: $0, space: r.space)) })).labelsHidden()
                Picker("", selection: Binding(get: { r.space }, set: { change(n, LinkRule(text: r.text, space: $0)) })) {
                    ForEach(core.state.spaces) { Text($0.title).tag($0.id) }
                }.labelsHidden().frame(width: 130)
                Button {
                    core.change { _ = $0.rules.remove(at: n) }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.plain).accessibilityLabel("Remove Rule")
            }
        }
        Button("Add Rule") { core.change { $0.rules.append(LinkRule(text: "", space: $0.spaces[0].id)) } }
    }
    private func change(_ n: Int, _ r: LinkRule) {
        core.change { if $0.rules.indices.contains(n) { $0.rules[n] = r } }
    }
}
