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
        /// A kept tab (pinned, favourite, or inside a folder), which people come back to more often.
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

    private struct Policy {
        /// Fraction of physical RAM allotted to background pages.
        var share: Double
        /// Minimum background RAM budget in megabytes.
        var floor: Double
        /// Minimum unseen seconds before a tab can be put to sleep for exceeding the RAM budget.
        var grace: Double
        /// Maximum unseen seconds before an idle tab sleeps even when memory is plentiful.
        var longest: Double
        /// Unseen seconds before releasing back-forward page caches.
        var backAfter: Double
        /// Most recently used background tabs shielded from early budget eviction unless runaway.
        var keepRecent: Int

        static func forMode(_ mode: String) -> Policy {
            switch mode {
            case "least":
                Policy(share: 0.04, floor: 384, grace: 30, longest: 2 * 60, backAfter: 60, keepRecent: 0)
            case "ready":
                Policy(share: 0.25, floor: 2048, grace: 15 * 60, longest: 12 * 3600, backAfter: 15 * 60, keepRecent: 12)
            default:
                Policy(share: 0.12, floor: 1024, grace: 5 * 60, longest: 60 * 60, backAfter: 5 * 60, keepRecent: 5)
            }
        }
    }

    package init() {}

    /// `mode` is `least`, `balanced` or `ready`. `short` means the Mac is running out of memory, so everything that can sleep does.
    package init(_ pages: [Page], mode: String, installed: Double, short: Bool = false) {
        let policy = Policy.forMode(mode)
        let budget = short ? 0 : max(policy.floor, installed * policy.share)
        // Even a recently used tab can be evicted if it is leaking a runaway share of memory on its own.
        let runaway = max(1024.0, budget * 0.6)
        var held = pages.reduce(0) { $0 + $1.memory }
        func wait(_ seconds: Double) { next = max(1, min(next ?? .infinity, seconds)) }

        let idle = pages.filter { !$0.isBusy }
        let recent: Set<String> =
            short || policy.keepRecent == 0
            ? []
            : Set(
                idle.sorted { ($0.hidden, $0.memory, $0.id) < ($1.hidden, $1.memory, $1.id) }
                    .prefix(policy.keepRecent)
                    .map(\.id))
        let ordered = idle.sorted { $0.worth > $1.worth }
        var sleeping: Set<String> = []

        for page in ordered {
            let left = policy.longest * page.patience - page.hidden
            let waitGrace = policy.grace * page.patience
            let isProtected = recent.contains(page.id) && page.memory < runaway
            if short || left <= 0 || (!isProtected && held > budget && page.hidden >= waitGrace) {
                held -= page.memory
                sleep.append(page.id)
                sleeping.insert(page.id)
                continue
            }
            wait(left)
            if page.hasBack {
                if page.hidden >= policy.backAfter { back.append(page.id) } else { wait(policy.backAfter - page.hidden) }
            }
        }
        // Young evictable pages keep the total over budget for the moment; check again once their grace expires.
        if held > budget, !short {
            for page in ordered where !sleeping.contains(page.id) {
                let waitGrace = policy.grace * page.patience
                let isProtected = recent.contains(page.id) && page.memory < runaway
                if !isProtected, page.hidden < waitGrace { wait(waitGrace - page.hidden) }
            }
        }
        // Busy pages are asked again now and then.
        for page in pages where page.isBusy { wait(max(policy.longest * page.patience - page.hidden, policy.backAfter)) }
    }
}
