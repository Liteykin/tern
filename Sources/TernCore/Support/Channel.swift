import Foundation
import os

/// A pipe, socket or file that is read and written without holding up a thread.
package final class Channel: Sendable {
    private struct Inbox {
        var held = Data()
        var isListening = false
        var hasEnded = false
        var waiting: CheckedContinuation<Data?, Never>?
    }
    private let io: DispatchIO
    private let queue = DispatchQueue(label: "Tern.Channel")
    private let inbox = OSAllocatedUnfairLock(initialState: Inbox())

    /// Takes over the file and closes it at the end.
    package init(file: Int32) {
        // Writing to someone who has gone must fail, not end this program.
        _ = fcntl(file, F_SETNOSIGPIPE, 1)
        io = DispatchIO(type: .stream, fileDescriptor: file, queue: queue) { _ in Darwin.close(file) }
        io.setLimit(lowWater: 1)
    }

    /// Leaves the handle as it is and works on a copy.
    package convenience init(_ handle: FileHandle) { self.init(file: dup(handle.fileDescriptor)) }

    deinit { io.close(flags: .stop) }

    /// What has arrived since the last time, as soon as there is something, or `nil` at the end. One reader at a time.
    fileprivate func piece() async -> Data? {
        await withCheckedContinuation { next in
            let isFirst = inbox.withLock { inbox in
                if !inbox.held.isEmpty {
                    next.resume(returning: inbox.held)
                    inbox.held = Data()
                } else if inbox.hasEnded {
                    next.resume(returning: nil)
                } else {
                    inbox.waiting = next
                }
                defer { inbox.isListening = true }
                return !inbox.isListening
            }
            if isFirst { listen() }
        }
    }

    private func listen() {
        io.read(offset: 0, length: .max, queue: queue) { [inbox] done, data, _ in
            inbox.withLock { inbox in
                if let data { inbox.held.append(contentsOf: data) }
                inbox.hasEnded = done
                guard let waiting = inbox.waiting, done || !inbox.held.isEmpty else { return }
                waiting.resume(returning: inbox.held.isEmpty ? nil : inbox.held)
                inbox.held = Data()
                inbox.waiting = nil
            }
        }
    }

    /// Returns once everything is on its way. False means that nobody takes it any more.
    @discardableResult package func write(_ data: Data) async -> Bool {
        await withCheckedContinuation { sent in
            io.write(offset: 0, data: data.withUnsafeBytes { DispatchData(bytes: $0) }, queue: queue) { done, _, error in
                if done { sent.resume(returning: error == 0) }
            }
        }
    }

    package func close() { io.close(flags: .stop) }
}

/// Reads lines and blocks from a channel, whatever the pieces they come in.
package struct Reader {
    private let channel: Channel
    private var held = Data()

    package init(_ channel: Channel) { self.channel = channel }

    /// The next line without its end, or `nil` when there are no more or it is too long. Only a line feed ends one:
    /// JSON may hold the other signs that Unicode counts as line ends.
    package mutating func line(atMost limit: Int = .max) async -> Data? {
        var searched = held.startIndex
        while true {
            if let end = held[searched...].firstIndex(of: 10) {
                defer { held = held[(end + 1)...] }
                return held[..<end]
            }
            guard held.count <= limit else { return nil }
            searched = held.endIndex
            guard let piece = await channel.piece() else {
                defer { held = Data() }
                return held.isEmpty ? nil : held
            }
            held.append(piece)
        }
    }

    package mutating func block(_ count: Int) async -> Data? {
        while held.count < count {
            guard let piece = await channel.piece() else { return nil }
            held.append(piece)
        }
        defer { held = held.dropFirst(count) }
        return held.prefix(count)
    }

    package mutating func rest() async -> Data {
        while let piece = await channel.piece() { held.append(piece) }
        defer { held = Data() }
        return held
    }
}
