import AppKit

/// Where Tern keeps its things.
extension Core {
    nonisolated static let folder = URL.applicationSupportDirectory.appending(path: ProcessInfo.processInfo.environment["TERN_PROFILE"] ?? "Tern")
    /// A run with its own data folder, such as the self-test. It keeps out of system-wide places.
    nonisolated static let isTrial = ProcessInfo.processInfo.environment["TERN_PROFILE"] != nil
    /// Small preferences of this Mac. Trials have their own, so they never change the real ones.
    nonisolated(unsafe) static let defaults =
        isTrial ? UserDefaults(suiteName: (Bundle.main.bundleIdentifier ?? "Tern") + "." + folder.lastPathComponent)! : .standard

    /// One copy at a time per data folder, or they would write over each other's tabs. A second one brings the first forward instead.
    static func claim() -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Held until this process ends, however it ends.
        let lock = open(folder.appending(path: "lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { return true }
        if flock(lock, LOCK_EX | LOCK_NB) == 0 {
            ftruncate(lock, 0)
            _ = "\(getpid())".withCString { write(lock, $0, strlen($0)) }
            return true
        }
        var text = [UInt8](repeating: 0, count: 16)
        let length = read(lock, &text, 15)
        if !isTrial, length > 0, let first = pid_t(String(decoding: text.prefix(length), as: UTF8.self)) {
            NSRunningApplication(processIdentifier: first)?.activate(options: .activateAllWindows)
        }
        return false
    }

    static func giveUp(_ folder: URL?, _ error: any Error) -> Never {
        print("Tern could not open its data folder at \(folder?.path ?? "memory"): \(error)")
        if !isTrial {
            let alert = NSAlert()
            alert.messageText = "Tern cannot read its data"
            alert.informativeText = "Nothing was changed. Check that the disk is not full and that you may open this folder:\n\(folder?.path ?? "")"
            alert.addButton(withTitle: "Quit")
            alert.runModal()
        }
        exit(1)
    }
}
