import Foundation

/// What a text is about: a direction, as a list of numbers that point the same way for texts that mean similar
/// things. The Mac's own language model makes them. They live beside the history, 512 bytes a page, and a search
/// reads through all of them: at this size that beats keeping an index in memory.
package struct Meaning: Hashable, Sendable {
    /// Directions of different models cannot be compared.
    package var model: Int
    package var vector: [Int8]
    /// How alike two texts must be to count. Related ones reach 0.3 to 0.6, and most others stay below 0.4.
    package var least: Float

    package init(model: Int, vector: [Int8], least: Float = 0.3) {
        self.model = model
        self.vector = vector
        self.least = least
    }

    static let tables = """
        CREATE TABLE IF NOT EXISTS meanings(url TEXT PRIMARY KEY, model INTEGER NOT NULL, vector BLOB NOT NULL) WITHOUT ROWID;
        CREATE TRIGGER IF NOT EXISTS meanings_go AFTER DELETE ON pages BEGIN DELETE FROM meanings WHERE url=old.url; END;
        """
    /// Enough pages to know what they all have in common.
    fileprivate static let sample = 2000
}

extension History {
    /// Keeps the meaning of a page, as long as the page is in the history.
    package func learn(_ url: String, _ meaning: Meaning) {
        db.run(
            "INSERT INTO meanings SELECT url,?2,?3 FROM pages WHERE url=?1 ON CONFLICT(url) DO UPDATE SET model=excluded.model, vector=excluded.vector",
            .text(url), .whole(meaning.model), .bytes(meaning.vector))
    }

    /// Pages that have a title but no meaning yet, such as those brought over from another browser.
    package func unlearned(limit: Int) -> [Visit] {
        db.rows(
            "SELECT \(Visit.columns) FROM pages p WHERE p.title<>'' AND p.url NOT IN (SELECT url FROM meanings) ORDER BY p.last DESC LIMIT ?1", .whole(limit)
        ) { Visit($0) }
    }

    /// The pages closest in meaning, the closest first.
    package func near(_ meaning: Meaning, since: Date = .distantPast, until: Date = .distantFuture, limit: Int) -> [Visit] {
        // All pages share a good part of their direction, which says nothing about them. It is taken off first.
        var sums = [Int32](repeating: 0, count: meaning.vector.count), pages: Int32 = 0
        db.each("SELECT vector FROM meanings WHERE model=?1 LIMIT ?2", .whole(meaning.model), .whole(Meaning.sample)) { row in
            let page = row.bytes(0)
            sums.withUnsafeMutableBufferPointer { sums in for n in 0..<min(sums.count, page.count) { sums[n] &+= Int32(Int8(bitPattern: page[n])) } }
            pages += 1
        }
        // With only a few pages the average is mostly those pages themselves, so it counts for less.
        let common = Direction(sums: sums, over: pages + 8), ask = Direction(meaning.vector, without: common)
        var best: [(score: Float, visit: Visit)] = []
        db.each("SELECT url,vector FROM meanings WHERE model=?1", .whole(meaning.model)) { row in
            let score = ask.likeness(to: row.bytes(1), without: common)
            guard score >= meaning.least, best.count < limit || score > best.last!.score else { return }
            // The page itself is looked up only for the few that come close.
            guard let visit = db.first("SELECT \(Visit.columns) FROM pages p WHERE p.url=?1", .text(row.text(0)), read: { Visit($0) }), visit.last >= since,
                visit.last < until
            else { return }
            best.insert((score, visit), at: best.firstIndex { $0.score < score } ?? best.count)
            if best.count > limit { best.removeLast() }
        }
        return best.map(\.visit)
    }

    /// Finds pages both by words and by meaning. A page that does well in both comes first.
    package func recall(_ words: [String], _ meaning: Meaning?, since: Date = .distantPast, until: Date = .distantFuture, limit: Int = 12) -> [Visit] {
        let byWords = words.isEmpty && meaning != nil ? [] : find(anyOf: words, since: since, until: until, limit: limit * 2)
        let byMeaning = meaning.map { near($0, since: since, until: until, limit: limit * 2) } ?? []
        var found: [String: (score: Double, visit: Visit)] = [:]
        for list in [byWords, byMeaning] {
            for (n, visit) in list.enumerated() { found[visit.url, default: (0, visit)].score += 1 / Double(n + 10) }
        }
        return found.values.sorted { ($0.score, $0.visit.last) > ($1.score, $1.visit.last) }.prefix(limit).map(\.visit)
    }
}

/// A direction in quarters, less what all pages have in common. Whole numbers let the compiler use the processor's wide
/// registers, and quarters are exact enough while no sum over 512 of them can overflow.
private struct Direction {
    private let quarters: [Int16]

    init(_ vector: [Int8], without common: Direction) { quarters = zip(vector, common.quarters).map { Int16($0) * 4 - $1 } }

    /// The average of `count` vectors, given their sums.
    init(sums: [Int32], over count: Int32) { quarters = sums.map { Int16($0 * 4 / count) } }

    /// The cosine between this direction and a page's.
    func likeness(to page: UnsafeRawBufferPointer, without common: Direction) -> Float {
        guard page.count == quarters.count else { return 0 }
        var dot: Int32 = 0, own: Int32 = 0, other: Int32 = 0
        let page = page.assumingMemoryBound(to: Int8.self)
        quarters.withUnsafeBufferPointer { ask in
            common.quarters.withUnsafeBufferPointer { common in
                for n in ask.indices {
                    let a = Int32(ask[n]), v = Int32(page[n]) &* 4 &- Int32(common[n])
                    dot &+= a &* v
                    own &+= a &* a
                    other &+= v &* v
                }
            }
        }
        return Float(dot) / max((Float(own) * Float(other)).squareRoot(), 1)
    }
}
