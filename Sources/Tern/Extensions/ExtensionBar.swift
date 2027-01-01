import AppKit
import SwiftUI
import TernCore
import WebKit

@available(macOS 15.4, *)
struct ExtensionIcon: View {
    let addOn: AddOn?
    var size: CGFloat = 18
    var image: NSImage?
    var body: some View {
        if let i = image ?? addOn?.icon(size * 2) {
            Image(nsImage: i).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: size, height: size)
        } else {
            Image(systemName: "puzzlepiece.extension").font(.system(size: size * 0.75)).frame(width: size, height: size)
        }
    }
}

/// The buttons of pinned extensions, under the address.
@available(macOS 15.4, *)
struct ExtensionBar: View {
    let win: WindowModel
    private let all = Extensions.shared
    var body: some View {
        let pinned = all.running.filter(\.record.isPinned)
        if !pinned.isEmpty, !win.core.isPrivate {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    ForEach(pinned) { ExtensionButton(win: win, addOn: $0) }
                    Spacer(minLength: 0)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(pinned) { ExtensionButton(win: win, addOn: $0) }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 2)
        }
    }
}

@available(macOS 15.4, *)
struct ExtensionButton: View {
    let win: WindowModel
    let addOn: AddOn
    @State private var hover = false
    var body: some View {
        // Reading these makes the button look again when the page or the extension changes.
        let _ = (addOn.look, win.page?.url)
        let action = addOn.action(on: win), isOff = action?.isEnabled == false && !addOn.opensPanel
        let badge = action?.badgeText ?? "", label = action?.label ?? ""
        Button {
            addOn.press(in: win)
        } label: {
            ExtensionIcon(addOn: addOn, size: 18, image: action?.icon(for: CGSize(width: 36, height: 36)))
                .opacity(isOff ? 0.4 : 1).frame(width: 30, height: 28)
                .background(.primary.opacity(hover ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 7))
                .overlay(alignment: .bottomTrailing) {
                    if !badge.isEmpty {
                        Text(badge).font(.system(size: 8.5, weight: .bold)).lineLimit(1).foregroundStyle(.white).padding(.horizontal, 3).frame(
                            minWidth: 13, minHeight: 12
                        )
                        .background(Color(red: 0.75, green: 0.18, blue: 0.2), in: RoundedRectangle(cornerRadius: 4)).fixedSize().offset(x: 2, y: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
        .background(Anchor(win: win, id: addOn.id))
        .help(label.isEmpty ? addOn.name : label).accessibilityLabel(badge.isEmpty ? addOn.name : "\(addOn.name), \(badge)")
        .contextMenu { ExtensionItems(win: win, addOn: addOn) }
    }
}

/// Marks where a button is, for the popup that comes out of it.
@available(macOS 15.4, *)
private struct Anchor: NSViewRepresentable {
    let win: WindowModel
    let id: String
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) { win.anchors.setObject(v, forKey: id as NSString) }
}

/// What can be done with an extension.
@available(macOS 15.4, *)
struct ExtensionItems: View {
    let win: WindowModel
    let addOn: AddOn
    var body: some View {
        let url = win.page?.url, host = url?.host()?.replacing("www.", with: "", maxReplacements: 1)
        if addOn.context?.optionsPageURL != nil { Button("Options") { addOn.openOptions() } }
        if addOn.manifest?.panel != nil { Button(win.panel?.id == addOn.id ? "Close Side Panel" : "Open Side Panel") { win.toggle(panelOf: addOn) } }
        if let start = addOn.context?.overrideNewTabPageURL { Button("Open Its New Tab Page") { Extensions.shared.show(start) } }
        Button(addOn.record.isPinned ? "Hide from Sidebar" : "Keep in Sidebar") { addOn.record.isPinned.toggle() }
        if let url, let host, ["http", "https"].contains(url.scheme) {
            let blocked = addOn.isBlocked(on: url)
            Button(blocked ? "Allow on \(host)" : "Do Not Run on \(host)") {
                addOn.block(!blocked, on: url)
                win.page?.reload()
            }
        }
        Divider()
        if let page = addOn.record.listing?.page { Button("Show in \(addOn.record.listing?.shop.title ?? "")") { win.open(page, .foreground) } }
        Button("Manage Extensions…") { SettingsTabs.show("Extensions") }
    }
}

/// All extensions, behind the puzzle piece beside the address.
@available(macOS 15.4, *)
struct ExtensionMenu: View {
    let win: WindowModel
    private let all = Extensions.shared
    var body: some View {
        if !all.running.isEmpty, !win.core.isPrivate {
            Menu {
                ForEach(all.running) { a in
                    let _ = a.look
                    Menu {
                        if a.manifest?.hasButton != false || a.opensPanel {
                            Button("Open") { a.press(in: win) }
                            Divider()
                        }
                        ExtensionItems(win: win, addOn: a)
                    } label: {
                        if let i = a.icon(16) { Image(nsImage: i) }
                        let badge = a.action(on: win)?.badgeText ?? ""
                        Text(badge.isEmpty ? a.name : "\(a.name)  (\(badge))")
                    } primaryAction: {
                        a.press(in: win)
                    }
                }
                Divider()
                Button("Manage Extensions…") { SettingsTabs.show("Extensions") }
            } label: {
                Image(systemName: "puzzlepiece.extension").font(.system(size: 12))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Extensions").accessibilityLabel("Extensions")
        }
    }
}

/// Items that extensions add to the menu of a tab.
@available(macOS 15.4, *)
struct ExtensionTabItems: View {
    let win: WindowModel
    let item: Item
    var body: some View {
        let face = Extensions.shared.faces.all[item.id]
        ForEach(Extensions.shared.running) { a in
            let items = face.flatMap { a.context?.menuItems(for: $0) } ?? []
            if !items.isEmpty { Menu(a.name) { MenuItems(items: items.count == 1 ? items[0].submenu?.items ?? items : items) } }
        }
    }
}
/// Items of the older kind of menu, shown in a new one.
private struct MenuItems: View {
    let items: [NSMenuItem]
    var body: some View {
        ForEach(items, id: \.self) { i in
            if i.isSeparatorItem {
                Divider()
            } else if let inner = i.submenu {
                Menu(i.title) { AnyView(MenuItems(items: inner.items)) }
            } else {
                Button((i.state == .on ? "✓ " : "") + i.title) { if let act = i.action { NSApp.sendAction(act, to: i.target, from: i) } }.disabled(!i.isEnabled)
            }
        }
    }
}

/// On the page of an extension in its store: the way to add it. It is part of the browser and not of the page.
@available(macOS 15.4, *)
struct ExtensionOffer: View {
    let win: WindowModel
    let tab: WebTab
    private let all = Extensions.shared
    @State private var problem = ""
    @State private var closed: ExtensionShop.Listing?
    var body: some View {
        if let listing = tab.url.flatMap(ExtensionShop.Listing.init(page:)), listing != closed {
            let known = all[listing], isBusy = all.adding.contains(listing)
            HStack(spacing: 10) {
                Image(systemName: "puzzlepiece.extension.fill").font(.system(size: 15)).foregroundStyle(win.space.palette.top)
                VStack(alignment: .leading, spacing: 1) {
                    Text(known.map(\.name) ?? "Add this extension?").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(problem.isEmpty ? known == nil ? listing.shop.title : "Added" : problem).font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: 230, alignment: .leading)
                if let known {
                    Button("Remove") { all.remove(known) }
                } else {
                    Button(isBusy ? "Adding…" : "Add to Tern") { add(listing) }.buttonStyle(.borderedProminent).tint(win.space.palette.top).disabled(isBusy)
                }
                IconButton(symbol: "xmark", help: "Close") { closed = listing }
            }
            .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 10).background(Surface()).padding(14)
            .transition(.opacity)
            .onChange(of: listing) { problem = "" }
        }
    }
    private func add(_ listing: ExtensionShop.Listing) {
        problem = ""
        Task {
            do { if let new = try await all.add(listing, in: win.window) { win.say("\(new.name) was added") } } catch { problem = error.localizedDescription }
        }
    }
}
