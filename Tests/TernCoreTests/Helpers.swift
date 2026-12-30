import Foundation
import TernCore

/// A folder of its own for one test, removed afterwards.
final class TemporaryFolder {
    let url = FileManager.default.temporaryDirectory.appending(path: "tern test #\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    func file(_ name: String) -> URL { url.appending(path: name) }
    func size(of name: String) -> Int { (try? file(name).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
}

/// A browser with a number of tabs, each opened after the one before.
struct Sample {
    var state = BrowserState()
    let space: String
    var tabs: [String] = []

    init(tabs count: Int = 0) {
        space = state.current
        for n in 0..<count { tabs.append(state.openTab("https://site\(n).com/", title: "Site \(n)", in: space, select: true)!) }
    }

    var today: [String] { state.space(space)!.today }
    var selected: String? { state.space(space)!.selected }
}

extension Date {
    /// Seconds since 1970, as short numbers read better in tests.
    static func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }
}

/// The `dev` tool, which also answers to Tern's own commands and can be a small MCP server.
let tool: URL = {
    final class Here {}
    return Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appending(path: "dev")
}()
