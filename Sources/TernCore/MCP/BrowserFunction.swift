/// Something a script can have Tern do.
package struct BrowserFunction: Sendable {
    /// What a function may do. The user's settings decide which kinds are allowed.
    package enum Access: Sendable {
        case reads, acts
        /// Acts in a way that is hard to undo.
        case risks
    }

    package struct Field: Sendable {
        enum Kind {
            case string, strings, integer, number, boolean, object, array
            case choice([String])
        }
        let name: String
        let kind: Kind
        let about: String
        let isNeeded: Bool

        static func needed(_ name: String, _ kind: Kind, _ about: String = "") -> Field { Field(name: name, kind: kind, about: about, isNeeded: true) }
        static func optional(_ name: String, _ kind: Kind, _ about: String = "") -> Field { Field(name: name, kind: kind, about: about, isNeeded: false) }
        static let tab = optional("tab", .string, "Id of a tab. The page on screen if left out")
    }

    package let name: String
    package let access: Access
    let about: String
    let fields: [Field]
    /// What it returns, in TypeScript.
    let returns: String

    private init(_ name: String, _ access: Access, _ about: String, _ fields: [Field] = [], returns: String) {
        self.name = name
        self.access = access
        self.about = about
        self.fields = fields
        self.returns = returns
    }
}

// MARK: Checking what is asked for

extension BrowserFunction {
    package struct Mistake: Error, CustomStringConvertible { package let description: String }

    package static func named(_ name: String?) -> BrowserFunction? { all.first { $0.name == name } }

    /// Checks arguments, so that mistakes come back as advice and never reach the browser.
    package func check(_ arguments: JSON) throws(Mistake) {
        guard let given = arguments.object else { throw Mistake(description: "\(name) takes one object with its arguments.") }
        if let missing = fields.first(where: { $0.isNeeded && given[$0.name] == nil }) { throw Mistake(description: "\(name) needs `\(missing.name)`.") }
        for (key, value) in given.sorted(by: { $0.key < $1.key }) {
            guard let field = fields.first(where: { $0.name == key }) else { throw Mistake(description: "\(name) takes no `\(key)`.") }
            if !field.kind.fits(value) { throw Mistake(description: "`\(key)` must be \(field.kind.inWords).") }
        }
    }
}

extension BrowserFunction.Field.Kind {
    fileprivate func fits(_ value: JSON) -> Bool {
        switch self {
        case .string: value.string != nil
        case .strings: value.array?.allSatisfy { $0.string != nil } == true
        case .integer: value.int != nil
        case .number: value.double != nil
        case .boolean: value.bool != nil
        case .object: value.object != nil
        case .array: value.array != nil
        case .choice(let all): value.string.map(all.contains) == true
        }
    }

    fileprivate var inWords: String {
        switch self {
        case .string: "a string"
        case .strings: "an array of strings"
        case .integer: "a whole number"
        case .number: "a number"
        case .boolean: "true or false"
        case .object: "an object"
        case .array: "an array"
        case .choice(let all): "one of " + all.joined(separator: ", ")
        }
    }

    fileprivate var inTypeScript: String {
        switch self {
        case .string: "string"
        case .strings: "string[]"
        case .integer, .number: "number"
        case .boolean: "boolean"
        case .object: "object"
        case .array: "object[]"
        case .choice(let all): all.map { "'\($0)'" }.joined(separator: " | ")
        }
    }
}

// MARK: Looking functions up

extension BrowserFunction {
    /// The function as TypeScript, which LLMs read well and which is shorter than JSON Schema.
    private var declaration: String {
        let list = fields.map { "\($0.name)\($0.isNeeded ? "" : "?"): \($0.kind.inTypeScript)\($0.about.isEmpty ? "" : " /* \($0.about) */")" }.joined(
            separator: "; ")
        let arguments = list.isEmpty ? "" : "args\(fields.contains(where: \.isNeeded) ? "" : "?"): { \(list) }"
        return "/** \(about) */\ntern.\(name)(\(arguments)): Promise<\(returns)>;"
    }

    /// Declarations of the functions that match, best first, with the types they mention.
    package static func lookUp(_ query: String) -> String {
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 1 }
        let found = all.map { function in
            let name = function.name.lowercased(), rest = function.declaration.lowercased()
            return (function, score: words.reduce(0) { $0 + (name.contains($1) ? 3 : 0) + (rest.contains($1) ? 1 : 0) })
        }.filter { words.isEmpty || $0.score > 0 }
        guard !found.isEmpty else { return "Nothing matches. The functions are: \(all.map(\.name).joined(separator: ", "))." }
        // Sorting keeps the order of those that match equally well.
        let functions = found.sorted { $0.score > $1.score }.map(\.0.declaration).joined(separator: "\n")
        let mentioned = types.reduce(into: "") { text, type in
            if functions.contains(type.name) || text.contains(type.name) { text += "type \(type.name) = \(type.body);\n" }
        }
        return mentioned + functions
    }

    private static let types = [
        (name: "Page", body: "{ tab: string; title: string; url: string; problem?: string /* why it did not load */ }"),
        (name: "Space", body: "{ id: string; title: string; icon: string; onScreen: boolean; favorites: Item[]; pinned: Item[]; tabs: Item[] }"),
        (
            name: "Item",
            body:
                "{ id: string; kind: 'tab' | 'split' | 'folder' | 'feed' | 'note' | 'easel'; title: string; url?: string; items?: Item[]; onScreen?: true; playing?: true; muted?: true }"
        ),
        (
            name: "Element",
            body:
                "{ ref: string; kind: string; name: string; url?: string; value?: string; options?: string[]; checked?: true; disabled?: true; open?: true; selected?: true }"
        ),
    ]
}

// MARK: The functions

extension BrowserFunction {
    package static let all: [BrowserFunction] = [
        .init(
            "overview", .reads,
            "Every Space with its favourites, pinned tabs, folders and tabs, the page on screen, and the small windows called Little Terns.",
            returns: "{ spaces: Space[]; page?: Page; little?: Page[] }"),
        .init(
            "readPage", .reads, "The text of a page, with its links and headings.",
            [.tab, .optional("format", .choice(["markdown", "text", "html"]), "Markdown if left out")], returns: "Page & { text: string }"),
        .init(
            "findElements", .reads, "Links, buttons and fields on a page. Their refs last until the page changes.",
            [.tab, .optional("query", .string, "Only elements whose name, value or address contains this"), .optional("limit", .integer, "200 if left out")],
            returns: "Element[]"),
        .init(
            "screenshot", .reads, "Attaches a picture of a page as it looks now.",
            [.tab, .optional("full", .boolean, "The whole page and not only the visible part")], returns: "Page"),
        .init(
            "search", .reads, "Finds open tabs, history, archived tabs, downloads, or names for `command`.",
            [
                .needed("in", .choice(["tabs", "history", "archive", "downloads", "commands"])),
                .optional("query", .string),
                .optional("limit", .integer, "50 if left out"),
            ], returns: "{ title: string; id?: string; url?: string; name?: string; file?: string; status?: string }[]"),
        .init(
            "readNote", .reads, "The contents of a note as HTML, or of an easel as SVG.",
            [.needed("id", .string)], returns: "string"),
        .init(
            "getSettings", .reads, "Tern's settings, site styles and link rules.",
            returns: "{ settings: object; styles: { host: string; css: string; on: boolean }[]; rules: { text: string; space: string }[] }"),
        .init(
            "wait", .reads, "Waits until a page has loaded, or shows or loses something. Fails if that takes too long.",
            [
                .tab,
                .optional("text", .string, "Until this text shows"),
                .optional("gone", .string, "Until this text is gone"),
                .optional("url", .string, "Until the address contains this"),
                .optional("seconds", .number, "10 if left out, at most 30"),
            ], returns: "Page"),
        .init(
            "open", .acts, "Opens an address, or searches for some words, and waits until the page has loaded.",
            [
                .needed("address", .string),
                .optional("where", .choice(["tab", "background", "here", "split", "little"]), "A new tab if left out. `little` is a small window of its own"),
                .optional("space", .string, "Id or name of a Space"),
            ], returns: "Page"),
        .init(
            "changeTabs", .acts,
            "Does something to one or more tabs. Closed tabs go to the archive and can be restored. Little Terns can only be shown and closed.",
            [
                .needed(
                    "action",
                    .choice([
                        "show", "close", "restore", "pin", "favorite", "unpin", "rename", "icon", "mute", "unmute", "reload", "back", "forward", "stop",
                        "reset", "sleep",
                    ])),
                .optional("ids", .strings, "The tab on screen if left out"),
                .optional("value", .string, "The new name or emoji, for rename and icon"),
            ], returns: "void"),
        .init(
            "moveTabs", .acts, "Moves tabs or folders, in the given order.",
            [
                .needed("ids", .strings),
                .needed("to", .choice(["today", "pinned", "favorites", "folder"])),
                .optional("space", .string, "Id or name. The current one if left out"),
                .optional("folder", .string, "The folder's id, for `folder`"),
                .optional("index", .integer, "Position in the list, first if left out"),
            ], returns: "void"),
        .init(
            "changeSpace", .acts, "Shows, adds or edits a Space.",
            [
                .needed("action", .choice(["show", "add", "edit"])),
                .optional("space", .string, "Id or name, for show and edit"),
                .optional("title", .string),
                .optional("icon", .string, "An SF Symbol name or an emoji"),
                .optional("colors", .strings, "Two hex colours, top and bottom"),
                .optional("separateLogins", .boolean, "For add"),
            ], returns: "{ id: string }"),
        .init(
            "changeFolder", .acts,
            "Adds a folder, or opens or closes one. A feed folder fills itself from RSS, Atom, or a GitHub search written as `github:<search>`.",
            [
                .needed("action", .choice(["add", "open", "close"])),
                .optional("id", .string, "For open and close"),
                .optional("name", .string),
                .optional("space", .string),
                .optional("feed", .string),
            ], returns: "{ id: string; problem?: string }"),
        .init(
            "split", .acts, "Shows two to four tabs side by side, or separates them again.",
            [.needed("ids", .strings), .optional("stacked", .boolean, "One above the other"), .optional("separate", .boolean)], returns: "void"),
        .init(
            "click", .acts, "Clicks something on a page and waits for whatever loads.",
            [.needed("ref", .string, "From `findElements`"), .tab, .optional("double", .boolean)], returns: "Page"),
        .init(
            "type", .acts, "Types into a field, or picks an option in a list. Password fields are refused.",
            [
                .needed("ref", .string, "From `findElements`"),
                .needed("text", .string),
                .tab,
                .optional("add", .boolean, "Keep what is already there"),
                .optional("submit", .boolean, "Press Return afterwards"),
            ], returns: "Page & { value?: string }"),
        .init(
            "pressKey", .acts, "Presses a key on a page, such as `Escape`, `ArrowDown` or `cmd+a`.",
            [.needed("key", .string), .tab, .optional("times", .integer)], returns: "Page"),
        .init(
            "scroll", .acts, "Scrolls a page, or brings an element into view.",
            [.tab, .optional("to", .choice(["up", "down", "top", "bottom"]), "Down if left out"), .optional("ref", .string)],
            returns: "{ percent: number /* how far down it is */ }"),
        .init(
            "writeNote", .acts, "Makes a note, or changes one.",
            [
                .needed("text", .string, "Plain text, or simple HTML"),
                .optional("id", .string, "A new note if left out"),
                .optional("add", .boolean, "Put it after what is already there"),
                .optional("space", .string),
            ], returns: "{ id: string }"),
        .init(
            "media", .acts, "Controls music and video, in tabs, Apple Music or Spotify, and says what is playing.",
            [.needed("action", .choice(["status", "toggle", "next", "previous", "float"]))],
            returns: "{ playing: boolean; title: string; artist: string } | undefined"),
        .init(
            "command", .acts, "Runs any command from Tern's menus. `search` in `commands` lists them.",
            [.needed("name", .string)], returns: "void"),
        .init(
            "changeSettings", .acts,
            "Changes settings by the names `getSettings` gives. Assistant access, passwords and the download folder are the user's to change.",
            [
                .optional("settings", .object),
                .optional("style", .object, "`{ host, css, on }`, a look for one site"),
                .optional("rules", .array, "Every link rule, each `{ text, space }`"),
            ], returns: "void"),
        .init(
            "runScript", .risks, "Runs JavaScript inside a page, as the body of an async function, and returns what it returns.",
            [.needed("code", .string), .tab, .optional("args", .object, "Values the code can use by name")], returns: "unknown"),
        .init(
            "remove", .risks, "Deletes something for good, once the user agrees: a page from history, all history, the archive, or a Space and its tabs.",
            [.needed("what", .choice(["page", "history", "archive", "space"])), .optional("id", .string, "The page's address or the Space")], returns: "void"),
    ]
}
