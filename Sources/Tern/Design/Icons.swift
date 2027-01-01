import SwiftUI
import TernCore

struct SiteIcon: View {
    private let icons = Icons.shared
    var item: Item?
    var url: URL?
    var size: CGFloat = 16
    var body: some View {
        if item?.isNote == true, (item?.icon ?? "").isEmpty {
            Image(systemName: item?.isEasel == true ? "scribble.variable" : "note.text").font(.system(size: size * 0.8)).frame(width: size, height: size)
        } else if let e = item?.icon, !e.isEmpty {
            Text(e).font(.system(size: size * 0.85)).frame(width: size, height: size)
        } else if let i = icons.image(item?.url ?? url) {
            Image(nsImage: i).resizable().interpolation(.high).scaledToFit()
                .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size * 0.22))
        } else {
            let letter = ((item?.url ?? url)?.host ?? "").replacingOccurrences(of: "www.", with: "").prefix(1).uppercased()
            RoundedRectangle(cornerRadius: size * 0.28).fill(.primary.opacity(0.16)).frame(width: size, height: size)
                .overlay { Text(letter.isEmpty ? "•" : letter).font(.system(size: size * 0.6, weight: .semibold, design: .rounded)) }
        }
    }
}

struct SpaceIcon: View {
    var name: String
    var body: some View {
        if NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil {
            Image(systemName: name)
        } else if name.unicodeScalars.first?.properties.isEmoji == true, !name.first!.isASCII {
            Text(name)
        } else {
            Image(systemName: "circle.grid.2x1")
        }
    }
}

/// Gives compact chrome buttons crisp, responsive press feedback at the display's native refresh rate.
struct TactileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.91 : 1)
            .animation(.snappy(duration: 0.14), value: configuration.isPressed)
    }
}

struct IconButton: View {
    var symbol: String
    var help: String
    var on = true
    var size: CGFloat = 26
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size < 24 ? 12 : 13, weight: .medium)).frame(width: size, height: 26)
                .background(.primary.opacity(hover && on ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(TactileButtonStyle())
        .opacity(on ? (hover ? 1 : 0.85) : 0.3)
        .animation(.snappy(duration: 0.13), value: hover)
        .disabled(!on).onHover { hover = $0 }.help(help).accessibilityLabel(help)
    }
}

struct HoverRow: ButtonStyle {
    private struct Label: View {
        let c: ButtonStyleConfiguration
        @State private var hover = false
        var body: some View {
            c.label
                .background(.primary.opacity(c.isPressed ? 0.15 : hover ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 8))
                .animation(.snappy(duration: 0.12), value: hover)
                .onHover { hover = $0 }
        }
    }
    func makeBody(configuration: Configuration) -> some View { Label(c: configuration) }
}
