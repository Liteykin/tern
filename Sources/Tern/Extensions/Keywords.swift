import Observation
import TernCore

/// Extensions that answer in the search bar. Typing their word and a space hands them what follows.
@available(macOS 15.4, *)
@Observable final class Keywords {
    static let shared = Keywords()
    private var talking: AddOn?
    /// Goes up when an extension has more to offer.
    private(set) var turn = 0
    @ObservationIgnored private var offers: [Suggestion] = []

    /// The extension that is being talked to, and the words for it.
    private func addressed(_ typed: String) -> (AddOn, String)? {
        guard let space = typed.firstIndex(of: " ") else { return nil }
        let word = typed[..<space].lowercased()
        return Extensions.shared.running.first { $0.manifest?.keyword?.lowercased() == word }.map { ($0, String(typed[typed.index(after: space)...])) }
    }
    /// Rows for what is typed. Extensions hear about every letter and may offer more a moment later.
    func rows(_ typed: String, isNews: Bool) -> [Suggestion]? {
        guard let (a, words) = addressed(typed) else {
            if isNews, talking != nil { finish("omnibox.onInputCancelled") }
            return nil
        }
        if isNews {
            if talking !== a {
                offers = []
                a.ears.tell("omnibox.onInputStarted")
            }
            talking = a
            a.ears.tell("omnibox.onInputChanged", .string(words))
        }
        return [Suggestion(title: words.isEmpty ? a.name : words, detail: a.name, action: .keyword(addOn: a.id, text: words))]
            + offers.filter { $0.title != words }
    }
    func offer(_ all: [JSON], for a: AddOn) {
        guard talking === a else { return }
        offers = all.prefix(6).compactMap { o in
            // The descriptions carry marks for what to emphasise.
            let text = (o["description"].string ?? "").replacing(/<[^>]*>/, with: "")
            return o.content.string.map { Suggestion(title: text.isEmpty ? $0 : text, detail: a.name, action: .keyword(addOn: a.id, text: $0)) }
        }
        turn += 1
    }
    func enter(_ text: String, for id: String, background: Bool) {
        Extensions.shared[id]?.ears.tell("omnibox.onInputEntered", .string(text), background ? "newBackgroundTab" : "currentTab")
        (talking, offers) = (nil, [])
    }
    private func finish(_ event: String) {
        talking?.ears.tell(event)
        (talking, offers) = (nil, [])
    }
}
