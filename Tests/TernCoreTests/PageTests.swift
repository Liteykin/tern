import TernCore
import Testing

struct PageTextTests {
    @Test func theTextIsKeptAndTheRestLeftOut() {
        let page = PageText(
            html: """
                <!doctype html><HTML><head><title>Tide &amp; time
                 | Harbour</title><style>p{color:red}</style></head><body><nav><nav>Inner</nav>Home</nav>
                 <h1>Tides</h1><p>High water is at <b>7:40</b>&nbsp;today, 3 &lt; 4 &#8212; and 5 < 6.</p><script>if (a<b) document.write('</p>')</script><!-- <p>no</p> --><p>Bring boots &unknown; all</p></body></html>
                """)
        #expect(page.title == "Tide & time | Harbour")
        #expect(page.text == "Tides\nHigh water is at 7:40 today, 3 < 4 — and 5 < 6.\nBring boots &unknown; all")
    }

    @Test func thePartThePageMarksAsItsOwnIsPreferred() {
        let long = String(repeating: "Boats leave at dawn. ", count: 20)
        #expect(PageText(html: "<body><p>Subscribe!</p><article><p>\(long)</p></article><p>More</p></body>").text == String(long.dropLast()))
        #expect(PageText(html: "<body><p>Little</p><article>x</article></body>").text == "Little\nx")
    }

    @Test(arguments: ["", "<", "<p", "<script>", "&", "&#xFFFFFFF;", "<title>", "é<é>é", "<main><main", "<nav><nav></nav>x", "</", "<!--"])
    func brokenPagesDoNoHarm(html: String) {
        _ = PageText(html: html)
    }
}

struct PageRestTests {
    private func page(_ id: String, _ memory: Double, _ hidden: Double) -> PageRest.Page { .init(id: id, memory: memory, hidden: hidden) }

    @Test func nothingSleepsWhileThereIsRoom() {
        let rest = PageRest([page("a", 200, 40), page("b", 300, 600)], mode: "balanced", installed: 16000)
        #expect(rest.sleep.isEmpty && rest.back.isEmpty && rest.next == 3000)
        #expect(PageRest([], mode: "balanced", installed: 16000) == PageRest(), "with nothing out of sight there is nothing to wait for")
    }

    @Test func recentWorkingSetStaysAwakeEvenPastHalfAMinute() {
        let pages = [
            page("t1", 450, 35),
            page("t2", 450, 60),
            page("t3", 450, 120),
            page("t4", 450, 240),
            page("t5", 450, 400),
        ]
        let rest = PageRest(pages, mode: "balanced", installed: 16000)
        #expect(rest.sleep.isEmpty, "the 5 most recently used background tabs stay awake under normal browsing")
    }

    @Test func longUnseenPagesSleepAndKeptTabsLastLonger() {
        var kept = page("kept", 100, 4000)
        kept.isKept = true
        let rest = PageRest([page("old", 100, 4000), kept], mode: "balanced", installed: 16000)
        #expect(rest.sleep == ["old"] && rest.next == 6800)
    }

    @Test func overBudgetOldNonRecentCostliestGoFirstAndOnlyAsManyAsNeeded() {
        let recent = (1...5).map { page("r\($0)", 250, Double($0 * 20)) }
        let older = [page("small", 120, 500), page("huge", 700, 450), page("mid", 400, 420)]
        // Total = 2470 MB. On 16 GB balanced budget is 1920 MB: sleeping `huge` (700) drops held to 1770 <= 1920.
        #expect(PageRest(recent + older, mode: "balanced", installed: 16000).sleep == ["huge"])
        // On 8 GB balanced budget is 1024 MB (floor): all three non-recent tabs sleep while the 5 recent tabs stay warm.
        #expect(PageRest(recent + older, mode: "balanced", installed: 8000).sleep == ["huge", "mid", "small"])
        // In ready mode (4000 MB budget, 12 recent protected) nothing sleeps.
        #expect(PageRest(recent + older, mode: "ready", installed: 16000).sleep.isEmpty)
    }

    @Test func aRunawayLeakingTabStillSleepsAfterGrace() {
        let pages = [page("leak", 1500, 360), page("normal", 500, 60)]
        #expect(PageRest(pages, mode: "balanced", installed: 16000).sleep == ["leak"])
    }

    @Test func aPageJustLeftStaysUnlessMemoryIsShort() {
        let rest = PageRest([page("a", 900, 5)], mode: "least", installed: 16000)
        #expect(rest.sleep.isEmpty && rest.next == 25)
        #expect(PageRest([page("a", 900, 5)], mode: "ready", installed: 16000, short: true).sleep == ["a"])
    }

    @Test func leastModeSleepsIdlePagesAfterTwoMinutes() {
        let pages = (1...5).map { page("p\($0)", 100, 130) }
        #expect(PageRest(pages, mode: "least", installed: 16000).sleep.count == 5)
    }

    @Test(arguments: [false, true])
    func busyPagesStayAndAreAskedAgain(short: Bool) {
        var busy = page("a", 900, 9000)
        busy.isBusy = true
        let rest = PageRest([busy], mode: "least", installed: 8000, short: short)
        #expect(rest.sleep.isEmpty && rest.next == 60)
    }

    @Test func pagesBehindTheBackButtonGoAfterFiveMinutesInBalancedAndOneMinuteInLeast() {
        var a = page("a", 10, 301), b = page("b", 10, 120)
        a.hasBack = true
        b.hasBack = true
        let balanced = PageRest([a, b], mode: "balanced", installed: 16000)
        #expect(balanced.back == ["a"] && balanced.next == 180)
        let least = PageRest([b], mode: "least", installed: 16000)
        #expect(least.sleep == ["b"])
    }
}
