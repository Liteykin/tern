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
        let rest = PageRest([page("a", 100, 40), page("b", 100, 300)], mode: "balanced", installed: 16000)
        #expect(rest.sleep.isEmpty && rest.back.isEmpty && rest.next == 300)
        #expect(PageRest([], mode: "balanced", installed: 16000) == PageRest(), "with nothing out of sight there is nothing to wait for")
    }

    @Test func longUnseenPagesSleepAndFavouritesLastLonger() {
        var kept = page("kept", 50, 1000)
        kept.isKept = true
        let rest = PageRest([page("old", 50, 1000), kept], mode: "balanced", installed: 16000)
        #expect(rest.sleep == ["old"] && rest.next == 800)
    }

    @Test func overBudgetTheCostliestGoFirstAndOnlyAsManyAsNeeded() {
        let pages = [page("small", 60, 100), page("huge", 500, 90), page("mid", 200, 80)]
        #expect(PageRest(pages, mode: "balanced", installed: 16000).sleep == ["huge"], "320 MB is the budget on a Mac with 16 GB")
        #expect(PageRest(pages, mode: "balanced", installed: 8000).sleep == ["huge", "mid"])
        #expect(PageRest(pages, mode: "ready", installed: 16000).sleep.isEmpty)
    }

    @Test func aPageJustLeftStaysUnlessMemoryIsShort() {
        let rest = PageRest([page("a", 900, 5)], mode: "least", installed: 16000)
        #expect(rest.sleep.isEmpty && rest.next == 25)
        #expect(PageRest([page("a", 900, 5)], mode: "ready", installed: 16000, short: true).sleep == ["a"])
    }

    @Test(arguments: [false, true])
    func busyPagesStayAndAreAskedAgain(short: Bool) {
        var busy = page("a", 900, 9000)
        busy.isBusy = true
        let rest = PageRest([busy], mode: "least", installed: 8000, short: short)
        #expect(rest.sleep.isEmpty && rest.next == 60)
    }

    @Test func pagesBehindTheBackButtonGoAfterAMinute() {
        var a = page("a", 10, 61), b = page("b", 10, 20)
        a.hasBack = true
        b.hasBack = true
        let rest = PageRest([a, b], mode: "balanced", installed: 16000)
        #expect(rest.back == ["a"] && rest.next == 40)
    }
}
