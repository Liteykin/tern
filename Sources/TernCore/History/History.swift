import Foundation

/// A page someone has been to.
package struct Visit: Identifiable, Hashable, Sendable {
    package var url: String
    package var title: String
    package var count: Int
    package var last: Date
    package var id: String { url }

    static let columns = "p.url,p.title,p.count,p.last"
    init(_ row: borrowing Database.Row) {
        url = row.text(0)
        title = row.text(1)
        count = row.whole(2)
        last = Date(timeIntervalSince1970: row.number(3))
    }
}

/// The database: pages visited, what they are about, and what is written in notes.
package final class History {
    let db: Database

    /// Without a folder nothing is ever written down.
    package init(folder: URL?) throws {
        db = try Database(file: folder?.appending(path: "history.sqlite"))
        try db.execute(
            """
            PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;
            CREATE TABLE IF NOT EXISTS pages(url TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', count INTEGER NOT NULL DEFAULT 0, last REAL NOT NULL);
            CREATE INDEX IF NOT EXISTS pages_last ON pages(last DESC);
            CREATE TABLE IF NOT EXISTS notes(id TEXT PRIMARY KEY, body TEXT NOT NULL) WITHOUT ROWID;
            """)
        try db.execute(Meaning.tables)
        // An index of the words in titles and addresses. It holds no copy of them and goes by row, so this file must never be vacuumed.
        if db.first("SELECT 1 FROM sqlite_master WHERE name='words'", read: { _ in true }) == nil {
            try db.execute(
                """
                CREATE VIRTUAL TABLE words USING fts5(title, url, content='pages', tokenize='porter unicode61 remove_diacritics 2');
                CREATE TRIGGER words_come AFTER INSERT ON pages BEGIN INSERT INTO words(rowid,title,url) VALUES(new.rowid,new.title,new.url); END;
                CREATE TRIGGER words_go AFTER DELETE ON pages BEGIN INSERT INTO words(words,rowid,title,url) VALUES('delete',old.rowid,old.title,old.url); END;
                CREATE TRIGGER words_change AFTER UPDATE OF title ON pages WHEN old.title<>new.title BEGIN
                  INSERT INTO words(words,rowid,title,url) VALUES('delete',old.rowid,old.title,old.url);
                  INSERT INTO words(rowid,title,url) VALUES(new.rowid,new.title,new.url); END;
                INSERT INTO words(words) VALUES('rebuild');
                """)
        }
    }

    /// Folds the log of recent changes into the database, so that it does not grow and need not be read at the next start.
    package func tidy() { db.each("PRAGMA wal_checkpoint(TRUNCATE)") { _ in } }

    // MARK: Pages

    package func visit(_ url: String, title: String, at time: Date = .now) {
        db.run(
            """
            INSERT INTO pages(url,title,count,last) VALUES(?1,?2,1,?3)
            ON CONFLICT(url) DO UPDATE SET count=count+1, last=excluded.last, title=CASE WHEN excluded.title='' THEN title ELSE excluded.title END
            """, .text(url), .text(title), .number(time.timeIntervalSince1970))
    }

    package func retitle(_ url: String, _ title: String) { db.run("UPDATE pages SET title=?2 WHERE url=?1", .text(url), .text(title)) }
    package func forget(_ url: String) { db.run("DELETE FROM pages WHERE url=?1", .text(url)) }
    package func clear(since: Date = .distantPast) { db.run("DELETE FROM pages WHERE last>=?1", .number(since.timeIntervalSince1970)) }

    package func clear(from start: Date, to end: Date) {
        db.run("DELETE FROM pages WHERE last>=?1 AND last<?2", .number(start.timeIntervalSince1970), .number(end.timeIntervalSince1970))
    }
    package func page(_ url: String) -> Visit? { db.rows("SELECT \(Visit.columns) FROM pages p WHERE p.url=?1", .text(url)) { Visit($0) }.first }
    package func mostVisited(_ limit: Int) -> [Visit] {
        db.rows("SELECT \(Visit.columns) FROM pages p ORDER BY p.count DESC, p.last DESC LIMIT ?1", .whole(limit)) { Visit($0) }
    }

    /// Pages containing every word of the query, most recent first.
    package func find(_ query: String, limit: Int = 300) -> [Visit] {
        let words = query.split(whereSeparator: \.isWhitespace).map { word in
            Database.Value.text("%" + word.replacing("\\", with: "\\\\").replacing("%", with: "\\%").replacing("_", with: "\\_") + "%")
        }
        let conditions = (0..<words.count).map { " AND (p.url LIKE ?\($0 + 1) ESCAPE '\\' OR p.title LIKE ?\($0 + 1) ESCAPE '\\')" }.joined()
        return db.rows("SELECT \(Visit.columns) FROM pages p WHERE 1\(conditions) ORDER BY p.last DESC LIMIT \(limit)", words) { Visit($0) }
    }

    /// Pages from a stretch of time that have any of the words, best match first. Rare words count for more than common
    /// ones, and a word in the title for more than one in the address (BM25). Without words, all pages, latest first.
    package func find(anyOf words: [String], since: Date, until: Date, limit: Int) -> [Visit] {
        let (since, until) = (Database.Value.number(since.timeIntervalSince1970), Database.Value.number(until.timeIntervalSince1970))
        // In quotes a word is only a word, whatever signs it holds. Longer ones also match where they are just the beginning.
        let ask = words.filter { $0.contains { $0.isLetter || $0.isNumber } }.map { "\"\($0.replacing("\"", with: " "))\"" + ($0.count > 3 ? "*" : "") }
        guard !ask.isEmpty else {
            guard words.isEmpty else { return [] }
            return db.rows("SELECT \(Visit.columns) FROM pages p WHERE p.last>=?1 AND p.last<?2 ORDER BY p.last DESC LIMIT ?3", since, until, .whole(limit)) {
                Visit($0)
            }
        }
        return db.rows(
            """
            SELECT \(Visit.columns) FROM words JOIN pages p ON p.rowid=words.rowid
            WHERE words MATCH ?1 AND p.last>=?2 AND p.last<?3 ORDER BY bm25(words,4.0,1.0), p.last DESC LIMIT ?4
            """, .text(ask.joined(separator: " OR ")), since, until, .whole(limit)
        ) { Visit($0) }
    }

    /// Brings in pages from a browser that keeps its history the way Chrome does. The file is only read, and pages
    /// already here keep the higher count. Returns how many there were.
    package func add(from file: URL) -> Int {
        guard let other = try? Database(reading: file) else { return 0 }
        var n = 0
        db.together {
            other.each(
                """
                SELECT url, COALESCE(title,''), visit_count, last_visit_time/1000000.0-11644473600 FROM urls
                WHERE hidden=0 AND last_visit_time>0 AND (url LIKE 'http://%' OR url LIKE 'https://%') ORDER BY last_visit_time DESC LIMIT 50000
                """
            ) { row in
                db.run(
                    """
                    INSERT INTO pages(url,title,count,last) VALUES(?1,?2,?3,?4)
                    ON CONFLICT(url) DO UPDATE SET count=MAX(count,excluded.count), last=MAX(last,excluded.last),
                      title=CASE WHEN title='' THEN excluded.title ELSE title END
                    """, .text(row.text(0)), .text(row.text(1)), .whole(row.whole(2)), .number(row.number(3)))
                n += 1
            }
        }
        return n
    }

    // MARK: Notes

    package func note(_ id: String) -> String { db.first("SELECT body FROM notes WHERE id=?1", .text(id)) { $0.text(0) } ?? "" }

    package func setNote(_ id: String, _ body: String) {
        db.run("INSERT INTO notes VALUES(?1,?2) ON CONFLICT(id) DO UPDATE SET body=excluded.body", .text(id), .text(body))
    }

    /// Drops the contents of notes that no longer exist anywhere, archive included.
    package func sweepNotes(in state: BrowserState) {
        let ids = db.rows("SELECT id FROM notes") { $0.text(0) }
        guard !ids.isEmpty else { return }
        let archived = Set(state.archive.flatMap { [$0.id] + $0.inner.map(\.id) })
        for id in ids where state.items[id] == nil && !archived.contains(id) { db.run("DELETE FROM notes WHERE id=?1", .text(id)) }
    }
}
