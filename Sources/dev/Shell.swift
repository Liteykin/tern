import Foundation
import TernCore

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// Running other programs.
enum Shell {
    private static let env = URL(filePath: "/usr/bin/env")

    /// Runs a command and shows what it says. Anything but success is an error.
    static func run(_ command: [String], environment: [String: String] = [:]) async throws {
        let process = Process(), (ends, ended) = AsyncStream.makeStream(of: Int32.self)
        process.executableURL = env
        process.arguments = command
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.terminationHandler = { ended.yield($0.terminationStatus) }
        try process.run()
        guard await ends.first(where: { _ in true }) == 0 else { throw Failure("\(command[0]) failed.") }
    }

    /// Runs a command and returns what it says.
    @discardableResult static func text(_ command: [String], environment: [String: String] = [:]) async throws -> String {
        let (code, output, errors) = try await Child.run(env, command, environment: environment)
        guard code == 0 else { throw Failure("\(command[0]) failed: \((errors.isEmpty ? output : errors).trimmingCharacters(in: .whitespacesAndNewlines))") }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A folder that goes away with its owner.
final class Scratch: Sendable {
    let folder: URL

    init(_ name: String) throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "tern-\(name)-\(getpid())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    func callAsFunction(_ path: String) -> URL { folder.appending(path: path) }
}

/// The data folder of a copy of Tern that only exists for a test.
struct TrialProfile {
    let app: String
    let name: String

    init(_ name: String, of app: String) {
        self.app = app
        self.name = "Tern-Trial-\(name)"
    }

    /// Removes what the copy left in the user's Library.
    func forget() async {
        let library = URL.libraryDirectory, domain = "\(app).\(name)", files = FileManager.default,
            folder = library.appending(path: "Application Support/\(name)")
        // Cookies and caches of websites are kept by WebKit, in folders named after the IDs that the copy wrote down.
        let stores = ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap {
            $0.hasPrefix("store-") ? UUID(uuidString: String($0.dropFirst(6))) : nil
        }
        for id in stores {
            for place in ["WebKit", "Caches"] {
                try? files.removeItem(at: library.appending(path: "\(place)/\(app)/WebsiteDataStore/\(id.uuidString.lowercased())"))
            }
        }
        try? files.removeItem(at: folder)
        _ = try? await Shell.text(["defaults", "delete", domain])
        try? files.removeItem(at: library.appending(path: "Preferences/\(domain).plist"))
    }
}
