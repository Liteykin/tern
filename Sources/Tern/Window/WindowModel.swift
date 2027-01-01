import AppKit
import Observation
import SwiftUI
import TernCore
import UniformTypeIdentifiers
import WebKit

enum Overlay: Equatable {
    case command(editing: Bool)
    case newSpace
    case editSpace(String)
    case welcome
    case importBrowser(String?)
    case style(String)
    case icon(String)
    case feed
    case tool(server: String, name: String)
}

/// What the Mac's own model said about the page.
struct Answer: Equatable {
    var title: String
    var text = ""
    var busy = true
}

struct HoverCard: Equatable {
    let id: String
    let y: CGFloat
}

enum LibraryTab: String, CaseIterable {
    case history = "History"
    case archive = "Archive"
    case downloads = "Downloads"
    var symbol: String {
        switch self {
        case .history: "clock"
        case .archive: "archivebox"
        case .downloads: "arrow.down.circle"
        }
    }
}

/// Everything one window knows: which Space and tab it shows, and what is open on top.
@MainActor @Observable final class WindowModel: NSObject {
    /// Replaced during tests so they leave the real clipboard alone.
    static var clipboard = NSPasteboard.general
    let core: Core
    /// The one page of a Little Tern. Such a window has no tabs, so what needs them happens in the browser window.
    let lone: WebTab?
    @ObservationIgnored weak var window: NSWindow?
    /// The parts of the window that move. They are told first, and the model changes right after.
    @ObservationIgnored weak var stage: Stage?
    @ObservationIgnored weak var pager: SpacePager?
    @ObservationIgnored private var pointedAt: String?
    @ObservationIgnored weak var bar: BarStage?
    var spaceID: String
    var selection: [String: String] = [:]
    var focusedPane: String?
    private(set) var sidebarShown = true { didSet { (window as? BrowserWindow)?.watchEdge(!sidebarShown) } }
    static let defaultSidebarWidth: CGFloat = 244
    static let sidebarWidths: ClosedRange<CGFloat> = 170...520
    var sidebarWidth: CGFloat = defaultSidebarWidth { didSet { stage?.needsLayout = true } }
    var peeking = false
    /// Set once the command bar is kept ready.
    var isWarm = false
    @ObservationIgnored var turnPreview = 0
    var capturing = false
    var hoverCard: HoverCard?
    @ObservationIgnored private var resting: Task<Void, Never>?
    private var front: Overlay?
    var overlay: Overlay? {
        get { front }
        set {
            var commands = false
            if case .command = newValue { commands = true }
            if commands != isCommanding { bar?.show(commands) }
            front = newValue
        }
    }
    /// What the Library beside the sidebar shows, if it is open.
    var library: LibraryTab? {
        didSet {
            if (library == nil) != (oldValue == nil) {
                peeking = false
                stage?.showLibrary(library != nil)
            }
        }
    }
    /// Where the sidebar begins, which is further in while the Library is open.
    var sidebarStart: CGFloat { library == nil ? 0 : Stage.columnWidth }
    /// Where the pointer rests over the list of tabs, in the list's own points. Nil while it is elsewhere or something covers the list.
    var pointer: NSPoint? {
        guard let window = window as? BareWindow, let list = pager?.list, overlay == nil, Drag.shared.id == nil else { return nil }
        let at = list.convert(window.pointer, from: nil)
        return list.bounds.contains(at) ? at : nil
    }
    var login: LoginCard?
    /// The extension whose panel is open beside the page, and what the panel shows.
    var panel: (id: String, path: String)?
    static let panelWidths: ClosedRange<CGFloat> = 280...640
    var panelWidth: CGFloat = 360
    /// The extension whose button was pressed last.
    @ObservationIgnored var pressed: String?
    /// Where the buttons of extensions are, so that their popups come out of them.
    @ObservationIgnored let anchors = NSMapTable<NSString, NSView>.strongToWeakObjects()
    var answer: Answer?
    /// Words to begin with when the history opens.
    var librarySearch = ""
    /// What a link holds, while Shift is held over it.
    var linkCard: LinkCard?
    /// How to put the tabs back after they were sorted into folders.
    var untidy: (order: [String], folders: [String])?
    var isTidying = false
    /// Set to have the page translated. The system asks for a language it does not have yet.
    var translation: Translation?
    @ObservationIgnored var asking: Task<Void, Never>?
    var preview: WebTab? { didSet { if preview !== oldValue { previews?.show(preview) } } }
    @ObservationIgnored weak var previews: PreviewStage?
    var finding = false
    var findText = ""
    var findMissed = false
    var renaming: String?
    /// Tabs picked with ⌘-click or ⇧-click.
    var marked: Set<String> = []
    var switcher: [String] = []
    var switcherIndex = 0
    var toast: String?
    /// How far the sidebar has been swiped sideways, in points.
    private(set) var swipe: CGFloat = 0
    var reveal = 0
    /// Set while the command bar is choosing the second half of a split.
    @ObservationIgnored var splitTarget: String?
    /// Tabs whose video was floated when they went out of sight.
    @ObservationIgnored var floating: Set<String> = []

    init(core: Core, lone: WebTab? = nil) {
        self.core = core
        self.lone = lone
        spaceID = core.state.current
        super.init()
        if lone == nil { for s in core.state.spaces { selection[s.id] = s.selected } }
        core.windows.add(self)
        follow(core.state)
    }

    var isStyling: Bool { if case .style = overlay { return true } else { return false } }
    var space: Space { core.state.space(spaceID) ?? core.state.spaces[0] }
    var favorites: [String] { core.state.favorites[space.profile] ?? [] }
    var selectedID: String? { selection[spaceID] }
    var selected: Item? { selectedID.flatMap { core.state.items[$0] } }
    /// The tabs on screen: one, or every pane of a split.
    var shown: [Item] {
        guard let s = selected else { return [] }
        return s.isSplit ? s.children.compactMap { core.state.items[$0] } : [s]
    }
    var focusedItem: Item? { shown.first { $0.id == focusedPane } ?? shown.first }
    var page: WebTab? { preview ?? lone ?? focusedItem.map { tab($0) } }
    /// A Little Tern that has not been told where to go yet.
    var isBlank: Bool { lone.map { $0.url == nil && !$0.isAdopted } ?? false }

    /// Does something in the browser window, where the tabs are.
    func inBrowser(_ act: (WindowModel) -> Void) {
        let w = AppDelegate.shared.browserWindow(for: core)
        w.bringForward()
        act(w.model)
    }
    /// Finds a page this window can reach, whether or not it has a place in the sidebar.
    func holding(_ id: String) -> WebTab? { preview?.id == id ? preview : core.page(id) }

    /// Whether the page on screen has the address bar above it.
    var hasToolbar: Bool {
        let s = core.state.settings
        return s.toolbar || (s.localToolbar && ["localhost", "127.0.0.1"].contains(page?.url?.host))
    }

    func tab(_ item: Item) -> WebTab {
        let t = core.pool.tab(item, profile: space.profile)
        t.window = self
        return t
    }

    /// Keeps this window sensible when the core changes underneath it.
    func follow(_ s: BrowserState) {
        // A Little Tern hands its page to whichever Space is in use.
        if lone != nil || !s.spaces.contains(where: { $0.id == spaceID }) { spaceID = s.current }
        pager?.follow(spaceID)
        for sp in s.spaces {
            guard let id = selection[sp.id] else { continue }
            if s.items[id] == nil {
                selection[sp.id] = sp.selected
            }
            // A tab that joined a split is shown through the split.
            else if let split = s.items.values.first(where: { $0.isSplit && $0.children.contains(id) }) {
                selection[sp.id] = split.id
            }
        }
    }

    // MARK: Spaces

    /// The Space a sideways swipe is heading for.
    var swipeTarget: Space? {
        let all = core.state.spaces
        guard swipe != 0, let at = all.firstIndex(where: { $0.id == spaceID }) else { return nil }
        let to = at + (swipe < 0 ? 1 : -1)
        return all.indices.contains(to) ? all[to] : nil
    }

    func drag(by dx: CGFloat) {
        let next = min(max(swipe + dx, -sidebarWidth), sidebarWidth)
        swipe = next
        // Pull against the edge when there is no Space on that side.
        if swipeTarget == nil { swipe = min(max(next, -28), 28) }
        pager?.drag(to: swipe)
    }

    func endSwipe(speed: CGFloat) {
        guard swipe != 0 else { return }
        let far = abs(swipe) > sidebarWidth * 0.4 || (abs(speed) > 9 && (speed < 0) == (swipe < 0))
        guard far, let to = swipeTarget else {
            pager?.letGo()
            swipe = 0
            return
        }
        show(space: to.id)
    }

    func show(space id: String, animated: Bool = true) {
        guard id != spaceID, core.state.space(id) != nil else { return }
        for p in shown.compactMap({ core.pool.existing($0.id) }) { p.shown() }
        pager?.turn(to: id, animated: animated)
        swipe = 0
        spaceID = id
        closePreview()
        focusedPane = nil
        core.change { $0.current = id }
        focusPage()
    }

    func step(space by: Int) {
        let all = core.state.spaces
        guard let at = all.firstIndex(where: { $0.id == spaceID }), all.indices.contains(at + by) else { return }
        show(space: all[at + by].id)
    }

    // MARK: Sidebar

    func toggleSidebar() {
        // The Library never stands without the sidebar, so both go together.
        let on = !sidebarShown && library == nil
        if library != nil { library = nil }
        guard on != sidebarShown else { return }
        stage?.settle(shown: on, peeking: false)
        sidebarShown = on
        peeking = false
    }

    func peek(_ on: Bool) {
        guard on != peeking, !sidebarShown else { return }
        stage?.settle(shown: false, peeking: on)
        peeking = on
    }

    /// Shows a picture of a tab once the pointer has rested on its row.
    func point(at id: String?) {
        resting?.cancel()
        pointedAt = id
        if hoverCard != nil { withAnimation(.easeOut(duration: 0.12)) { hoverCard = nil } }
        guard let id, core.state.settings.hoverPreviews else { return }
        resting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, Drag.shared.id == nil, self.overlay == nil, let window = self.window as? BareWindow else { return }
            withAnimation(.snappy(duration: 0.16)) { self.hoverCard = HoverCard(id: id, y: window.frame.height - window.pointer.y) }
        }
    }
    /// A row may say that the pointer left it only after the next one said that it came.
    func point(awayFrom id: String) { if pointedAt == id { point(at: nil) } }

    // MARK: Small things

    /// Tells other devices what is on screen, while this window is the one in use.
    func pageShown() {
        if window?.isKeyWindow == true { Apple.shared.showing(page) }
    }

    func focusPage() {
        DispatchQueue.main.async {
            guard self.overlay == nil, !self.finding, let w = self.page?.web, w.window === self.window else { return }
            self.window?.makeFirstResponder(w)
        }
    }

    @ObservationIgnored private var toastTask: DispatchWorkItem?
    func say(_ text: String, for seconds: Double = 2) {
        withAnimation(.snappy(duration: 0.18)) { toast = text }
        toastTask?.cancel()
        let work = DispatchWorkItem { [weak self] in withAnimation(.easeOut(duration: 0.25)) { self?.toast = nil } }
        toastTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
