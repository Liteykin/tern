import Foundation
import TernCore

/// Just enough of HTTP to serve test pages from this Mac. It answers for as long as it is kept.
package final class WebServer: Sendable {
    package struct Request: Sendable {
        package var method: String
        package var path: String
        package var query: String
        /// By name in small letters.
        package var headers: [String: String]
        package var body: Data
    }

    package struct Response: Sendable {
        package var status = 200
        package var type = "text/plain"
        package var headers: [String: String] = [:]
        package var body = Data()
        /// Sends the body in pieces of this size, with a pause after each.
        package var pace: (bytes: Int, pause: Duration)?
        /// Leaves the connection open after the body, as servers do that have more to tell.
        package var staysOpen = false

        package init(status: Int = 200, _ type: String = "text/plain", _ body: Data = Data(), headers: [String: String] = [:]) {
            (self.status, self.type, self.body, self.headers) = (status, type, body, headers)
        }
        package init(_ type: String, _ body: String, headers: [String: String] = [:]) { self.init(type, Data(body.utf8), headers: headers) }
        package static func status(_ code: Int) -> Response { Response(status: code) }
    }

    package let port: UInt16
    private let work: Task<Void, Never>

    /// Without a port macOS picks a free one.
    package init(port: UInt16 = 0, answer: @escaping @Sendable (Request) async -> Response) throws {
        let listener = try Socket.listen(at: .port(port))
        self.port = listener.port
        work = Task {
            await withDiscardingTaskGroup { group in
                for await visitor in listener.visitors { group.addTask { await Self.serve(visitor, answer) } }
            }
        }
    }

    deinit { work.cancel() }

    private static func serve(_ visitor: Channel, _ answer: @Sendable (Request) async -> Response) async {
        var reader = Reader(visitor)
        guard let request = await Request(from: &reader) else { return }
        let response = await answer(request)
        var head = "HTTP/1.1 \(response.status) -\r\nContent-Type: \(response.type)\r\nConnection: close\r\n"
        if !response.staysOpen { head += "Content-Length: \(response.body.count)\r\n" }
        for (name, value) in response.headers { head += "\(name): \(value)\r\n" }
        guard await visitor.write(Data("\(head)\r\n".utf8)), request.method != "HEAD" else { return }
        guard let pace = response.pace else {
            await visitor.write(response.body)
            return
        }
        // A page that was left early closes its connection, which is no fault.
        for start in stride(from: 0, to: response.body.count, by: pace.bytes) {
            guard await visitor.write(response.body.dropFirst(start).prefix(pace.bytes)), (try? await Task.sleep(for: pace.pause)) != nil else { return }
        }
        if response.staysOpen { try? await Task.sleep(for: .seconds(60)) }
    }
}

extension WebServer.Request {
    fileprivate init?(from reader: inout Reader) async {
        func next(_ reader: inout Reader) async -> String? {
            await reader.line(atMost: 1 << 16).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        guard let first = await next(&reader)?.split(separator: " "), first.count > 1 else { return nil }
        let target = first[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var headers: [String: String] = [:]
        while let line = await next(&reader), let colon = line.firstIndex(of: ":") {
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let body = await reader.block(headers["content-length"].flatMap { Int($0) } ?? 0) ?? Data()
        self.init(method: String(first[0]), path: String(target[0]), query: target.count > 1 ? String(target[1]) : "", headers: headers, body: body)
    }

    package func header(_ name: String) -> String { headers[name.lowercased()] ?? "" }
}
