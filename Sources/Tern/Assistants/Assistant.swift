import SwiftUI
import TernCore

/// Lets LLMs use Tern through MCP. `Tern mcp`, the same program started by an agent, passes their requests in.
/// `BrowserFunction` lists what they can ask for, and has checked a request before it gets here.
@Observable final class Assistant {
    enum Answer { case yes, always, no }

    static let shared = Assistant()
    static let socket = Core.folder.appending(path: "assistant.sock")

    /// Who used Tern last and for what, shown in the sidebar while it is going on.
    private(set) var busy: (who: String, what: String)?
    var known: [String] = Core.defaults.stringArray(forKey: "allowedAssistants") ?? [] {
        didSet {
            Core.defaults.set(known, forKey: "allowedAssistants")
            // Whoever was taken off the list has to ask again.
            for name in oldValue where !known.contains(name) { asked[name] = nil }
        }
    }
    /// Asks the user. Replaced in the self-test.
    @ObservationIgnored var confirm = Assistant.ask
    @ObservationIgnored private var door: Door?
    @ObservationIgnored private var asked: [String: Task<Bool, Never>] = [:]
    @ObservationIgnored private var quiet: Task<Void, any Error>?
    private var level: String { Core.shared.state.settings.assistants }

    /// Opens or closes the door to match the setting.
    func listen(_ on: Bool) {
        if on, door == nil {
            do { door = try Door(at: Self.socket.path) { try await Assistant.shared.answer($0) } } catch {
                NSLog("Tern could not open its door for assistants: \(error)")
            }
        } else if !on, door != nil {
            door = nil
            asked = [:]
            busy = nil
        }
    }

    private func answer(_ request: Door.Request) async throws -> JSON {
        try checkLevel(for: request)
        guard await isWelcome(request.client) else { throw Oops("The user did not allow this.") }
        // They may have changed their mind while the question was open.
        try checkLevel(for: request)
        quiet?.cancel()
        if busy?.who != request.client || busy?.what != request.function.name { withAnimation(.snappy) { busy = (request.client, request.function.name) } }
        defer {
            quiet = Task {
                try await Task.sleep(for: .seconds(5))
                withAnimation(.snappy) { busy = nil }
            }
        }
        return try await perform(request)
    }

    private func checkLevel(for request: Door.Request) throws {
        guard level != "off" else { throw Oops("Assistant access is off in Tern’s Settings.") }
        guard level == "full" || request.function.access == .reads else {
            throw Oops("The user lets assistants read here but not change anything. They can allow more in Tern’s Settings, under Assistants.")
        }
    }

    /// Asks once for each assistant, until Tern quits or the user picks Always. Requests that arrive meanwhile share the question.
    private func isWelcome(_ who: String) async -> Bool {
        if known.contains(who) { return true }
        if let question = asked[who] { return await question.value }
        let question = Task {
            let more = level == "full" ? ", and click, type and open things for you" : ""
            let answer = await confirm(
                "Let “\(who)” use Tern?",
                "It could see your tabs and pages, including ones you are signed in to\(more). It cannot read your saved passwords. The name is what the app calls itself.",
                "Allow Until I Quit", "Always Allow")
            if answer == .always { known.append(who) }
            return answer != .no
        }
        asked[who] = question
        let isAllowed = await question.value
        // After a no, let it ask again later instead of refusing for good.
        if !isAllowed { asked[who] = nil }
        return isAllowed
    }

    private static func ask(_ title: String, _ text: String, _ yes: String, _ always: String?) async -> Answer {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        // Return must not say yes to something that pops up while the user is typing.
        alert.addButton(withTitle: yes).keyEquivalent = ""
        if let always { alert.addButton(withTitle: always) }
        alert.addButton(withTitle: "Don’t Allow").keyEquivalent = "\u{1b}"
        return switch await alert.show(on: AppDelegate.shared.browserWindow(for: .shared)) {
        case .alertFirstButtonReturn: .yes
        case .alertSecondButtonReturn where always != nil: .always
        default: .no
        }
    }
}
