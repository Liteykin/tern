import Foundation

/// What a running Tern costs, helpers included. Memory is the figure Activity Monitor shows.
enum Usage {
    private struct Row {
        var name: String
        var process: pid_t
        var memory = 0.0, processor = 0.0, wakeups = 0.0

        var text: String {
            String(
                format: "%@ %6d %8.1f MB %6.2f %% %7.1f wakeups/s", name.padding(toLength: 12, withPad: " ", startingAt: 0), process, memory, processor, wakeups
            )
        }
    }

    static func show(of app: pid_t, over seconds: Double) async throws {
        let before = Dictionary(uniqueKeysWithValues: family(of: app).map { ($0.process, numbers(of: $0.process)) })
        try await Task.sleep(for: .seconds(seconds))
        var base = mach_timebase_info()
        mach_timebase_info(&base)
        let tick = Double(base.numer) / Double(base.denom)

        var rows = family(of: app).compactMap { row -> Row? in
            guard let now = numbers(of: row.process) else { return nil }
            // One that has just started did all of its work in between.
            let then = before[row.process] ?? nil
            func grown(_ part: KeyPath<rusage_info_v4, UInt64>) -> Double { Double(now[keyPath: part]) - Double(then?[keyPath: part] ?? 0) }
            var row = row
            row.memory = Double(now.ri_phys_footprint) / 1e6
            row.processor = (grown(\.ri_user_time) + grown(\.ri_system_time)) * tick / 1e7 / seconds
            row.wakeups = (grown(\.ri_pkg_idle_wkups) + grown(\.ri_interrupt_wkups)) / seconds
            return row
        }
        guard !rows.isEmpty else { throw Failure("There is no process \(app), or it is not yours.") }
        rows.sort { $0.name == $1.name ? $0.memory > $1.memory : $0.name == "Tern" || ($1.name != "Tern" && $0.name < $1.name) }
        func sum(_ part: KeyPath<Row, Double>) -> Double { rows.reduce(0) { $0 + $1[keyPath: part] } }
        rows.append(Row(name: "total", process: pid_t(rows.count), memory: sum(\.memory), processor: sum(\.processor), wakeups: sum(\.wakeups)))
        for row in rows { print(row.text) }
    }

    /// Tern itself and the WebKit processes that macOS counts as its own.
    private static func family(of app: pid_t) -> [Row] {
        var all = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&all, Int32(all.count * MemoryLayout<pid_t>.stride)), owner = Responsibility.owner(of: app)
        let helpers = all.prefix(Int(max(0, count))).compactMap { process -> Row? in
            var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let length = proc_pidpath(process, &path, UInt32(path.count)), mark = "com.apple.WebKit."
            guard length > 0, let name = String(decoding: path.prefix(Int(length)), as: UTF8.self).split(separator: "/").last, name.hasPrefix(mark) else {
                return nil
            }
            return Responsibility.owner(of: process) == owner ? Row(name: String(name.dropFirst(mark.count)), process: process) : nil
        }
        return [Row(name: "Tern", process: app)] + helpers
    }

    private static func numbers(of process: pid_t) -> rusage_info_v4? {
        var out = rusage_info_v4()
        let code = withUnsafeMutablePointer(to: &out) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(process, RUSAGE_INFO_V4, $0) }
        }
        return code == 0 ? out : nil
    }
}
