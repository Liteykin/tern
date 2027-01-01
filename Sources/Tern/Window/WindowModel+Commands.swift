import AppKit
import TernCore

/// What the command bar, the menus and the shortcuts set off.
extension WindowModel {
    var isCommanding: Bool {
        if case .command = overlay { return true }
        return false
    }

    func run(_ s: Suggestion, background: Bool = false) {
        if lone != nil {
            let blank = isBlank
            overlay = nil
            switch s.action {
            case .show, .tool, .keyword: inBrowser { $0.run(s) }
            case .command(let name): command(name)
            case .open(let address), .search(let address):
                guard let url = URL(string: address) else { return }
                open(url, background ? .background : .here)
                if !background { return focusPage() }
            }
            if blank { window?.close() }
            return
        }
        let editing = overlay == .command(editing: true)
        let target = splitTarget
        overlay = nil
        splitTarget = nil
        switch s.action {
        case .show(let id):
            if let target { return join(target, id) }
            if let home = core.state.home(of: id) { show(space: home) }
            select(id)
        case .command(let name):
            command(name)
        case .tool(let server, let name):
            overlay = .tool(server: server, name: name)
            return
        case .keyword(let addOn, let text):
            if #available(macOS 15.4, *) { Keywords.shared.enter(text, for: addOn, background: background) }
        case .open(let address), .search(let address):
            guard let url = URL(string: address) else { return }
            if let target {
                if let id = core.change({ $0.openTab(url.absoluteString, in: spaceID) }) { join(target, id) }
            } else {
                open(url, editing ? .here : background ? .background : .foreground)
            }
        }
        focusPage()
    }

    /// Commands that only concern the page, or have a window of their own.
    private static let forPages: Set = [
        "copy_url", "copy_markdown", "copy_quote", "find", "ask_page", "summarize", "translate", "print", "save_page", "source", "inspector", "share", "pip",
        "media_toggle",
        "capture", "new_mini", "new_window", "new_private", "settings",
    ]

    func command(_ name: String) {
        if lone != nil, !Self.forPages.contains(name) { return inBrowser { $0.command(name) } }
        switch name {
        case "new_window": AppDelegate.shared.newWindow(nil)
        case "new_private": AppDelegate.shared.newPrivateWindow(nil)
        case "new_mini": AppDelegate.shared.newLittleTern(nil)
        case "new_folder": newFolder()
        case "new_note": if let id = core.change({ $0.newNote(in: spaceID) }) { select(id) }
        case "new_easel": if let id = core.change({ $0.newNote(board: true, in: spaceID) }) { select(id) }
        case "ask_page": finding = true
        case "summarize": ask(nil)
        case "translate": translatePage()
        case "tidy": tidyTabs()
        case "import_browser": overlay = .importBrowser(nil)
        case "import_chrome": overlay = .importBrowser("chrome")
        case "import_safari": overlay = .importBrowser("safari")
        case "import_passwords":
            SettingsTabs.show("Passwords")
        case "import_history_chrome":
            let n = core.importHistory(Core.browserSource(id: "chrome")?.historyFiles ?? [])
            say(n == 0 ? "No history from Chrome was found" : "Brought over \(n) pages of Chrome history")
        case "import_history_safari":
            if let files = Core.browserSource(id: "safari")?.historyFiles, !files.isEmpty {
                let n = core.importHistory(files)
                say(n == 0 ? "No new history from Safari was found" : "Brought over \(n) pages of Safari history")
            } else {
                overlay = .importBrowser("safari")
            }
        case "import_history":
            let n = core.importHistory(Core.otherHistories.first { $0.name == "Arc" }?.files ?? [])
            say(n == 0 ? "No history from Arc was found" : "Brought over \(n) pages of history")
        case "new_note_split":
            if let here = focusedItem?.id, let id = core.change({ $0.newNote(in: spaceID) }) { join(here, id) }
        case "new_space": overlay = .newSpace
        case "new_feed": overlay = .feed
        case "toggle_toolbar":
            var s = core.state.settings
            s.toolbar.toggle()
            core.save(s)
        case "inspector": page?.inspect()
        case "share": Apple.shared.share(page, from: window?.contentView)
        case "pip": if let p = page { Task { if await !p.pip() { say("No video to float on this page") } } }
        case "media_toggle": Media.shared.press(.toggle)
        case "toggle_sidebar": toggleSidebar()
        case "toggle_pin": togglePin()
        case "add_split": addSplit()
        case "clear_today": clearToday()
        case "restore": restore()
        case "copy_url": copyURL()
        case "history": turnLibrary(.history)
        case "archive": turnLibrary(.archive)
        case "downloads": turnLibrary(.downloads)
        case "find": finding = true
        case "print": printPage()
        case "settings": AppDelegate.shared.showSettings(nil)
        case "import_arc": importArc()
        case "style": if let h = page?.url?.host { overlay = .style(h.replacingOccurrences(of: "www.", with: "", options: .anchored)) }
        case "capture":
            if page != nil {
                toast = nil
                capturing = true
            }
        case "save_page": savePage()
        case "source": viewSource()
        case "copy_quote": copyQuote()
        case "reveal":
            if !sidebarShown { toggleSidebar() }
            reveal += 1
        default: break
        }
    }

    /// Opens the Library at a page of it, or closes it if that is the one shown.
    func turnLibrary(_ tab: LibraryTab) {
        overlay = nil
        library = library == tab ? nil : tab
        if library == nil { focusPage() }
    }

    /// Closes what lies over the window.
    func dismiss() {
        if isBlank {
            window?.close()
            return
        }
        overlay = nil
        splitTarget = nil
        focusPage()
    }

    func importArc() {
        do {
            let new = try core.importArc()
            if new.spaces == 0 {
                say("Your Arc Spaces are already here")
            } else {
                spaceID = core.state.current
                let pages = core.importHistory(Core.otherHistories.first { $0.name == "Arc" }?.files ?? [])
                say("Brought over \(new.tabs) tabs, \(new.folders) folders and \(pages) pages of history")
            }
        } catch { say("Could not read Arc’s sidebar: \(error.localizedDescription)") }
        overlay = nil
    }
}
