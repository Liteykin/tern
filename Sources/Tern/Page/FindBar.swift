import SwiftUI
import WebKit

struct FindBar: View {
    @Bindable var win: WindowModel
    @FocusState private var on: Bool
    @State private var new = ""
    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    TextField(Intelligence.isReady ? "Find, or ask about this page" : "Find in page", text: $win.findText).textFieldStyle(.plain).frame(
                        width: 220
                    ).focused($on)
                        .onSubmit {
                            if NSEvent.modifierFlags.contains(.command) { ask() } else { win.find(back: NSEvent.modifierFlags.contains(.shift)) }
                            on = true
                        }
                        .onChange(of: win.findText) { win.find() }
                        .onExitCommand { close() }
                    if win.findMissed, !win.findText.isEmpty { Text("No matches").font(.system(size: 11)).foregroundStyle(.secondary) }
                    if Intelligence.isReady { IconButton(symbol: "sparkles", help: "Ask About This Page (⌘↩)") { ask() } }
                    IconButton(symbol: "chevron.up", help: "Previous Match") { win.find(back: true) }
                    IconButton(symbol: "chevron.down", help: "Next Match") { win.find() }
                    IconButton(symbol: "xmark", help: "Close") { close() }
                }.frame(height: 38)
                if win.page?.isNote == true {
                    HStack {
                        TextField("Replace with", text: $new).textFieldStyle(.plain).onSubmit { win.replace(with: new) }
                        Button("Replace All") { win.replace(with: new) }
                    }.frame(height: 34)
                }
            }.padding(.leading, 12).padding(.trailing, 5).fixedSize()
                .background(Surface(radius: 11)).shadow(color: .black.opacity(0.22), radius: 12, y: 4)
            if let a = win.answer {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(a.title).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                        Spacer()
                        if a.busy { ProgressView().controlSize(.small) }
                    }
                    if !a.text.isEmpty { Text(a.text).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    Text("Written by your Mac’s own model, which can be wrong.").font(.system(size: 10)).foregroundStyle(.secondary)
                }.padding(14).frame(width: 360).background(Surface(radius: 12)).shadow(color: .black.opacity(0.22), radius: 14, y: 5)
            }
        }
        .animation(.snappy(duration: 0.2), value: win.answer)
        .onAppear {
            on = true
            Intelligence.warm()
        }
        .onDisappear { win.stopAsking() }
    }
    private func ask() { if win.findText.count > 1 { win.ask(win.findText) } else { win.ask(nil) } }
    private func close() {
        win.finding = false
        win.focusPage()
    }
}
