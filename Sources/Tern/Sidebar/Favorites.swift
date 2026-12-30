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
                    SiteIcon(item: item, size: 18)
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .background(.primary.opacity(win.selectedID == id ? 0.3 : 0.12), in: RoundedRectangle(cornerRadius: 11))
                        .overlay { if drag.target == id { RoundedRectangle(cornerRadius: 11).stroke(.primary.opacity(0.8), lineWidth: 2) } }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            win.click(id, NSEvent.modifierFlags.intersection([.command, .option]) == [.command, .option] ? [.command, .option] : [])
                        }
                        .onDrag {
                            Drag.shared.begin(id, win)
                            return NSItemProvider(object: (item.tab?.url ?? "") as NSString)
                        }
                        .onDrop(of: [.text], delegate: RowDrop(win: win, id: id, place: .favorites(profile: win.space.profile), index: n, height: 0))
                        .contextMenu { ItemMenu(win: win, core: core, item: item) }
                        .help(item.label).accessibilityElement().accessibilityLabel(item.label).accessibilityAddTraits(.isButton)
                        .accessibilityAction { win.select(id) }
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
