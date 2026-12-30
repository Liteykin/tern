import Foundation

/// An app on this Mac that some extensions may talk to, as password managers do. Browsers find them through small files
/// that say where the program is and which extensions it wants to hear from. Nobody else gets through.
package struct NativeHost: Sendable {
    package let name: String
    package let program: URL
    private let arguments: [String]

    package enum Refusal: LocalizedError {
        case missing, forbidden
        package var errorDescription: String? {
            switch self {
            case .missing: "Specified native messaging host not found."
            case .forbidden: "Access to the specified native messaging host is forbidden."
            }
        }
    }

    /// Where the browsers people have keep these files. Apps rarely know Tern, but they do know those.
    package static let folders: [URL] = {
        let browsers = [
            "Tern", "Google/Chrome", "Arc/User Data", "Chromium", "BraveSoftware/Brave-Browser", "Microsoft Edge", "Vivaldi", "Mozilla", "Dia/User Data",
        ]
        let everyone = ["/Library/Google/Chrome", "/Library/Application Support/Chromium", "/Library/Microsoft/Edge", "/Library/Application Support/Mozilla"]
        return (browsers.map { URL.applicationSupportDirectory.appending(path: $0) } + everyone.map { URL(filePath: $0) }).map {
            $0.appending(path: "NativeMessagingHosts")
        }
    }()

    /// Finds the program, if it wants to hear from this extension.
    package init(_ name: String, for id: String, firefoxID: String?, in folders: [URL] = folders) throws {
        guard name.wholeMatch(of: /[A-Za-z0-9_]+(\.[A-Za-z0-9_-]+)*/) != nil else { throw Refusal.missing }
        var isKnown = false
        for folder in folders {
            let file = folder.appending(path: name + ".json")
            guard let about = try? ExtensionManifest.read(file), about.name.string == name, about.type.string ?? "stdio" == "stdio",
                let path = about.path.string, path.hasPrefix("/")
            else { continue }
            isKnown = true
            let origin = "chrome-extension://\(id)/"
            let isInvited = about.allowed_origins.array?.contains(.string(origin)) == true
            let isInvitedByFirefox = firefoxID.map { about.allowed_extensions.array?.contains(.string($0)) == true } ?? false
            guard isInvited || isInvitedByFirefox else { continue }
            guard FileManager.default.isExecutableFile(atPath: path) else { continue }
            self.name = name
            program = URL(filePath: path)
            arguments = isInvited ? [origin] : [file.path, firefoxID ?? ""]
            return
        }
        throw isKnown ? Refusal.forbidden : Refusal.missing
    }

    package func start() throws -> Talk { Talk(try Child(program, arguments, in: program.deletingLastPathComponent(), hearsErrors: false)) }

    /// Says one thing, waits for the answer and lets the program go again.
    package func ask(_ message: JSON) async throws -> JSON {
        let talk = try start()
        defer { talk.end() }
        // Both at once, because a program may begin to answer before it has heard everything.
        async let first = talk.answers.first { _ in true }
        await talk.say(message)
        guard let answer = await first else { throw Gone() }
        return answer
    }
    private struct Gone: LocalizedError { let errorDescription: String? = "Native host has exited." }

    /// A conversation with the program. Each message is JSON behind four bytes that give its length.
    package final class Talk: Sendable {
        private let child: Child
        fileprivate init(_ child: Child) { self.child = child }

        package func say(_ message: JSON) async {
            let body = message.encoded
            await child.input.write(withUnsafeBytes(of: UInt32(body.count).littleEndian) { Data($0) } + body)
        }
        package var answers: AsyncStream<JSON> {
            AsyncStream { said in
                let reading = Task { [child] in
                    var reader = Reader(child.output)
                    while let size = await reader.block(4) {
                        let count = Data(size).reversed().reduce(0) { $0 << 8 | Int($1) }
                        guard count <= 64 << 20, let body = await reader.block(count), let message = try? JSON(parsing: Data(body)) else { break }
                        said.yield(message)
                    }
                    said.finish()
                }
                said.onTermination = { _ in reading.cancel() }
            }
        }
        /// Closing its input is how a browser tells the program to go. One that stays is ended.
        package func end() {
            child.input.close()
            Task { [child] in
                try? await Task.sleep(for: .seconds(3))
                child.stop()
            }
        }
    }
}
