import AppKit
import TernCore

extension SelfTest {
    /// One step of an update, for `swift run dev rehearse`: looks for one, writes down what came of it and, if told to, changes over.
    func update() async {
        let world = ProcessInfo.processInfo.environment
        guard let report = world["TERN_REPORT"] else { exit(1) }
        func note(_ s: String) { try? s.write(toFile: report, atomically: true, encoding: .utf8) }
        if world["TERN_FROM"] != Updates.version {
            note("running \(Updates.version) in \(Bundle.main.bundleURL.resolvingSymlinksInPath().path)")
            exit(0)
        }
        do {
            guard try await Updates.shared.check(), case .ready(let r) = Updates.shared.stage else {
                note("up to date")
                exit(0)
            }
            note("ready \(r.version): \(r.notes)")
            if world["TERN_RESTART"] != nil { Updates.shared.restart() } else { exit(0) }
        } catch {
            note(error.localizedDescription)
            exit(0)
        }
    }
}
