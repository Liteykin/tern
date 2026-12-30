import NaturalLanguage
import SwiftUI
import Translation
import WebKit

/// Which page to translate, and from what.
struct Translation: Equatable {
    let tab: String
    let from: Locale.Language
    let to: Locale.Language
    let id = UUID()
}

enum Languages {
    /// The language a text is mostly in.
    static func main(of text: String) -> String? {
        let guess = NLLanguageRecognizer()
        guess.processString(text)
        return guess.dominantLanguage?.rawValue
    }
}

extension WindowModel {
    /// Translates the page in place with the languages kept on this Mac, or shows the original again.
    func translatePage() {
        guard #available(macOS 15, *) else { return say("This needs macOS 15 or later") }
        guard let page, !page.isNote else { return }
        Task {
            if await Translator.restore(page.web) { return say("Showing the original") }
            let text = await page.web.words
            let guess = NLLanguageRecognizer()
            guess.processString(String(text.prefix(4000)))
            guard let from = guess.dominantLanguage, text.count > 1 else { return say("There is no text to translate") }
            let source = Locale.Language(identifier: from.rawValue), target = Locale.Language(identifier: Locale.preferredLanguages.first ?? "en")
            if source.languageCode == target.languageCode { return say("This page is already in \(Translator.name(target))") }
            translation = Translation(tab: page.id, from: source, to: target)
        }
    }
}

/// Swaps the words of a page and keeps the page itself as it is: its layout, links and forms go on working.
@available(macOS 15, *)
struct TranslatorView: View {
    let win: WindowModel
    @State private var job: TranslationSession.Configuration?
    var body: some View {
        Color.clear.frame(width: 1, height: 1).allowsHitTesting(false).accessibilityHidden(true)
            .translationTask(job) { session in await run(session) }
            .onChange(of: win.translation, initial: true) {
                guard let t = win.translation else { return }
                if job?.source == t.from, job?.target == t.to { job?.invalidate() } else { job = .init(source: t.from, target: t.to) }
            }
    }
    private func run(_ session: TranslationSession) async {
        guard let t = win.translation, let web = win.page?.web, win.page?.id == t.tab else { return }
        win.say("Translating from \(Translator.name(t.from))…", for: 60)
        do {
            win.say(try await Translator.translate(web, with: session) ? "Translated from \(Translator.name(t.from))" : "There is no text to translate")
        } catch {
            win.say("macOS could not translate this page")
        }
        if win.translation?.id == t.id { win.translation = nil }
    }
}

enum Translator {
    static func name(_ l: Locale.Language) -> String { Locale.current.localizedString(forLanguageCode: l.languageCode?.identifier ?? "") ?? "another language" }

    /// Pieces of text in the order they are read, those on screen first. Their old words are kept for going back.
    private static let gather = """
        const skip = 'script,style,noscript,textarea,code,pre,[translate=no],.notranslate,[contenteditable=""],[contenteditable=true]', found = [];
        const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        for (let n; found.length < 6000 && (n = walk.nextNode());) if (/\\p{L}{2}|[\\u3040-\\u9fff\\uac00-\\ud7af]/u.test(n.data) && !n.parentElement.closest(skip)) found.push({ n, was: n.data });
        globalThis.ternWords = found;
        const seen = e => { const r = e.n.parentElement.getBoundingClientRect(); return r.bottom > 0 && r.top < innerHeight; };
        const near = found.map((e, i) => [seen(e) ? 0 : 1, i]).sort((a, b) => a[0] - b[0] || a[1] - b[1]);
        return near.map(([, i]) => [i, found[i].was.trim()]);
        """
    private static let put = """
        for (const [i, text] of words) { const e = globalThis.ternWords?.[i]; if (e && e.n.data === e.was) { e.n.data = e.was.replace(e.was.trim(), () => text); } }
        """

    /// True when the page was translated and now shows its own words again.
    static func restore(_ web: WKWebView) async -> Bool {
        (try? await web.callAsyncJavaScript(
            "if (!globalThis.ternWords) return false; for (const e of ternWords) e.n.data = e.was; delete globalThis.ternWords; return true", arguments: [:],
            in: nil, contentWorld: .defaultClient) as? Bool) ?? false
    }

    @available(macOS 15, *)
    static func translate(_ web: WKWebView, with session: TranslationSession) async throws -> Bool {
        guard let found = try await web.callAsyncJavaScript(gather, arguments: [:], in: nil, contentWorld: .defaultClient) as? [[Any]], !found.isEmpty else {
            return false
        }
        let asks = found.compactMap { f in (f[1] as? String).map { TranslationSession.Request(sourceText: $0, clientIdentifier: "\(f[0])") } }
        var done: [[Any]] = []
        func show() async throws {
            _ = try await web.callAsyncJavaScript(put, arguments: ["words": done], in: nil, contentWorld: .defaultClient)
            done = []
        }
        for try await r in session.translate(batch: asks) {
            guard let i = r.clientIdentifier.flatMap(Int.init) else { continue }
            done.append([i, r.targetText])
            if done.count >= 40 { try await show() }
        }
        try await show()
        return true
    }
}
