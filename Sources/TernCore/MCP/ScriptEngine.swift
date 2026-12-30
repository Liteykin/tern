import Foundation
import JavaScriptCore

/// Runs an LLM's script in macOS's own JavaScript engine. A bare context has no network, files or modules, so `tern` is the only way out of it.
final class ScriptEngine {
    typealias Ask = @Sendable (_ function: String, _ arguments: JSON) async throws -> JSON
    struct Outcome: Sendable {
        var text: String
        var failed: Bool
    }

    /// The longest a script may take, waiting included.
    private static let longest = Duration.seconds(300)
    private static let mostAtOnce = 32
    private static let mostCharacters = 60_000

    private enum Event: Sendable {
        case answered(Int, Result<JSON, any Error>)
        case late
    }

    private let context = JSContext()!
    private let ask: Ask
    /// Where answers to calls arrive, each with the number of its call.
    private let (events, news) = AsyncStream.makeStream(of: Event.self)
    private var pending = 0
    private var log = ""
    private var done: Outcome?

    init(ask: @escaping Ask) { self.ask = ask }

    /// Runs a script to its end and says what to show for it.
    func run(_ code: String) async -> Outcome {
        let end = Task { [news] in
            try await Task.sleep(for: Self.longest)
            news.yield(.late)
        }
        defer { end.cancel() }
        let problem = await problem(with: code)
        let outcome = done ?? Outcome(text: problem ?? "", failed: true)
        let parts = [log.trimmingCharacters(in: .newlines), outcome.text].filter { !$0.isEmpty }
        return Outcome(text: parts.isEmpty ? "Done. The script returned nothing." : Self.cut(parts.joined(separator: "\n")), failed: outcome.failed)
    }

    /// Returns once the script is done, or with the reason why it never will be.
    private func problem(with code: String) async -> String? {
        var thrown: String?
        context.exceptionHandler = { _, error in thrown = error?.toString() ?? "The script failed." }
        let call: @convention(block) (Int, String, String) -> Void = { [unowned self] in start($0, $1, $2) }
        let print: @convention(block) (String) -> Void = { [unowned self] in if log.utf8.count < 2 * Self.mostCharacters { log += $0 + "\n" } }
        let finish: @convention(block) (Bool, String) -> Void = { [unowned self] in done = Outcome(text: $1, failed: !$0) }
        let names = BrowserFunction.all.map(\.name)
        let answer = context.evaluateScript(Self.prelude)?.call(withArguments: [names, call, print, finish].map { $0 as Any })
        context.objectForKeyedSubscript("run")?.call(withArguments: [code])

        var events = events.makeAsyncIterator()
        while thrown == nil, done == nil {
            guard pending > 0 else { return "The script is waiting for something that will never happen." }
            guard case .answered(let id, let result) = await events.next() else {
                return "The script took more than \(Self.longest.components.seconds / 60) minutes, so it was ended."
            }
            pending -= 1
            switch result {
            case .success(let value): _ = answer?.call(withArguments: [id, true, value.description])
            case .failure(let error): _ = answer?.call(withArguments: [id, false, JSON.string("\(error)").description])
            }
        }
        return thrown
    }

    private func start(_ id: Int, _ name: String, _ body: String) {
        pending += 1
        let isBusy = pending > Self.mostAtOnce && name != "sleep"
        Task { [ask, news] in
            do {
                let arguments = (try? JSON(parsing: body)) ?? [:]
                if isBusy { throw BrowserFunction.Mistake(description: "More than \(Self.mostAtOnce) calls at once. Wait for some first.") }
                if name == "sleep" { try await Task.sleep(for: min(Self.longest, .milliseconds(arguments.ms.double ?? 0))) }
                news.yield(.answered(id, .success(name == "sleep" ? .null : try await ask(name, arguments))))
            } catch { news.yield(.answered(id, .failure(error))) }
        }
    }

    private static func cut(_ text: String) -> String {
        guard let end = text.index(text.startIndex, offsetBy: mostCharacters, limitedBy: text.endIndex), end < text.endIndex else { return text }
        return text[..<end] + "\n[Cut off after \(mostCharacters) characters. Return less.]"
    }

    /// Sets up what scripts find around them, and returns the function that takes answers.
    private static let prelude = #"""
        (function (names, call, log, done) {
          const waiting = new Map(), stringify = JSON.stringify; let n = 0;
          const ask = (name, args) => new Promise((ok, no) => { waiting.set(++n, { ok, no }); call(n, name, stringify(args ?? {}) ?? '{}'); });
          const show = v => typeof v === 'string' ? v : v instanceof Error ? `${v.name}: ${v.message}` : stringify(v) ?? String(v);
          const sleep = ms => ask('sleep', { ms: Math.max(0, +ms || 0) });
          const print = (...a) => log(a.map(show).join(' '));
          const tern = Object.freeze(Object.fromEntries(names.map(f => [f, a => ask(f, a)])));
          Object.assign(globalThis, { tern, sleep, console: { log: print, info: print, warn: print, error: print }, setTimeout: (f, ms, ...a) => { sleep(ms).then(() => f(...a)); } });
          const Body = (async () => {}).constructor;
          globalThis.run = code => {
            delete globalThis.run;
            // A lone expression or a whole function works too, with or without a return.
            let f; try { const one = new Body(`return (${code.trim().replace(/;+$/, '')}\n)`); f = async () => { const v = await one(); return typeof v === 'function' ? v() : v; }; } catch { f = new Body(code); }
            f().then(v => done(true, v === undefined ? '' : show(v)), e => done(false, show(e)));
          };
          return (id, ok, json) => { const w = waiting.get(id); waiting.delete(id); const v = JSON.parse(json); ok ? w.ok(v ?? undefined) : w.no(new Error(v)); };
        })
        """#
}
