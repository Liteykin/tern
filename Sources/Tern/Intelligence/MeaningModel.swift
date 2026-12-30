import NaturalLanguage
import TernCore

/// Turns text into a direction: numbers that point the same way for texts about the same thing. Apple's language
/// model does it on this Mac, on any version of macOS that runs Tern. The history keeps and compares the results.
actor MeaningModel {
    static let shared = MeaningModel()
    private var models: [String: NLContextualEmbedding] = [:]
    private var rest: Task<Void, Never>?
    /// The model reads this many letters at a time.
    private static let piece = 900

    /// What a page is about. Its title counts for a third.
    func meaning(ofPage title: String, text: String) -> Meaning? {
        let parts = Self.pieces(text).prefix(3)
        guard let whole = parts.isEmpty ? title : parts.first, let model = model(for: title + " " + whole) else { return nil }
        var sum = [Double](repeating: 0, count: model.dimension)
        for (t, weight) in [(title, parts.isEmpty ? 1 : 0.35)] + parts.map({ ($0, 0.65 / Double(parts.count)) }) {
            if let v = direction(t, model) { for i in sum.indices { sum[i] += v[i] * weight } }
        }
        return packed(sum, model)
    }
    func meaning(of question: String) -> Meaning? { meaning(ofPage: question, text: "") }

    private func model(for text: String) -> NLContextualEmbedding? {
        let guess = NLLanguageRecognizer()
        guess.processString(String(text.prefix(600)))
        guard let language = guess.dominantLanguage, let m = NLContextualEmbedding(language: language) else { return nil }
        if let known = models[m.modelIdentifier] { return sleepLater(known) }
        // macOS brings a model it does not have by itself. Until then such pages are found by their words.
        guard m.hasAvailableAssets else {
            m.requestAssets { _, _ in }
            return nil
        }
        guard (try? m.load()) != nil else { return nil }
        models[m.modelIdentifier] = m
        return sleepLater(m)
    }
    /// The model leaves memory once it has not been needed for a while.
    private func sleepLater(_ m: NLContextualEmbedding) -> NLContextualEmbedding {
        rest?.cancel()
        rest = Task {
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            for model in models.values { model.unload() }
            models = [:]
        }
        return m
    }

    private func direction(_ text: String, _ m: NLContextualEmbedding) -> [Double]? {
        guard !text.isEmpty, let r = try? m.embeddingResult(for: text, language: nil) else { return nil }
        var sum = [Double](repeating: 0, count: m.dimension)
        r.enumerateTokenVectors(in: text.startIndex..<text.endIndex) { v, _ in
            let size = Self.size(v)
            for i in sum.indices { sum[i] += v[i] / size }
            return true
        }
        let size = Self.size(sum)
        return sum.map { $0 / size }
    }
    private static func size(_ v: [Double]) -> Double { max(v.reduce(0) { $0 + $1 * $1 }.squareRoot(), 1e-9) }

    /// One byte a number is as good as eight for this, and takes an eighth of the room.
    private func packed(_ v: [Double], _ m: NLContextualEmbedding) -> Meaning {
        let size = Self.size(v)
        // Which model it was, so that only like is compared with like, also after macOS brings a new one.
        let name = m.modelIdentifier.utf8.reduce(5381) { ($0 &* 33 &+ Int($1)) & 0xFFFF_FFFF_FFFF }
        return Meaning(model: name, vector: v.map { Int8(max(-127, min(127, ($0 / size * 500).rounded()))) })
    }

    static func pieces(_ text: String) -> [String] {
        var parts: [String] = []
        for line in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) where line.count > 1 {
            if let last = parts.last, last.count + line.count < piece {
                parts[parts.count - 1] = last + " " + line
            } else {
                parts.append(String(line.prefix(piece)))
            }
            if parts.count > 3 { break }
        }
        return parts
    }
}
