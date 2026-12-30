/// Which pages go to sleep, and when to look again. A page asleep costs nothing: it is loaded anew, where the user left it, when it is next shown.
package struct PageRest: Equatable, Sendable {
    /// Pages to put to sleep, the ones that free the most first.
    package var sleep: [String] = []
    /// Pages that should let go of the pages behind their Back button.
    package var back: [String] = []
    /// Seconds until there may be more to do. Nothing needs to wake up before then.
    package var next: Double?

    /// A page out of sight.
    package struct Page: Sendable {
        package var id: String
        /// What its process holds, in megabytes.
        package var memory: Double
        /// Seconds since it was last on screen.
        package var hidden: Double
        /// A favourite, which people come back to more often.
        package var isKept = false
        /// Loading, playing or otherwise busy, so it has to stay for now.
        package var isBusy = false
        /// Still holds the pages behind its Back button.
        package var hasBack = false

        package init(id: String, memory: Double, hidden: Double, isKept: Bool = false, isBusy: Bool = false, hasBack: Bool = false) {
            self.id = id
            self.memory = memory
            self.hidden = hidden
            self.isKept = isKept
            self.isBusy = isBusy
            self.hasBack = hasBack
        }

        fileprivate var patience: Double { isKept ? 3 : 1 }
        /// What it frees, times how unlikely it is to be missed.
        fileprivate var worth: Double { memory * hidden / patience }
    }

    /// Going back and forth between two pages never puts either to sleep.
    private static let grace = 30.0
    private static let backAfter = 60.0

    package init() {}

    /// `mode` is `least`, `balanced` or `ready`. `short` means the Mac is running out of memory, so everything that can sleep does.
    package init(_ pages: [Page], mode: String, installed: Double, short: Bool = false) {
        let (share, longest): (Double, Double) =
            switch mode {
            case "least": (0.01, 2 * 60)
            case "ready": (0.15, 6 * 3600)
            default: (0.02, 10 * 60)
            }
        let budget = short ? 0 : installed * share
        var held = pages.reduce(0) { $0 + $1.memory }
        func wait(_ seconds: Double) { next = max(1, min(next ?? .infinity, seconds)) }

        let idle = pages.filter { !$0.isBusy }.sorted { $0.worth > $1.worth }
        for page in idle {
            let left = longest * page.patience - page.hidden
            if short || left <= 0 || (held > budget && page.hidden >= Self.grace) {
                held -= page.memory
                sleep.append(page.id)
                continue
            }
            wait(left)
            if page.hasBack { if page.hidden >= Self.backAfter { back.append(page.id) } else { wait(Self.backAfter - page.hidden) } }
        }
        // Young pages keep the total too high for the moment.
        if held > budget, !short { for page in idle where page.hidden < Self.grace { wait(Self.grace - page.hidden) } }
        // Busy pages are asked again now and then.
        for page in pages where page.isBusy { wait(max(longest * page.patience - page.hidden, Self.backAfter)) }
    }
}
