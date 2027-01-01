import Foundation

/// A page someone has been to.
package struct Visit: Identifiable, Hashable, Codable, Sendable {
    package var url: String
    package var title: String
    package var count: Int
    package var last: Date
    package var id: String { url }

    package init(url: String, title: String, count: Int, last: Date) {
        self.url = url
        self.title = title
        self.count = count
        self.last = last
    }

    static let columns = "p.url,p.title,p.count,p.last"
    init(_ row: borrowing Database.Row) {
        url = row.text(0)
        title = row.text(1)
        count = row.whole(2)
        last = Date(timeIntervalSince1970: row.number(3))
    }
}

/// A note body with its last edit time, for iCloud sync.
package struct SyncedNote: Codable, Hashable, Sendable {
    package var id: String
    package var body: String
    package var updatedAt: Date

    package init(id: String, body: String, updatedAt: Date) {
        self.id = id
        self.body = body
        self.updatedAt = updatedAt
    }
}

/// One device's browsing history and deletion record, synced as its own file so devices never overwrite each other.
package struct HistorySnapshot: Codable, Hashable, Sendable {
    package var deviceID: String
    package var updatedAt: Date
    package var clearedBefore: Date
    package var visits: [Visit]
    package var forgotten: [String: Date]

    package init(deviceID: String, updatedAt: Date = .now, clearedBefore: Date = .distantPast, visits: [Visit] = [], forgotten: [String: Date] = [:]) {
        self.deviceID = deviceID
        self.updatedAt = updatedAt
        self.clearedBefore = clearedBefore
        self.visits = visits
        self.forgotten = forgotten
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
            CREATE TABLE IF NOT EXISTS history_tombstones(url TEXT PRIMARY KEY, deleted REAL NOT NULL) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS note_meta(id TEXT PRIMARY KEY, updated REAL NOT NULL) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS sync_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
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
        let stamp = time.timeIntervalSince1970
        db.run(
            """
            INSERT INTO pages(url,title,count,last) VALUES(?1,?2,1,?3)
            ON CONFLICT(url) DO UPDATE SET count=count+1, last=excluded.last, title=CASE WHEN excluded.title='' THEN title ELSE excluded.title END
            """, .text(url), .text(title), .number(stamp))
        db.run("DELETE FROM history_tombstones WHERE url=?1 AND deleted<=?2", .text(url), .number(stamp))
    }

    package func retitle(_ url: String, _ title: String) { db.run("UPDATE pages SET title=?2 WHERE url=?1", .text(url), .text(title)) }
    package func forget(_ url: String, at time: Date = .now) {
        db.run("DELETE FROM pages WHERE url=?1", .text(url))
        db.run(
            "INSERT INTO history_tombstones(url,deleted) VALUES(?1,?2) ON CONFLICT(url) DO UPDATE SET deleted=MAX(deleted,excluded.deleted)",
            .text(url), .number(time.timeIntervalSince1970))
    }
    package func clear(since: Date = .distantPast, at now: Date = .now) {
        db.run("DELETE FROM pages WHERE last>=?1", .number(since.timeIntervalSince1970))
        if since <= Date(timeIntervalSince1970: 0) {
            setClearedBefore(now)
            db.run("DELETE FROM history_tombstones WHERE deleted<=?1", .number(now.timeIntervalSince1970))
        }
    }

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
        (try? Database.withReadableCopy(of: file) { other in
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
        }) ?? 0
    }

    /// Brings in pages from Safari's History.db (which Apple syncs across iCloud devices).
    /// Safari stores visit timestamps as seconds since 2001-01-01 (Apple Reference Date).
    package func addFromSafari(file: URL) -> Int {
        (try? Database.withReadableCopy(of: file) { safari in
            let cleared = clearedBefore.timeIntervalSince1970
            var n = 0
            db.together {
                safari.each(
                    """
                    SELECT hi.url,
                           COALESCE((SELECT hv2.title FROM history_visits hv2 WHERE hv2.history_item=hi.id AND hv2.title IS NOT NULL AND hv2.title<>'' ORDER BY hv2.visit_time DESC LIMIT 1), ''),
                           hi.visit_count,
                           MAX(hv.visit_time) + 978307200.0
                    FROM history_items hi
                    JOIN history_visits hv ON hv.history_item=hi.id
                    WHERE hi.url LIKE 'http://%' OR hi.url LIKE 'https://%'
                    GROUP BY hi.id
                    ORDER BY MAX(hv.visit_time) DESC
                    LIMIT 50000
                    """
                ) { row in
                    let last = row.number(3)
                    guard last > cleared else { return }
                    let url = row.text(0)
                    if let deleted = tombstone(for: url), deleted >= last { return }
                    db.run(
                        """
                        INSERT INTO pages(url,title,count,last) VALUES(?1,?2,?3,?4)
                        ON CONFLICT(url) DO UPDATE SET count=MAX(count,excluded.count), last=MAX(last,excluded.last),
                          title=CASE WHEN title='' THEN excluded.title ELSE title END
                        """, .text(url), .text(row.text(1)), .whole(max(1, row.whole(2))), .number(last))
                    n += 1
                }
            }
            return n
        }) ?? 0
    }

    /// Merges already-parsed visits (for example from Safari's exported `History.json`).
    package func add(visits: [Visit]) -> Int {
        guard !visits.isEmpty else { return 0 }
        let cleared = clearedBefore.timeIntervalSince1970
        var n = 0
        db.together {
            for visit in visits {
                guard visit.url.hasPrefix("http://") || visit.url.hasPrefix("https://") else { continue }
                let last = visit.last.timeIntervalSince1970
                guard last > cleared else { continue }
                if let deleted = tombstone(for: visit.url), deleted >= last { continue }
                db.run(
                    """
                    INSERT INTO pages(url,title,count,last) VALUES(?1,?2,?3,?4)
                    ON CONFLICT(url) DO UPDATE SET count=MAX(count,excluded.count), last=MAX(last,excluded.last),
                      title=CASE WHEN title='' THEN excluded.title ELSE title END
                    """, .text(visit.url), .text(visit.title), .whole(max(1, visit.count)), .number(last))
                n += 1
            }
        }
        return n
    }

    // MARK: iCloud Sync

    package var clearedBefore: Date {
        guard let text = db.first("SELECT value FROM sync_meta WHERE key='cleared_before'", read: { $0.text(0) }), let seconds = Double(text) else {
            return .distantPast
        }
        return Date(timeIntervalSince1970: seconds)
    }

    private func setClearedBefore(_ date: Date) {
        let current = clearedBefore.timeIntervalSince1970
        let next = max(current, date.timeIntervalSince1970)
        db.run(
            "INSERT INTO sync_meta(key,value) VALUES('cleared_before',?1) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            .text(String(next)))
    }

    private func tombstone(for url: String) -> Double? {
        db.first("SELECT deleted FROM history_tombstones WHERE url=?1", .text(url)) { $0.number(0) }
    }

    /// Exports this device's history and deletion tombstones for iCloud sync.
    package func exportSnapshot(deviceID: String, limit: Int = 50_000) -> HistorySnapshot {
        let cutoff = Date.now.addingTimeInterval(-90 * 86_400).timeIntervalSince1970
        db.run("DELETE FROM history_tombstones WHERE deleted<?1", .number(cutoff))
        let visits = db.rows("SELECT \(Visit.columns) FROM pages p ORDER BY p.last DESC LIMIT ?1", .whole(limit)) { Visit($0) }
        var forgotten: [String: Date] = [:]
        db.each("SELECT url,deleted FROM history_tombstones") { row in
            forgotten[row.text(0)] = Date(timeIntervalSince1970: row.number(1))
        }
        return HistorySnapshot(deviceID: deviceID, updatedAt: .now, clearedBefore: clearedBefore, visits: visits, forgotten: forgotten)
    }

    /// Merges peer device snapshots into the local SQLite database. Returns how many pages or deletions were applied.
    @discardableResult package func merge(_ snapshots: [HistorySnapshot]) -> Int {
        guard !snapshots.isEmpty else { return 0 }
        var globalCleared = clearedBefore
        var mergedTombstones: [String: Date] = [:]
        db.each("SELECT url,deleted FROM history_tombstones") { row in
            mergedTombstones[row.text(0)] = Date(timeIntervalSince1970: row.number(1))
        }
        for snapshot in snapshots {
            if snapshot.clearedBefore > globalCleared { globalCleared = snapshot.clearedBefore }
            for (url, deleted) in snapshot.forgotten {
                if let existing = mergedTombstones[url] {
                    if deleted > existing { mergedTombstones[url] = deleted }
                } else {
                    mergedTombstones[url] = deleted
                }
            }
        }
        var changes = 0
        db.together {
            if globalCleared > clearedBefore {
                setClearedBefore(globalCleared)
                db.run("DELETE FROM pages WHERE last<=?1", .number(globalCleared.timeIntervalSince1970))
                changes += 1
            }
            for (url, deleted) in mergedTombstones {
                db.run(
                    "INSERT INTO history_tombstones(url,deleted) VALUES(?1,?2) ON CONFLICT(url) DO UPDATE SET deleted=MAX(deleted,excluded.deleted)",
                    .text(url), .number(deleted.timeIntervalSince1970))
                db.run("DELETE FROM pages WHERE url=?1 AND last<=?2", .text(url), .number(deleted.timeIntervalSince1970))
            }
            for snapshot in snapshots {
                for visit in snapshot.visits {
                    guard visit.last > globalCleared else { continue }
                    if let deleted = mergedTombstones[visit.url], deleted >= visit.last { continue }
                    let existing = page(visit.url)
                    if let existing, existing.count >= visit.count, existing.last >= visit.last, !existing.title.isEmpty || visit.title.isEmpty {
                        continue
                    }
                    db.run(
                        """
                        INSERT INTO pages(url,title,count,last) VALUES(?1,?2,?3,?4)
                        ON CONFLICT(url) DO UPDATE SET
                          count=MAX(count,excluded.count),
                          last=MAX(last,excluded.last),
                          title=CASE WHEN excluded.last>=last AND excluded.title<>'' THEN excluded.title WHEN title='' THEN excluded.title ELSE title END
                        """, .text(visit.url), .text(visit.title), .whole(visit.count), .number(visit.last.timeIntervalSince1970))
                    changes += 1
                }
            }
        }
        return changes
    }

    // MARK: Notes

    package func note(_ id: String) -> String { db.first("SELECT body FROM notes WHERE id=?1", .text(id)) { $0.text(0) } ?? "" }

    package func setNote(_ id: String, _ body: String, updatedAt: Date = .now) {
        db.run("INSERT INTO notes VALUES(?1,?2) ON CONFLICT(id) DO UPDATE SET body=excluded.body", .text(id), .text(body))
        db.run(
            "INSERT INTO note_meta(id,updated) VALUES(?1,?2) ON CONFLICT(id) DO UPDATE SET updated=MAX(updated,excluded.updated)",
            .text(id), .number(updatedAt.timeIntervalSince1970))
    }

    package func allNotes() -> [SyncedNote] {
        db.rows("SELECT n.id, n.body, COALESCE(m.updated, 0) FROM notes n LEFT JOIN note_meta m ON m.id=n.id") { row in
            SyncedNote(id: row.text(0), body: row.text(1), updatedAt: Date(timeIntervalSince1970: row.number(2)))
        }
    }

    @discardableResult package func mergeNotes(_ remote: [SyncedNote]) -> Int {
        var applied = 0
        db.together {
            for item in remote {
                let localUpdated = db.first("SELECT updated FROM note_meta WHERE id=?1", .text(item.id)) { $0.number(0) } ?? -1
                if item.updatedAt.timeIntervalSince1970 > localUpdated {
                    setNote(item.id, item.body, updatedAt: item.updatedAt)
                    applied += 1
                }
            }
        }
        return applied
    }

    /// Drops the contents of notes that no longer exist anywhere, archive included.
    package func sweepNotes(in state: BrowserState) {
        let ids = db.rows("SELECT id FROM notes") { $0.text(0) }
        guard !ids.isEmpty else { return }
        let archived = Set(state.archive.flatMap { [$0.id] + $0.inner.map(\.id) })
        for id in ids where state.items[id] == nil && !archived.contains(id) {
            db.run("DELETE FROM notes WHERE id=?1", .text(id))
            db.run("DELETE FROM note_meta WHERE id=?1", .text(id))
        }
    }
}
