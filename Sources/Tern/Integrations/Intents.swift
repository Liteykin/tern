import AppIntents
import AppKit
import SwiftUI
import TernCore

// What Siri, Shortcuts, Spotlight and Focus can do with Tern. None of it reaches private windows.

@MainActor private var window: BrowserWindow { AppDelegate.shared.browserWindow(for: .shared) }

struct IntentTrouble: Error, CustomLocalizedStringResourceConvertible {
    let localizedStringResource: LocalizedStringResource
    static let noPage = IntentTrouble(localizedStringResource: "No page is open in Tern.")
    static let noModel = IntentTrouble(localizedStringResource: "This needs Apple Intelligence, on macOS 26 or later.")
}

struct OpenPage: AppIntent {
    static let title: LocalizedStringResource = "Open in Tern"
    static let description = IntentDescription("Opens an address, or searches for some words.")
    static let openAppWhenRun = true
    @Parameter(title: "Address or words") var text: String
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$text)") }
    @MainActor func perform() async throws -> some IntentResult {
        guard let u = Core.shared.resolve(text) else { return .result() }
        let w = window
        w.model.open(u, .foreground)
        w.makeKeyAndOrderFront(nil)
        return .result()
    }
}

/// Goes to a page that is open, or opens one from the history. Spotlight uses it for the pages it finds.
struct ShowPage: OpenIntent {
    static let title: LocalizedStringResource = "Show Page"
    static let description = IntentDescription("Goes to a tab, or opens a page from your history.")
    static let openAppWhenRun = true
    @Parameter(title: "Page") var target: PageEntity
    @MainActor func perform() async throws -> some IntentResult {
        let w = window, core = Core.shared
        if core.state.items[target.id] != nil {
            if let home = core.state.home(of: target.id) { w.model.show(space: home) }
            w.model.select(target.id)
        } else if let u = target.url {
            w.model.open(u, .foreground)
        }
        w.makeKeyAndOrderFront(nil)
        return .result()
    }
}

struct CurrentPage: AppIntent {
    static let title: LocalizedStringResource = "Get Current Page"
    static let description = IntentDescription("Gives the page on screen in Tern.")
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<PageEntity?> {
        .result(value: AppDelegate.shared.model(for: .shared)?.page.map { PageEntity(id: $0.id, title: $0.title, url: $0.url) })
    }
}

struct PageWords: AppIntent {
    static let title: LocalizedStringResource = "Get Text of Current Page"
    static let description = IntentDescription("Gives the text of the page on screen in Tern, for use in the next step of a shortcut.")
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let page = AppDelegate.shared.model(for: .shared)?.page else { throw IntentTrouble.noPage }
        return .result(value: await page.web.words)
    }
}

struct SummarizePage: AppIntent {
    static let title: LocalizedStringResource = "Summarize Current Page"
    static let description = IntentDescription("Sums up the page on screen with the model built into this Mac.")
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        let (page, text) = try await about(nil)
        return .result(value: text, dialog: "\(text)", view: AnswerView(title: page, text: text))
    }
}

struct AskPage: AppIntent {
    static let title: LocalizedStringResource = "Ask About Current Page"
    static let description = IntentDescription("Answers a question from the page on screen with the model built into this Mac.")
    @Parameter(title: "Question", requestValueDialog: "What do you want to know?") var question: String
    static var parameterSummary: some ParameterSummary { Summary("Ask \(\.$question)") }
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        let (_, text) = try await about(question)
        return .result(value: text, dialog: "\(text)", view: AnswerView(title: question, text: text))
    }
}

/// The title of the page on screen, and what the model says about it.
@MainActor private func about(_ question: String?) async throws -> (String, String) {
    guard Intelligence.isReady else { throw IntentTrouble.noModel }
    guard let page = AppDelegate.shared.model(for: .shared)?.page else { throw IntentTrouble.noPage }
    let words = await page.web.words
    var said = ""
    if let question { try await Intelligence.ask(question, about: words) { said = $0 } } else { try await Intelligence.summarize(words) { said = $0 } }
    return (page.title, said)
}

struct AnswerView: View {
    let title: String
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).lineLimit(2)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).padding()
    }
}

struct FindPages: AppIntent {
    static let title: LocalizedStringResource = "Find Pages in History"
    static let description = IntentDescription("Finds pages you have read by describing them, such as “the article about boats from last week”.")
    @Parameter(title: "Description", requestValueDialog: "Which page are you looking for?") var text: String
    static var parameterSummary: some ParameterSummary { Summary("Find \(\.$text) in the history") }
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[PageEntity]> & ProvidesDialog {
        let found = await Core.shared.recall(text).map(PageEntity.init)
        return .result(value: found, dialog: found.first.map { "The closest is \($0.title)." } ?? "I found no such page.")
    }
}

struct ShowSpace: AppIntent {
    static let title: LocalizedStringResource = "Show Space"
    static let description = IntentDescription("Switches Tern to one of your Spaces.")
    static let openAppWhenRun = true
    @Parameter(title: "Space") var space: SpaceEntity
    static var parameterSummary: some ParameterSummary { Summary("Show \(\.$space)") }
    @MainActor func perform() async throws -> some IntentResult {
        window.model.show(space: space.id)
        return .result()
    }
}

struct SaveNote: AppIntent {
    static let title: LocalizedStringResource = "Add Note"
    static let description = IntentDescription("Makes a note in the current Space.")
    @Parameter(title: "Text", requestValueDialog: "What should the note say?") var text: String
    @MainActor func perform() async throws -> some IntentResult {
        let core = Core.shared
        guard let id = core.change({ $0.newNote(in: core.state.current) }) else { return .result() }
        let safe = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\n", with: "<br>")
        core.setNote(id, safe, title: String(text.prefix { $0 != "\n" }))
        return .result()
    }
}

/// Shows a Space while a Focus is on, and the one from before once it is off. It is set in System Settings, under Focus.
struct SpaceFocus: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Show a Space"
    static let description: IntentDescription? = "Switches Tern to a Space while this Focus is on."
    @Parameter(title: "Space") var space: SpaceEntity?
    var displayRepresentation: DisplayRepresentation { .init(title: "Show \(space?.name ?? "a Space")") }
    @MainActor private static var before: String?
    @MainActor func perform() async throws -> some IntentResult {
        let core = Core.shared
        if let space {
            if Self.before == nil { Self.before = core.state.current }
            window.model.show(space: space.id)
        } else if let back = Self.before {
            Self.before = nil
            if core.state.space(back) != nil { window.model.show(space: back) }
        }
        return .result()
    }
}

/// "Search Tern for…": macOS 27 has a form of its own for this, which Siri knows without a phrase to learn.
@available(macOS 27, *)
@AppIntent(schema: .system.searchInApp)
struct SearchTern {
    static let searchScopes: [StringSearchScope] = [.general]
    var criteria: StringSearchCriteria
    @MainActor func perform() async throws -> some IntentResult {
        let w = window
        w.makeKeyAndOrderFront(nil)
        w.model.search(criteria.term)
        return .result()
    }
}

/// What works by voice right away, without setting anything up.
struct TernShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SummarizePage(),
            phrases: [
                "Summarize this page in \(.applicationName)", "Summarize the page in \(.applicationName)", "What is this page about in \(.applicationName)",
            ],
            shortTitle: "Summarize Page", systemImageName: "text.append")
        AppShortcut(
            intent: AskPage(), phrases: ["Ask \(.applicationName) about this page", "Ask about this page in \(.applicationName)"], shortTitle: "Ask About Page",
            systemImageName: "sparkles")
        AppShortcut(
            intent: FindPages(),
            phrases: ["Find a page in \(.applicationName)", "Find a page I read in \(.applicationName)", "Search my \(.applicationName) history"],
            shortTitle: "Find a Page", systemImageName: "clock.arrow.circlepath")
        AppShortcut(
            intent: ShowSpace(), phrases: ["Show \(\.$space) in \(.applicationName)", "Switch \(.applicationName) to \(\.$space)"], shortTitle: "Show Space",
            systemImageName: "square.stack")
        AppShortcut(
            intent: SaveNote(), phrases: ["Add a note in \(.applicationName)", "Make a note in \(.applicationName)"], shortTitle: "Add Note",
            systemImageName: "note.text")
        AppShortcut(intent: CurrentPage(), phrases: ["Get the current page from \(.applicationName)"], shortTitle: "Current Page", systemImageName: "globe")
    }
}
