import Foundation

/// The file that holds the state, in the user's Library.
package final class Store: Sendable {
    package let folder: URL
    /// One write at a time, and in order.
    private let queue = DispatchQueue(label: "Tern.Store", qos: .utility)

    package init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var file: URL { folder.appending(path: "state.json") }
    private var previous: URL { folder.appending(path: "state.previous.json") }

    /// What was saved last, or the save before it if that cannot be read. A damaged file is kept beside it, never overwritten.
    package func load() -> BrowserState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        for file in [file, previous] {
            guard let data = try? Data(contentsOf: file) else { continue }
            if let state = try? decoder.decode(BrowserState.self, from: data) { return state }
            try? FileManager.default.copyItem(at: file, to: file.appendingPathExtension("damaged-\(Int(Date.now.timeIntervalSince1970))"))
        }
        return BrowserState()
    }

    /// Writes to a file of its own and puts that in place, so a crash cannot leave half a file. The previous save
    /// stays as a fallback, which is why this skips a slow disk sync.
    package func save(_ state: BrowserState) throws {
        try queue.sync { try write(state) }
    }

    /// The same without holding up the caller.
    package func saveSoon(_ state: BrowserState, failed: @escaping @Sendable (any Error) -> Void) {
        queue.async { [self] in
            do { try write(state) } catch { failed(error) }
        }
    }

    private func write(_ state: BrowserState) throws {
        let encoder = JSONEncoder(), draft = folder.appending(path: "state.json.tmp"), files = FileManager.default
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = .withoutEscapingSlashes
        try encoder.encode(state).write(to: draft)
        if files.fileExists(atPath: file.path) {
            try? files.removeItem(at: previous)
            try? files.copyItem(at: file, to: previous)
        }
        guard rename(draft.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
