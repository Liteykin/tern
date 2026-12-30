import AppKit
import EventKit
import WebKit

struct Meeting: Equatable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var link: URL?
}

/// The next meeting, from the calendars set up on this Mac.
@MainActor @Observable final class Agenda {
    static let shared = Agenda()
    private(set) var next: Meeting?
    @ObservationIgnored private lazy var store = EKEventStore()
    @ObservationIgnored private var watcher: (any NSObjectProtocol)?
    @ObservationIgnored private var wake: Task<Void, Never>?

    /// Asks macOS for permission the first time.
    func start() async -> Bool {
        guard (try? await store.requestFullAccessToEvents()) == true else { return false }
        if watcher == nil {
            watcher = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
        return true
    }
    func stop() {
        if let watcher { NotificationCenter.default.removeObserver(watcher) }
        watcher = nil
        wake?.cancel()
        next = nil
    }

    private func refresh() {
        let now = Date(),
            events = store.events(
                matching: store.predicateForEvents(withStart: now.addingTimeInterval(-7200), end: now.addingTimeInterval(86400), calendars: nil))
        let all = events.filter { e in !e.isAllDay && e.status != .canceled && e.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined }.map
        {
            Meeting(
                id: $0.eventIdentifier ?? UUID().uuidString, title: $0.title ?? "Event", start: $0.startDate, end: $0.endDate,
                link: Self.link(in: [$0.url?.absoluteString, $0.location, $0.notes]))
        }
        let (now_, again) = Self.pick(all, at: now)
        if now_ != next { next = now_ }
        wake?.cancel()
        wake = again.map { at in
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(1, at.timeIntervalSinceNow)), tolerance: .seconds(5))
                if !Task.isCancelled { self?.refresh() }
            }
        }
    }

    /// Shown from ten minutes before a meeting until half an hour in. Also says when to look again.
    static func pick(_ all: [Meeting], at now: Date) -> (Meeting?, Date?) {
        func from(_ m: Meeting) -> Date { m.start.addingTimeInterval(-600) }
        func until(_ m: Meeting) -> Date { min(m.end, m.start.addingTimeInterval(1800)) }
        let on = all.filter { from($0) <= now && now < until($0) }.max { $0.start < $1.start }
        return (on, all.flatMap { [from($0), until($0)] }.filter { $0 > now }.min())
    }

    static func link(in texts: [String?]) -> URL? {
        // The site must be the address's own host, so a link that only mentions one is not offered.
        let calls =
            #"https://([A-Za-z0-9-]+\.)*(zoom\.us/(j|my|w)/|meet\.google\.com/|teams\.microsoft\.com/(l/meetup-join|meet)|teams\.live\.com/meet|webex\.com/|whereby\.com/|facetime\.apple\.com/join|slack\.com/huddle)[^\s<>"']*"#
        for t in texts { if let t, let r = t.range(of: calls, options: .regularExpression) { return URL(string: String(t[r])) } }
        return nil
    }
}
