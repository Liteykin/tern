import Foundation

/// Functions macOS has but does not describe. They have been steady since 10.14.
enum Responsibility {
    private typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
    private typealias Owner = @convention(c) (pid_t) -> pid_t

    private static func find<F>(_ name: String, as type: F.Type) -> F? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
    }

    /// Makes macOS count what is about to start as an app of its own.
    static func disclaim(_ attributes: inout posix_spawnattr_t?) { _ = find("responsibility_spawnattrs_setdisclaim", as: Disclaim.self)?(&attributes, 1) }

    /// The app that macOS counts a process to.
    static func owner(of process: pid_t) -> pid_t { find("responsibility_get_pid_responsible_for_pid", as: Owner.self)?(process) ?? process }
}

/// An app that was started for a test. macOS counts it as its own, so that its helpers can be told from those of other apps.
struct LaunchedApp: ~Copyable {
    let process: pid_t

    /// Starts a program with extra variables. What it prints goes to the log.
    init(_ program: URL, _ extra: [String: String], log: URL) throws {
        var attributes: posix_spawnattr_t?, actions: posix_spawn_file_actions_t?, started: pid_t = 0
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&actions)
        defer {
            posix_spawnattr_destroy(&attributes)
            posix_spawn_file_actions_destroy(&actions)
        }
        Responsibility.disclaim(&attributes)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO)

        var variables = ProcessInfo.processInfo.environment.merging(extra) { $1 }.map { strdup("\($0)=\($1)") } + [nil]
        var arguments = [strdup(program.path), nil]
        defer { for text in variables + arguments { free(text) } }
        let code = posix_spawn(&started, program.path, &actions, &attributes, &arguments, &variables)
        guard code == 0 else { throw Failure("\(program.path) did not start: \(String(cString: strerror(code)))") }
        process = started
    }

    /// Waits for the app to end by itself, and ends it if that takes too long. Returns how it ended, or nothing if it had to be ended.
    consuming func finish(within limit: Duration) async -> Int32? {
        if let status = await status(within: limit) { return status }
        for signal in [SIGTERM, SIGKILL] {
            kill(process, signal)
            if await status(within: .seconds(3)) != nil { break }
        }
        return nil
    }

    /// Its exit code once it has ended. A signal counts as 128 and its number.
    private func status(within limit: Duration) async -> Int32? {
        let end = ContinuousClock.now + limit
        while ContinuousClock.now < end {
            var status: Int32 = 0
            if waitpid(process, &status, WNOHANG) != 0 { return status & 0x7F == 0 ? status >> 8 & 0xFF : 128 + (status & 0x7F) }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return nil
    }
}
