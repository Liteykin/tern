import Foundation
import TernCore

/// Finding pages again by what someone remembers of them.
extension Core {
    /// Pages someone describes in their own words. Apple's model picks out the words and the time, where the Mac has it.
    func recall(_ text: String) async -> [Visit] {
        guard !isPrivate else { return [] }
        async let about = MeaningModel.shared.meaning(of: text)
        let asked = await Intelligence.recollect(text), meaning = await about
        let words = asked?.words ?? text.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 3 }
        let since = asked?.since ?? .distantPast, found = history.recall(words, meaning, since: since, until: (asked?.until ?? .now) + 60)
        return found.isEmpty && since > .distantPast ? history.recall(words, meaning) : found
    }

    /// The page that fits best what is being typed, if one fits well.
    func likely(_ text: String) async -> [Visit] {
        guard PageMemory.isOn(self), var meaning = await MeaningModel.shared.meaning(of: text) else { return [] }
        meaning.least = 0.45
        return history.recall([], meaning, limit: 2)
    }

    /// Gives a newly pinned tab a short name, if the user asked for that.
    func tidy(_ id: String) {
        guard state.settings.tidyTitles, !isPrivate, state.isKept(id), let item = state.items[id], item.isTab, (item.name ?? "").isEmpty, item.label.count > 24
        else { return }
        Task {
            guard let short = await Intelligence.shortTitle(item.label, site: item.url?.host ?? "") else { return }
            change { if ($0.items[id]?.name ?? "").isEmpty { $0.rename(id, to: short) } }
        }
    }
}
