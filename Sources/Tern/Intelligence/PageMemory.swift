import TernCore
import WebKit

/// Learns what the pages someone reads are about, so that history can be searched by meaning.
/// Only the numbers are kept, never the text. Private windows are left out, and clearing the history clears them.
enum PageMemory {
    private static var known: Set<URL> = []
    private static var isCatchingUp = false
    /// A busy Mac puts this work off for as long as it likes. The self-test does not wait for that.
    static var priority = TaskPriority.background
    static func isOn(_ core: Core?) -> Bool {
        core?.isPrivate == false && core?.state.settings.pageMemory == true && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// Waits until the page has been on screen for a while. Pages passed through on the way elsewhere are not worth the work.
    static func shown(_ tab: WebTab, after wait: Duration = .seconds(6)) {
        guard isOn(tab.core), let url = tab.url, ["http", "https"].contains(url.scheme), !known.contains(url) else { return }
        Task(priority: priority) { [weak tab] in
            try? await Task.sleep(for: wait)
            guard let tab, tab.url == url, tab.web.window != nil, !tab.loading, let core = tab.core, known.insert(url).inserted else { return }
            let text = await String(tab.web.words.prefix(6000))
            guard tab.url == url, let m = await MeaningModel.shared.meaning(ofPage: tab.title, text: text) else { return }
            core.history.learn(url.absoluteString, m)
            if known.count > 3000 { known = [] }
        }
    }

    /// Goes by the titles of older pages once the history has been opened. That can be thousands, so it happens in quiet
    /// moments only, one page at a time and with long pauses, where nobody notices.
    static func catchUp(_ core: Core) {
        guard isOn(core), !isCatchingUp else { return }
        isCatchingUp = true
        Task(priority: priority) {
            defer { isCatchingUp = false }
            var skipped = 0
            while isOn(core), let page = core.history.unlearned(limit: skipped + 1).dropFirst(skipped).first {
                while !isQuiet() { try? await Task.sleep(for: .seconds(5), tolerance: .seconds(3)) }
                let began = ContinuousClock.now
                if let m = await MeaningModel.shared.meaning(of: page.title + " " + (URL(string: page.url)?.host ?? "")) {
                    core.history.learn(page.url, m)
                } else {
                    // Titles no model can read would come up again and again.
                    skipped += 1
                    if skipped > 200 { return }
                }
                try? await Task.sleep(for: (ContinuousClock.now - began) * 12)
            }
        }
    }
    /// Nobody has touched the Mac for a few seconds. The self-test does not wait for that.
    static var isQuiet: () -> Bool = { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) > 4 }
}
