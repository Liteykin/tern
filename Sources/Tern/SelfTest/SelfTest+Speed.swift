import Foundation
import TernCore

/// Measures how long Tern thinks in a history of 20,000 pages.
extension SelfTest {
    func speed() {
        let pages = 20_000, core = Core()
        var state = SystemRandomNumberGenerator()
        func meaning() -> Meaning { Meaning(model: 1, vector: (0..<512).map { _ in Int8.random(in: -32...31, using: &state) }, least: 0) }
        for n in 0..<pages {
            let url = "https://site\(n % 900).example/some/longer/path/to/a/page/\(n)"
            core.history.visit(url, title: "A page title of ordinary length, number \(n % 5000)", at: Date(timeIntervalSince1970: Double(n)))
            core.history.learn(url, meaning())
        }
        for n in 0..<300 { _ = core.change { $0.openTab("https://site\(n).example/open", title: "Open tab \(n)", in: $0.spaces[0].id) } }

        /// The middle one of several tries, the first of which also warm up.
        func time(_ what: String, _ work: () -> Int) {
            var tries: [Duration] = [], found = 0
            for _ in 0..<9 { tries.append(ContinuousClock().measure { found = work() }) }
            let middle = tries.sorted()[4] / .milliseconds(1)
            print(what.padding(toLength: 30, withPad: " ", startingAt: 0), String(format: "%7.2f ms, %d found", middle, found))
        }
        let asked = meaning()
        time("by meaning") { core.history.near(asked, limit: 8).count }
        time("by words") { core.history.recall(["ordinary", "number", "4711"], nil).count }
        time("by words and meaning") { core.history.recall(["ordinary", "number", "4711"], asked).count }
        for typed in ["s", "ordinary", "site12.ex", "number 47 page"] { time("suggestions for “\(typed)”") { core.suggest(typed).rows.count } }
        time("a change to 300 tabs") {
            core.change { $0.edit(space: $0.spaces[0].id) { $0.title += "." } }
            return core.state.items.count
        }
        finish()
    }
}
