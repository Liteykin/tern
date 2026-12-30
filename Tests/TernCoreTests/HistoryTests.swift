import Foundation
import TernCore
import Testing

struct HistoryTests {
    @Test func whatNotesHoldOutlivesClosingButNotTheArchive() throws {
        let folder = try TemporaryFolder()
        var state = BrowserState()
        let note = state.newNote(board: true, in: state.current)!
        try History(folder: folder.url).setNote(note, "<path/>")
        state.archive(note)
        try History(folder: folder.url).sweepNotes(in: state)
        #expect(try History(folder: folder.url).note(note) == "<path/>")
        state.archive = []
        try History(folder: folder.url).sweepNotes(in: state)
        #expect(try History(folder: folder.url).note(note) == "")
    }

    @Test func historyComesOverFromAnotherBrowser() throws {
        let folder = try TemporaryFolder(), file = folder.file("History")
        try Database(file: file).execute(
            """
            CREATE TABLE urls(id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR, visit_count INTEGER, last_visit_time INTEGER, hidden INTEGER);
            INSERT INTO urls VALUES(1,'https://a.example/','A',9,13400000000000000,0),(2,'https://b.example/',NULL,1,13400000001000000,0),
                                   (3,'chrome://settings','S',5,13400000000000000,0),(4,'https://c.example/','C',5,13400000000000000,1);
            """)
        let before = try Data(contentsOf: file), history = try History(folder: nil)
        history.visit("https://a.example/", title: "", at: .at(5))
        #expect(history.add(from: file) == 2)
        #expect(history.add(from: file) == 2)
        #expect(history.find("").count == 2)
        let a = try #require(history.find("a.example").first)
        #expect(a.title == "A" && a.count == 9 && a.last == .at(1_755_526_400))
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func quittingLeavesOneTidyDatabase() throws {
        let folder = try TemporaryFolder()
        let history = try History(folder: folder.url)
        for n in 0..<200 { history.visit("https://example.com/\(n)", title: "Tides", at: .at(Double(n))) }
        #expect(folder.size(of: "history.sqlite-wal") > 0)
        history.tidy()
        #expect(folder.size(of: "history.sqlite-wal") == 0, "the log is folded in")
        #expect(try History(folder: folder.url).find("Tides", limit: 500).count == 200)
    }

    @Test func historyIsFoundByWhatSomeoneRemembers() throws {
        let folder = try TemporaryFolder()
        // A history from before there was an index of its words.
        try Database(file: folder.file("history.sqlite")).execute(
            """
            CREATE TABLE pages(url TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', count INTEGER NOT NULL DEFAULT 0, last REAL NOT NULL);
            INSERT INTO pages VALUES('https://old.example/','Café in the harbour',1,50.0);
            """)
        let history = try History(folder: folder.url)
        for (url, title, time) in [
            ("https://a.example/boats", "Wooden boat", 100.0), ("https://b.example/", "Boats and lamps", 200), ("https://c.example/", "100% wool", 300),
            ("https://d.example/", "Boat, boat, boat", 400), ("https://e.example/wooden", "Chairs", 500),
        ] { history.visit(url, title: title, at: .at(time)) }
        func found(_ words: String..., from: Double = 0, to: Double = 1e9) -> [String] {
            history.recall(words, nil, since: .at(from), until: .at(to), limit: 8).map(\.title)
        }
        #expect(found("cafe") == ["Café in the harbour"])
        #expect(found("boats", "lamps").first == "Boats and lamps", "the rare word decides, not the one that is everywhere")
        #expect(found("wooden") == ["Wooden boat", "Chairs"], "in the title a word counts for more than in the address")
        #expect(found("boats", from: 150, to: 250) == ["Boats and lamps"])
        #expect(found(from: 250, to: 350) == ["100% wool"])
        #expect(found("submarine").isEmpty)
        // Signs that mean something to the index are only signs here.
        for odd in ["\"", "*", "a\"b", "NEAR(", "title:", "-", "OR", "wool\" OR \"x"] { _ = found(odd) }
        #expect(found("wool\" OR \"boats").isEmpty)
        // The index follows every change.
        history.retitle("https://b.example/", "Kites")
        #expect(found("lamps").isEmpty)
        #expect(found("kite") == ["Kites"])
        history.forget("https://b.example/")
        #expect(found("kites").isEmpty)
        history.clear()
        #expect(found("wooden", "cafe").isEmpty)
    }

    /// A direction made from a few numbers, with something in common to all, as real ones have.
    private func direction(_ parts: (at: Int, value: Int8)..., model: Int = 7) -> Meaning {
        var vector = (0..<512).map { Int8($0 % 3 == 0 ? 30 : 0) }
        for part in parts { for n in (part.at * 32 + 1)..<(part.at * 32 + 31) { vector[n] = part.value } }
        return Meaning(model: model, vector: vector)
    }

    @Test func historyIsFoundByMeaning() throws {
        let history = try History(folder: nil)
        for n in 0..<60 {
            history.visit("https://site.example/\(n)", title: "Page \(n)", at: .at(Double(n)))
            history.learn("https://site.example/\(n)", direction((n % 12, 60), (12 + n % 3, 20)))
        }
        history.learn("https://never.example/", direction((3, 60)))
        let ask = direction((3, 50))
        func near(from: Double = 0, to: Double = 1e9) -> [String] { history.near(ask, since: .at(from), until: .at(to), limit: 4).map(\.title) }
        #expect(near().count == 4)
        #expect(Set(near()).isSubset(of: ["Page 3", "Page 15", "Page 27", "Page 39", "Page 51"]))
        #expect(near(from: 20, to: 30) == ["Page 27"])
        #expect(history.near(direction((3, 50), model: 8), limit: 4).isEmpty, "other models' numbers mean something else")
        #expect(history.recall(["27"], ask, limit: 3).first?.title == "Page 27", "found both ways comes before found one way")
        // What is forgotten is forgotten here too.
        history.forget("https://site.example/27")
        #expect(near(from: 20, to: 30).isEmpty)
        history.clear()
        #expect(near().isEmpty)
        history.visit("https://new.example/", title: "New", at: .at(1))
        #expect(history.unlearned(limit: 9).count == 1)
    }
}
