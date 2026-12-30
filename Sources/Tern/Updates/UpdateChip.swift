import AppKit
import CryptoKit
import SwiftUI
import TernCore

/// Says in the sidebar that a new version is ready.
struct UpdateChip: View {
    private let updates = Updates.shared
    var body: some View {
        if case .ready(let r) = updates.stage {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle").font(.system(size: 12)).frame(width: 16)
                Text("Update ready").font(.system(size: 12, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
                Button("Restart") { updates.restart() }.buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 11).frame(height: 26).background(.primary.opacity(0.2), in: Capsule())
            }
            .padding(.leading, 9).padding(.trailing, 7).frame(height: 38)
            .background(.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 11)).help("Tern \(r.version)\n\(r.notes)")
        }
    }
}
