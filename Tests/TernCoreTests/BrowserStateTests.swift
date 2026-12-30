import Foundation
import TernCore
import Testing

struct BrowserStateTests {
    @Test func closingArchivesUnpinnedTabsButKeepsPinnedOnes() {
        var s = Sample(tabs: 3)
        s.state.togglePin(s.tabs[2])
        s.state.close(s.tabs[2])
        #expect(s.state.space(s.space)?.pinned == [s.tabs[2]])
        #expect(s.selected != s.tabs[2])
        s.state.close(s.tabs[1])
        #expect(s.state.items[s.tabs[1]] == nil)
        #expect(s.state.archive[0].id == s.tabs[1])
        #expect(s.state.restore() == s.tabs[1])
        #expect(s.selected == s.tabs[1])
    }

    @Test func pinningRemembersTheHomePage() {
        var s = Sample(tabs: 1)
        s.state.togglePin(s.tabs[0])
        #expect(s.state.items[s.tabs[0]]?.tab?.home == "https://site0.com/")
        s.state.togglePin(s.tabs[0])
        #expect(s.state.items[s.tabs[0]]?.tab?.home == nil)
    }

    @Test func movingDownAListLandsWhereDropped() {
        var s = Sample(tabs: 3)  // shown newest first: 2 1 0
        #expect(s.state.move(s.tabs[2], to: .today(space: s.space), at: 2) == true)
        #expect(s.today == [s.tabs[1], s.tabs[2], s.tabs[0]])
    }

    @Test func aFolderCannotGoInsideItself() throws {
        var s = Sample()
        let a = s.state.newFolder("A", in: s.space)!
        let b = s.state.newFolder("B", in: s.space, inside: a)!
        #expect(s.state.move(a, to: .folder(b), at: 0) == false)
        #expect(s.state.move(a, to: .folder(a), at: 0) == false)
        #expect(s.state.home(of: b) == s.space)
    }

    @Test func archivingAFolderTakesTheTabOnScreenWithIt() {
        var s = Sample(tabs: 2)
        let folder = s.state.newFolder("Reading", in: s.space)!
        s.state.move(s.tabs[1], to: .folder(folder), at: 0)
        #expect(s.selected == s.tabs[1])
        s.state.archive(folder)
        #expect(s.selected == s.tabs[0])
        #expect(s.state.archive[0].inner.map(\.id) == [s.tabs[1]])
    }

    @Test func splittingAndTakingApart() throws {
        var s = Sample(tabs: 4)
        let split = s.state.split(s.tabs[3], with: s.tabs[2])!
        #expect(s.selected == split)
        #expect(s.state.split(s.tabs[3], with: s.tabs[1]) == split)
        #expect(s.state.items[split]?.children == [s.tabs[3], s.tabs[1], s.tabs[2]])
        s.state.resize(split, to: [2, 1, 1])
        #expect(s.state.items[split]?.split?.weights == [0.5, 0.25, 0.25])
        s.state.close(s.tabs[1])
        #expect(s.state.items[split]?.children.count == 2)
        s.state.unsplit(s.tabs[2])
        #expect(s.state.items[split] == nil)
        #expect(s.selected == s.tabs[3])
        #expect(s.today.count == 3)
    }

    @Test func sweepingSparesRecentSelectedAndPinnedTabs() {
        var s = Sample(tabs: 4)
        s.state.togglePin(s.tabs[0])
        for id in s.tabs { s.state.items[id]?.active = .distantPast }
        s.state.items[s.tabs[1]]?.active = .now
        s.state.sweep()
        #expect(s.today == [s.tabs[3], s.tabs[1]])
        #expect(s.state.archive.map(\.auto) == [true])
        #expect(s.state.restore() == nil, "tabs that aged out are not what the user last closed")
    }

    @Test func removingASpaceArchivesItsTabs() {
        var s = Sample(tabs: 2)
        s.state.removeSpace(s.space)
        #expect(s.state.spaces.count == 1, "the last Space stays")
        let second = s.state.add(Space(title: "Work", icon: "briefcase", tint: 1))
        s.state.removeSpace(s.space)
        #expect(s.state.current == second)
        #expect(s.state.archive.count == s.tabs.count)
    }

    @Test func stylesAndLinkRules() {
        var state = BrowserState()
        let home = state.current, work = state.add(Space(title: "Work", icon: "briefcase"))
        state.rules = [
            LinkRule(text: "  ", space: home), LinkRule(text: "GitHub.com/acme", space: work), LinkRule(text: "github.com", space: home),
            LinkRule(text: "gone", space: "deleted"),
        ]
        #expect(state.route("https://github.com/acme/x") == work)
        #expect(state.route("https://github.com/other") == home)
        #expect(state.route("https://gone.example") == nil, "the Space was deleted")
        #expect(state.route("https://example.com") == nil)

        state.set(SiteStyle(host: "a.com", css: "p{}", on: true))
        state.set(SiteStyle(host: "a.com", css: "b{}", on: true))
        #expect(state.styles == [SiteStyle(host: "a.com", css: "b{}", on: true)])
        state.set(SiteStyle(host: "a.com", css: " ", on: true))
        #expect(state.styles.isEmpty)
    }

    @Test func notesBehaveLikeTabs() throws {
        var s = Sample(tabs: 1)
        let note = s.state.newNote(in: s.space)!
        s.state.items[note]?.note?.title = "Buy rope"
        #expect(Suggestions(for: "rope", in: s.state, try History(folder: nil)).rows.contains { $0.action == .show(note) })
        let split = s.state.split(s.tabs[0], with: note)!
        #expect(s.state.items[split]?.children.count == 2)
        s.state.archive(note)
        #expect(s.state.restore() == note)
        #expect(s.state.items[note]?.label == "Buy rope")
    }

    @Test func discardingLeavesNoTrace() {
        var s = Sample(tabs: 2)
        s.state.discard(s.tabs[1])
        #expect(s.today == [s.tabs[0]])
        #expect(s.selected == s.tabs[0])
        s.state.discard("missing")
        #expect(s.state.archive.isEmpty)
    }

    @Test func aFolderWithAFeedFollowsItsSource() throws {
        func link(_ n: Int) -> Link { Link(url: "https://example.com/\(n)", title: "Item \(n)") }
        var s = Sample(tabs: 1)
        let folder = s.state.newFolder("News", in: s.space, feed: "https://example.com/feed")!
        func titles() -> [String?] { s.state.items[folder]!.children.map { s.state.items[$0]?.label } }
        #expect(s.state.fill(folder, with: [link(2), link(1)]) == true)
        #expect(titles() == ["Item 2", "Item 1"])
        #expect(s.state.fill(folder, with: [link(2), link(1)]) == false)

        // Closed by the user, it stays away while the source still lists it.
        s.state.archive(s.state.items[folder]!.children[0])
        #expect(s.state.fill(folder, with: [link(3), link(2), link(1)]) == true)
        #expect(titles() == ["Item 3", "Item 1"])

        // Gone from the source, it leaves, unless it is on screen. Tabs the user added stay.
        s.state.select(s.state.items[folder]!.children[0], in: s.space)
        s.state.move(s.tabs[0], to: .folder(folder), at: 2)
        s.state.fill(folder, with: [])
        #expect(titles() == ["Item 3", "Site 0"])
        #expect(s.state.fill("missing", with: [link(1)]) == false)
    }
}
