import AppKit
import SwiftUI
import TernCore
import WebKit

/// Shows in the sidebar while an assistant is using Tern, with a way to stop it.
struct AssistantChip: View {
    private let assistant = Assistant.shared
    var body: some View {
        if let b = assistant.busy {
            HStack(spacing: 8) {
                Image(systemName: "sparkle").font(.system(size: 12)).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(b.who).font(.system(size: 12, weight: .medium))
                    Text("is using Tern").font(.system(size: 11)).opacity(0.65)
                }.lineLimit(1)
                Spacer(minLength: 0)
                Button("Stop") {
                    var s = Core.shared.state.settings
                    s.assistants = "off"
                    Core.shared.save(s)
                }.buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 11).frame(height: 26).background(.primary.opacity(0.2), in: Capsule()).help("Turns assistant access off")
            }
            .padding(.leading, 9).padding(.trailing, 7).frame(height: 44)
            .background(.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 11))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
