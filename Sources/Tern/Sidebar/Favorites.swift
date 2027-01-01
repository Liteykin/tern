import SwiftUI
import TernCore
import UniformTypeIdentifiers

struct FavoritesGrid: View {
    let win: WindowModel
    let core: Core
    private let drag = Drag.shared
    var body: some View {
        let ids = win.favorites
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: 6)], spacing: 6) {
            ForEach(Array(ids.enumerated()), id: \.element) { n, id in
                if let item = core.state.items[id] {
                    FavoriteTile(win: win, core: core, item: item, index: n, selected: win.selectedID == id, targeted: drag.target == id)
                }
            }
        }
        .frame(minHeight: ids.isEmpty ? 12 : 0)
        .contentShape(Rectangle())
        .onDrop(of: [.text], delegate: RowDrop(win: win, id: "favorites", place: .favorites(profile: win.space.profile), index: ids.count, height: 0))
        .overlay {
            if ids.isEmpty, drag.target == "favorites" {
                RoundedRectangle(cornerRadius: 8).stroke(.primary.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [4]))
            }
        }
    }
}

private struct FavoriteTile: View {
    let win: WindowModel
    let core: Core
    let item: Item
    let index: Int
    let selected: Bool
    let targeted: Bool
    @State private var hover = false

    var body: some View {
        SiteIcon(item: item, size: 18)
            .frame(maxWidth: .infinity).frame(height: 44)
            .background(.primary.opacity(selected ? 0.3 : hover ? 0.19 : 0.12), in: RoundedRectangle(cornerRadius: 11))
            .overlay { if targeted { RoundedRectangle(cornerRadius: 11).stroke(.primary.opacity(0.8), lineWidth: 2) } }
            .scaleEffect(hover && !selected ? 1.025 : 1)
            .animation(.snappy(duration: 0.14), value: hover)
            .animation(.snappy(duration: 0.16), value: selected)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture {
                win.click(item.id, NSEvent.modifierFlags.intersection([.command, .option]) == [.command, .option] ? [.command, .option] : [])
            }
            .onDrag {
                Drag.shared.begin(item.id, win)
                return NSItemProvider(object: (item.tab?.url ?? "") as NSString)
            }
            .onDrop(of: [.text], delegate: RowDrop(win: win, id: item.id, place: .favorites(profile: win.space.profile), index: index, height: 0))
            .contextMenu { ItemMenu(win: win, core: core, item: item) }
            .help(item.label).accessibilityElement().accessibilityLabel(item.label).accessibilityAddTraits(.isButton)
            .accessibilityAction { win.select(item.id) }
    }
}
