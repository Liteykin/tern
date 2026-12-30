import SwiftUI
import TernCore

/// Changes how one site looks. The page updates as you type.
struct StyleEditor: View {
    let win: WindowModel
    let core: Core
    let host: String
    @State private var css = ""
    @State private var on = true
    @State private var ready = false
    @State private var picking = false
    private let fonts = [("System", "-apple-system"), ("Rounded", "ui-rounded"), ("Serif", "ui-serif"), ("Mono", "ui-monospace")]

    var body: some View {
        Card(width: 320) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Site Style").font(.system(size: 14, weight: .semibold))
                        Text(host).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Toggle("On", isOn: $on).toggleStyle(.switch).labelsHidden()
                }
                HStack {
                    Menu("Font") { ForEach(fonts, id: \.1) { f in Button(f.0) { add("body, body * { font-family: \(f.1) !important; }") } } }
                    Menu("Size") { ForEach([90, 110, 125, 150], id: \.self) { n in Button("\(n)%") { add("html { zoom: \(n)%; }") } } }
                    Button(picking ? "Click it…" : "Hide…") { hide() }.disabled(picking).help("Click something on the page to hide it")
                }
                TextEditor(text: $css).font(.system(size: 12, design: .monospaced)).scrollContentBackground(.hidden)
                    .padding(6).frame(height: 220).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    Button("Remove", role: .destructive) {
                        css = ""
                        win.overlay = nil
                    }.disabled(css.isEmpty)
                    Spacer()
                    Button("Done") {
                        win.overlay = nil
                        win.focusPage()
                    }.keyboardShortcut(.defaultAction)
                }
            }.padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(24)
        .onAppear {
            if let s = core.state.styles.first(where: { $0.host == host }) { (css, on) = (s.css, s.on) }
            ready = true
        }
        .onChange(of: css) { save() }.onChange(of: on) { save() }
    }
    private func save() { if ready { core.save(SiteStyle(host: host, css: css, on: on)) } }
    private func add(_ rule: String) { css += (css.isEmpty || css.hasSuffix("\n") ? "" : "\n") + rule + "\n" }
    private func hide() {
        picking = true
        Task {
            if let s = await win.pickElement() { add("\(s) { display: none !important; }") }
            picking = false
        }
    }
}
