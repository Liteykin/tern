import AppKit
import SwiftUI
import TernCore
import WebKit

/// The Settings window, one toolbar tab per topic.
@MainActor final class SettingsTabs: NSTabViewController {
    /// Opens the settings at one topic.
    static func show(_ title: String) {
        AppDelegate.shared.showSettings(nil)
        guard let tabs = AppDelegate.shared.settingsTabs,
            let n = tabs.tabViewItems.firstIndex(where: { $0.label == title || $0.viewController?.title == title })
        else { return }
        tabs.selectedTabViewItemIndex = n
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        tabStyle = .toolbar
        add("General", "gearshape", GeneralPane())
        add("iCloud", "icloud", ICloudPane())
        add("Links", "link", LinksPane())
        add("Connections", "point.3.connected.trianglepath.dotted", ConnectionsPane())
        add("Passwords", "key", PasswordsPane())
        add("Privacy", "hand.raised", PrivacyPane())
        if #available(macOS 15.4, *) { add("Extensions", "puzzlepiece.extension", ExtensionsPane()) }
        add("Intelligence", "wand.and.stars", IntelligencePane())
        add("Assistants", "sparkle", AssistantsPane())
        add("Shortcuts", "keyboard", ShortcutsPane())
        add("Advanced", "slider.horizontal.3", AdvancedPane())
    }
    private func add(_ title: String, _ symbol: String, _ view: @autoclosure @escaping () -> some View) {
        let pane = SettingsPage {
            NSHostingController(
                rootView: AnyView(view().formStyle(.grouped).scrollDisabled(true).frame(width: 700).fixedSize(horizontal: false, vertical: true)))
        }
        pane.title = title
        let t = NSTabViewItem(viewController: pane)
        t.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        addTabViewItem(t)
    }
}

/// One tab of the settings. What it shows exists only while it is on screen.
private final class SettingsPage: NSViewController {
    private let make: () -> NSHostingController<AnyView>
    init(_ make: @escaping () -> NSHostingController<AnyView>) {
        self.make = make
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = NSView()
        fill()
    }
    override func viewWillAppear() {
        super.viewWillAppear()
        fill()
    }
    override func viewDidDisappear() {
        super.viewDidDisappear()
        for child in children {
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
    }
    override func preferredContentSizeDidChange(for c: NSViewController) { preferredContentSize = c.preferredContentSize }

    private func fill() {
        guard children.isEmpty else { return }
        let host = make()
        host.sizingOptions = .preferredContentSize
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.width, .height]
        view.addSubview(host.view)
        preferredContentSize = host.view.fittingSize
    }
}

/// Reads and writes one setting.
@MainActor func setting<T>(_ key: WritableKeyPath<BrowserSettings, T>) -> Binding<T> {
    Binding {
        Core.shared.state.settings[keyPath: key]
    } set: { v in
        var s = Core.shared.state.settings
        s[keyPath: key] = v
        Core.shared.save(s)
    }
}

struct Hint: View {
    var text: String
    var body: some View { Text(text).font(.caption).foregroundStyle(.secondary) }
}
