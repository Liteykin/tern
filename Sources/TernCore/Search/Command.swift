/// Something a command bar can do besides opening pages.
struct Command: Sendable {
    let name: String
    let title: String
    let keys: String

    init(_ name: String, _ title: String, _ keys: String = "") { (self.name, self.title, self.keys) = (name, title, keys) }

    static let all = [
        Command("new_window", "New Window", "⌘N"),
        Command("new_private", "New Private Window", "⇧⌘N"),
        Command("new_mini", "New Little Tern", "⌥⌘N"),
        Command("new_folder", "New Folder", "⌃⇧N"),
        Command("new_note", "New Note", "⌃N"),
        Command("new_easel", "New Easel", "⌃E"),
        Command("ask_page", "Ask About This Page"),
        Command("summarize", "Summarize This Page"),
        Command("translate", "Translate This Page"),
        Command("tidy", "Sort Tabs into Folders"),
        Command("import_browser", "Import from Another Browser"),
        Command("import_chrome", "Import from Chrome"),
        Command("import_safari", "Import from Safari"),
        Command("import_arc", "Import from Arc"),
        Command("import_history_chrome", "Import History from Chrome"),
        Command("import_history_safari", "Import History from Safari"),
        Command("import_history", "Import History from Arc"),
        Command("import_passwords", "Import Passwords"),
        Command("new_feed", "New Self-Filling Folder"),
        Command("pip", "Float Video"),
        Command("media_toggle", "Play or Pause Media"),
        Command("share", "Share Page"),
        Command("toggle_toolbar", "Toggle Toolbar", "⇧⌘D"),
        Command("inspector", "Show Web Inspector", "⌥⌘I"),
        Command("new_space", "New Space"),
        Command("toggle_sidebar", "Toggle Sidebar", "⌘S"),
        Command("toggle_pin", "Pin or Unpin Tab", "⌘D"),
        Command("add_split", "Add Split View", "⌃⇧="),
        Command("clear_today", "Clear Unpinned Tabs", "⇧⌘K"),
        Command("restore", "Restore Last Closed Tab", "⇧⌘T"),
        Command("copy_url", "Copy URL", "⇧⌘C"),
        Command("history", "View History", "⌘Y"),
        Command("archive", "View Archive", "⇧⌘L"),
        Command("downloads", "View Downloads", "⇧⌘J"),
        Command("find", "Find in Page", "⌘F"),
        Command("style", "Edit Site Style"),
        Command("capture", "Capture Page", "⇧⌘2"),
        Command("source", "View Source", "⌥⌘U"),
        Command("print", "Print Page", "⌘P"),
        Command("settings", "Settings", "⌘,"),
    ]

    /// Pages that start something new, found by name.
    static let documents = [
        (title: "New Google Doc", url: "https://docs.new"),
        (title: "New Google Sheet", url: "https://sheets.new"),
        (title: "New Google Slides", url: "https://slides.new"),
        (title: "New Google Meet", url: "https://meet.new"),
        (title: "New Calendar Event", url: "https://cal.new"),
        (title: "New Email in Gmail", url: "https://mail.google.com/mail/?view=cm"),
        (title: "New GitHub Repository", url: "https://repo.new"),
        (title: "New GitHub Gist", url: "https://gist.new"),
        (title: "New Notion Page", url: "https://notion.new"),
        (title: "New Figma File", url: "https://figma.new"),
        (title: "New Linear Issue", url: "https://linear.new"),
        (title: "New Canva Design", url: "https://canva.new"),
    ]
}
