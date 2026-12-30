import Foundation

/// A program started by this one.
package final class Child: Sendable {
    package let input: Channel
    package let output: Channel
    package let errors: Channel?
    private let process = Process()
    private let end: Task<Int32, Never>

    package init(_ program: URL, _ arguments: [String] = [], in folder: URL? = nil, environment: [String: String] = [:], hearsErrors: Bool = true) throws {
        let input = Pipe(), output = Pipe(), errors = Pipe(), (ends, ended) = AsyncStream.makeStream(of: Int32.self)
        process.executableURL = program
        process.arguments = arguments
        process.currentDirectoryURL = folder
        if !environment.isEmpty { process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 } }
        process.standardInput = input
        process.standardOutput = output
        if hearsErrors { process.standardError = errors }
        process.terminationHandler = { ended.yield($0.terminationStatus) }
        try process.run()
        self.input = Channel(input.fileHandleForWriting)
        self.output = Channel(output.fileHandleForReading)
        self.errors = hearsErrors ? Channel(errors.fileHandleForReading) : nil
        // Only the copies the channels hold may stay, or the program would never see the end of its input.
        for handle in [input.fileHandleForWriting, output.fileHandleForReading, errors.fileHandleForReading] { try? handle.close() }
        end = Task { await ends.first { _ in true } ?? -1 }
    }

    package var id: Int32 { process.processIdentifier }
    package var isRunning: Bool { process.isRunning }

    /// Waits for the program to end and gives its exit code.
    @discardableResult package func wait() async -> Int32 { await end.value }

    /// Asks the program to end.
    package func stop() { if process.isRunning { process.terminate() } }
    /// Ends it without asking.
    package func kill() { if process.isRunning { Darwin.kill(id, SIGKILL) } }

    /// Runs a program to its end and collects what it says.
    package static func run(
        _ program: URL, _ arguments: [String], in folder: URL? = nil, environment: [String: String] = [:], input: Data = Data()
    ) async throws -> (code: Int32, output: String, errors: String) {
        let child = try Child(program, arguments, in: folder, environment: environment)
        if !input.isEmpty { await child.input.write(input) }
        child.input.close()
        async let output = child.output.all()
        async let errors = child.errors?.all() ?? Data()
        return await (child.wait(), String(decoding: output, as: UTF8.self), String(decoding: errors, as: UTF8.self))
    }
}

extension Channel {
    fileprivate func all() async -> Data {
        var reader = Reader(self)
        return await reader.rest()
    }
}
