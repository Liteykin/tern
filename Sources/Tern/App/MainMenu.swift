import AppKit
import CoreSpotlight
import Observation
import SwiftUI
import TernCore
import WebKit

/// Shortcuts written the way menus show them, such as `⇧⌘E`.
enum Keys {
    private static let signs: [(NSEvent.ModifierFlags, Character)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
    private static let names: [(Int, Character)] = [
        (NSUpArrowFunctionKey, "↑"), (NSDownArrowFunctionKey, "↓"), (NSLeftArrowFunctionKey, "←"), (NSRightArrowFunctionKey, "→"),
        (32, "␣"), (13, "↩"), (9, "⇥"), (127, "⌫"),
    ]
    static func text(_ key: String, _ mods: NSEvent.ModifierFlags) -> String {
        guard let c = key.unicodeScalars.first else { return "" }
        return String(signs.filter { mods.contains($0.0) }.map(\.1)) + (names.first { $0.0 == Int(c.value) }.map { String($0.1) } ?? key.uppercased())
    }
    static func read(_ t: String) -> (key: String, mods: NSEvent.ModifierFlags) {
        var mods: NSEvent.ModifierFlags = [], key = ""
        for c in t {
            if let s = signs.first(where: { $0.1 == c }) {
                mods.insert(s.0)
            } else {
                key = names.first { $0.1 == c }.map { String(UnicodeScalar($0.0)!) } ?? c.lowercased()
            }
        }
        return (key, mods)
    }
    /// The shortcut someone just pressed, or nothing when it has no ⌘, ⌃ or ⌥ and would get in the way of typing.
    static func pressed(_ e: NSEvent) -> String? {
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        guard !mods.subtracting(.shift).isEmpty, let key = e.characters(byApplyingModifiers: []), !key.isEmpty else { return nil }
        return text(key, mods)
    }
}

@MainActor enum MainMenu {
    private static func item(_ title: String, _ name: String, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let own = Core.shared.state.settings.shortcuts[name].map(Keys.read)
        let i = NSMenuItem(title: title, action: #selector(AppDelegate.run(_:)), keyEquivalent: own?.key ?? key)
        i.keyEquivalentModifierMask = own?.mods ?? mods
        i.representedObject = name
        i.target = AppDelegate.shared
        return i
    }
    private static func plain(_ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        return i
    }
    private static func arrow(_ c: Int) -> String { String(UnicodeScalar(c)!) }

    /// Every menu command, for the Shortcuts tab in Settings.
    static func each() -> [(menu: String, item: NSMenuItem)] {
        (NSApp.mainMenu?.items ?? []).flatMap { top in
            (top.submenu?.items ?? []).filter { !$0.isSeparatorItem && $0.submenu == nil }.map { (top.submenu?.title ?? "", $0) }
        }
    }

    /// Commands in the menus, by the name the command bar and MCP use.
    static var names: [String] { each().compactMap { $0.item.representedObject as? String } }
    static func title(_ name: String) -> String {
        each().first { $0.item.representedObject as? String == name }?.item.title.replacingOccurrences(of: "…", with: "") ?? name
    }

    /// The command that already has these keys.
    static func user(of keys: String, except name: String) -> String? {
        each().first { $0.item.representedObject as? String != name && Keys.text($0.item.keyEquivalent, $0.item.keyEquivalentModifierMask) == keys }?.item.title
    }

    static func build() -> NSMenu {
        let up = arrow(NSUpArrowFunctionKey), down = arrow(NSDownArrowFunctionKey)
        let left = arrow(NSLeftArrowFunctionKey), right = arrow(NSRightArrowFunctionKey)
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu()
        NSApp.servicesMenu = services.submenu
        let window = NSMenu(title: "Window")
        let menus: [(String, [NSMenuItem])] = [
            (
                "Tern",
                [
                    plain("About Tern", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
                ] + (Updates.shared.isOffered ? [plain("Check for Updates…", #selector(AppDelegate.checkForUpdates(_:)))] : []) + [
                    .separator(),
                    item("Settings…", "settings", ","), item("Import from Another Browser…", "import_browser"), .separator(), services, .separator(),
                    plain("Hide Tern", #selector(NSApplication.hide(_:)), "h"),
                    plain("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                    plain("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(),
                    plain("Quit Tern", #selector(NSApplication.terminate(_:)), "q"),
                ]
            ),
            (
                "File",
                [
                    item("New Tab…", "new_tab", "t"), item("New Window", "new_window", "n"),
                    item("New Private Window", "new_private", "n", [.command, .shift]),
                    item("New Little Tern", "new_mini", "n", [.command, .option]),
                    item("New Easel", "new_easel", "e", .control), item("New Note", "new_note", "n", .control),
                    item("New Note in Split", "new_note_split", "n", [.control, .option]), .separator(),
                    item("Open Address…", "address", "l"), item("Restore Last Closed Tab", "restore", "t", [.command, .shift]),
                    item("Open in Space", "keep", "o"), .separator(),
                    item("Close Tab", "close", "w"), plain("Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift]), .separator(),
                    item("Share…", "share"), item("Capture Page", "capture", "2", [.command, .shift]),
                    item("Save Page As…", "save_page", "s", [.command, .shift]), item("Print…", "print", "p"),
                ]
            ),
            (
                "Edit",
                [
                    plain("Undo", Selector(("undo:")), "z"), plain("Redo", Selector(("redo:")), "z", [.command, .shift]), .separator(),
                    plain("Cut", #selector(NSText.cut(_:)), "x"), plain("Copy", #selector(NSText.copy(_:)), "c"),
                    item("Copy URL", "copy_url", "c", [.command, .shift]), item("Copy URL as Markdown", "copy_markdown", "c", [.command, .shift, .option]),
                    item("Copy Selection as Quote", "copy_quote", "c", [.command, .shift, .control]),
                    plain("Paste", #selector(NSText.paste(_:)), "v"),
                    plain("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .shift]),
                    plain("Select All", #selector(NSText.selectAll(_:)), "a"), .separator(),
                    item("Find…", "find", "f"), item("Find Next", "find_next", "g"), item("Find Previous", "find_previous", "g", [.command, .shift]),
                ]
            ),
            (
                "View",
                [
                    item("Show or Hide Sidebar", "toggle_sidebar", "s"), item("Reveal Current Tab", "reveal", " ", .control), .separator(),
                    item("Reload", "reload", "r"), item("Reload Without Cache", "reload_origin", "r", [.command, .shift]), item("Stop", "stop", "."),
                    .separator(),
                    item("Add Split View", "add_split", "=", [.control, .shift]), item("Separate This Pane", "close_pane", "-", [.control, .shift]),
                    .separator(),
                    item("Actual Size", "zoom_reset", "0"), item("Zoom In", "zoom_in", "="), item("Zoom Out", "zoom_out", "-"), .separator(),
                    item("Show or Hide Toolbar", "toggle_toolbar", "d", [.command, .shift]), item("Summarize This Page", "summarize"),
                    item("Translate This Page", "translate"), item("Site Style…", "style"), item("View Source", "source", "u", [.command, .option]),
                    item("Show Web Inspector", "inspector", "i", [.command, .option]), .separator(),
                    plain("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
                ]
            ),
            (
                "Spaces",
                [
                    item("New Space…", "new_space"), .separator(),
                    item("Next Space", "next_space", right, [.command, .option]), item("Previous Space", "previous_space", left, [.command, .option]),
                ]
            ),
            (
                "Tabs",
                [
                    item("Pin or Unpin Tab", "toggle_pin", "d"), item("New Folder", "new_folder", "n", [.control, .shift]), .separator(),
                    item("Next Tab", "next_tab", down, [.command, .option]), item("Previous Tab", "previous_tab", up, [.command, .option]), .separator(),
                    item("Sort Tabs into Folders", "tidy"), item("Clear Unpinned Tabs", "clear_today", "k", [.command, .shift]),
                ]
            ),
            (
                "Archive",
                [
                    item("Back", "back", "["), item("Forward", "forward", "]"), .separator(),
                    item("View Archive", "archive", "l", [.command, .shift]), item("View History", "history", "y"),
                    item("View Downloads", "downloads", "j", [.command, .shift]),
                ]
            ),
            ("Window", [plain("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), plain("Zoom", #selector(NSWindow.performZoom(_:)))]),
        ]
        let bar = NSMenu()
        for (title, items) in menus {
            let m = title == "Window" ? window : NSMenu(title: title)
            for item in items { m.addItem(item) }
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = m
            bar.addItem(top)
        }
        NSApp.windowsMenu = window
        return bar
    }
}
