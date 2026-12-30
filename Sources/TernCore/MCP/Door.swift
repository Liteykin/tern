import Foundation

/// The private door between `Tern mcp` and the running browser: a socket in Tern's own folder that only this user can
/// open. Each connection carries one request and its answer. The door is open for as long as this object is kept.
package final class Door: Sendable {
    package struct Request: Sendable {
        package let function: BrowserFunction
        package let arguments: JSON
        /// What the app that asks calls itself.
        package let client: String

        /// Everything is checked here, inside the browser, because any program of this user can knock and not only `Tern mcp`.
        package init(_ line: Data) throws(BrowserFunction.Mistake) {
            guard let message = try? JSON(parsing: line) else { throw .init(description: "Not understood.") }
            guard let function = BrowserFunction.named(message.name.string) else { throw .init(description: "This version of Tern has no such function.") }
            try function.check(message.args)
            self.function = function
            arguments = message.args
            client = ServerSession.tidied(message.client) ?? "An unnamed app"
        }
    }

    private static let longest = 8 << 20
    private let listening: Task<Void, Never>

    /// An error that `answer` throws is passed on in its own words.
    package init(at path: String, answer: @escaping @Sendable (Request) async throws -> JSON) throws {
        let visitors = try Socket.listen(at: .file(path)).visitors
        listening = Task {
            await withDiscardingTaskGroup { group in
                for await visitor in visitors { group.addTask { await Self.serve(visitor, answer) } }
            }
        }
    }

    deinit { listening.cancel() }

    private static func serve(_ visitor: Channel, _ answer: @Sendable (Request) async throws -> JSON) async {
        await withTaskCancellationHandler {
            // Someone who says nothing is not waited for.
            let impatience = Task {
                try await Task.sleep(for: .seconds(5))
                visitor.close()
            }
            var reader = Reader(visitor)
            let line = await reader.line(atMost: longest)
            impatience.cancel()
            guard let line else { return }
            var reply: JSON
            do { reply = ["value": try await answer(Request(line))] } catch {
                reply = ["error": .string((error as? any LocalizedError)?.errorDescription ?? "\(error)")]
            }
            await visitor.write(reply.line)
        } onCancel: {
            visitor.close()
        }
    }
}
