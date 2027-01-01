import AppKit
import CryptoKit
import Foundation
import OSLog
import Observation
import Security
import TernCore

/// Coordinates native iCloud synchronization across the user's Macs via Apple's CloudDocs daemon (iCloud Drive)
/// or an entitled iCloud Ubiquity Container, plus optional iCloud Keychain / AES-256-GCM encrypted password sync
/// and Safari iCloud history ingestion.
@MainActor @Observable final class ICloudSync {
    static let shared = ICloudSync()
    private static let log = Logger(subsystem: "Tern", category: "iCloudSync")

    enum Transport: Equatable {
        case container(URL)
        case iCloudDrive(URL)
        case unavailable

        var url: URL? {
            switch self {
            case .container(let url), .iCloudDrive(let url): url
            case .unavailable: nil
            }
        }

        var label: String {
            switch self {
            case .container: "iCloud Container"
            case .iCloudDrive: "iCloud Drive"
            case .unavailable: "iCloud Drive not signed in"
            }
        }
    }

    private(set) var transport: Transport = .unavailable
    private(set) var isSyncing = false
    private(set) var lastSynced: Date?
    private(set) var lastError: String?
    private(set) var peerDevices = 0
    private(set) var hasSyncKey = false
    private(set) var remoteVaultNeedsPassphrase = false
    private(set) var safariHistoryAccessible = false

    @ObservationIgnored private var directory: SyncDirectory?
    @ObservationIgnored private var presenter: SyncFilePresenter?
    @ObservationIgnored private var periodic: Timer?
    @ObservationIgnored private var stateTask: Task<Void, Never>?
    @ObservationIgnored private var historyTask: Task<Void, Never>?
    @ObservationIgnored private var passwordTask: Task<Void, Never>?
    @ObservationIgnored private var isApplyingRemote = false
    @ObservationIgnored private var activeObserver: (any NSObjectProtocol)?

    private var metaFile: URL { Core.folder.appending(path: "sync-meta.json") }
    private var kdfFile: URL { Core.folder.appending(path: "sync-kdf.json") }

    var isAvailable: Bool { transport != .unavailable }
    var folderURL: URL? { transport.url }
    var usesNativeKeychainSync: Bool { Keychain.supportsICloudKeychain }

    var passwordTransportLabel: String {
        usesNativeKeychainSync ? "iCloud Keychain" : "End-to-end encrypted (AES-256-GCM) in iCloud Drive"
    }

    /// Persistent identifier for this Mac, used to name per-device history files so devices never collide.
    var deviceID: String {
        if let existing = Core.defaults.string(forKey: "iCloudDeviceID"), !existing.isEmpty { return existing }
        let fresh = UUID().uuidString.lowercased()
        Core.defaults.set(fresh, forKey: "iCloudDeviceID")
        return fresh
    }

    private init() {
        refreshEnvironment()
    }

    /// Checks whether iCloud Container or iCloud Drive is available on this Mac, plus Keychain & Safari DB status.
    func refreshEnvironment() {
        transport = Self.detectTransport()
        hasSyncKey = Keychain.loadSyncKey() != nil
        safariHistoryAccessible = FileManager.default.isReadableFile(atPath: Self.safariHistoryFile.path)
        if let url = transport.url, let dir = try? SyncDirectory(root: url) {
            directory = dir
            peerDevices = dir.peerDeviceCount(excluding: deviceID)
            if let envelope = dir.remotePasswordEnvelope() {
                remoteVaultNeedsPassphrase = !hasSyncKey && envelope.kdf != nil
            } else {
                remoteVaultNeedsPassphrase = false
            }
        } else {
            directory = nil
            peerDevices = 0
            remoteVaultNeedsPassphrase = false
        }
    }

    static let safariHistoryFile = URL.libraryDirectory.appending(path: "Safari/History.db")
    static let safariBookmarksFile = URL.libraryDirectory.appending(path: "Safari/Bookmarks.plist")

    private static func detectTransport() -> Transport {
        guard !Core.isTrial else { return .unavailable }
        let files = FileManager.default
        if hasICloudContainerEntitlement, let container = files.url(forUbiquityContainerIdentifier: nil) {
            return .container(container.appending(path: "Documents/Sync"))
        }
        let cloudDocs = URL.libraryDirectory.appending(path: "Mobile Documents/com~apple~CloudDocs")
        var isDir: ObjCBool = false
        if files.fileExists(atPath: cloudDocs.path, isDirectory: &isDir), isDir.boolValue {
            return .iCloudDrive(cloudDocs.appending(path: "Tern"))
        }
        return .unavailable
    }

    private static let hasICloudContainerEntitlement: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let containers = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil) as? [String]
        return containers?.isEmpty == false
    }()

    // MARK: Lifecycle

    func applySettings() {
        guard !Core.isTrial else { return }
        let s = Core.shared.state.settings
        Passwords.shared.applySyncPreference(s.iCloudPasswords)
        refreshEnvironment()

        let anyCloud = s.iCloudSync || s.iCloudHistory || s.iCloudPasswords
        if anyCloud, let folder = transport.url {
            startPresenter(at: folder)
            startPeriodic()
            Task { await syncNow() }
        } else {
            stopPresenter()
            if s.syncSafariHistory {
                startPeriodic()
                syncSafariHistoryIfEnabled()
            } else {
                stopPeriodic()
            }
        }
    }

    func flushOnQuit() {
        guard !Core.isTrial else { return }
        stateTask?.cancel()
        historyTask?.cancel()
        passwordTask?.cancel()
        let s = Core.shared.state.settings
        guard let directory else { return }
        if s.iCloudSync {
            let meta = loadMetadata()
            _ = try? directory.syncState(local: Core.shared.state, metadata: meta)
        }
        if s.iCloudHistory {
            _ = try? directory.syncHistory(Core.shared.history, deviceID: deviceID)
            _ = try? directory.syncNotes(Core.shared.history)
        }
        if s.iCloudPasswords, !usesNativeKeychainSync, let key = Keychain.loadSyncKey() {
            _ = try? directory.syncPasswords(local: Passwords.shared.syncedRecords(), key: key, kdf: loadSavedKDF())
        }
    }

    // MARK: Change hooks from Core & Passwords

    func noteLocalStateChange(from older: BrowserState, to newer: BrowserState) {
        guard !Core.isTrial, !isApplyingRemote else { return }
        var meta = loadMetadata()
        meta.deviceID = deviceID
        meta.updatedAt = .now
        meta.recordDeletions(from: older, to: newer)
        saveMetadata(meta)
        guard newer.settings.iCloudSync else { return }
        scheduleStateSync()
    }

    func scheduleStateSync() {
        guard !Core.isTrial, Core.shared.state.settings.iCloudSync else { return }
        stateTask?.cancel()
        stateTask = Task {
            guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            await syncStateOnly()
        }
    }

    func scheduleHistorySync() {
        guard !Core.isTrial, Core.shared.state.settings.iCloudHistory else { return }
        historyTask?.cancel()
        historyTask = Task {
            guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
            await syncHistoryOnly()
        }
    }

    func schedulePasswordSync() {
        guard !Core.isTrial, Core.shared.state.settings.iCloudPasswords, !usesNativeKeychainSync else { return }
        passwordTask?.cancel()
        passwordTask = Task {
            guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            await syncPasswordsOnly()
        }
    }

    // MARK: Sync execution

    func syncNow() async {
        guard !Core.isTrial, !isSyncing else { return }
        refreshEnvironment()
        isSyncing = true
        lastError = nil
        defer { isSyncing = false }

        let s = Core.shared.state.settings
        if s.syncSafariHistory { syncSafariHistoryIfEnabled() }
        guard directory != nil else {
            if s.iCloudSync || s.iCloudHistory || s.iCloudPasswords {
                lastError = "Sign in to iCloud Drive in System Settings to enable sync."
            }
            return
        }
        if s.iCloudSync { await syncStateOnly() }
        if s.iCloudHistory { await syncHistoryOnly() }
        if s.iCloudPasswords { await syncPasswordsOnly() }
        if let dir = directory { peerDevices = dir.peerDeviceCount(excluding: deviceID) }
        if lastError == nil { lastSynced = .now }
    }

    private func syncStateOnly() async {
        guard let dir = directory else { return }
        let localState = Core.shared.state
        let localMeta = loadMetadata()
        do {
            let result = try await Task.detached(priority: .utility) {
                try dir.syncState(local: localState, metadata: localMeta)
            }.value
            saveMetadata(result.metadata)
            if result.localChanged {
                isApplyingRemote = true
                Core.shared.change { $0 = result.state }
                isApplyingRemote = false
            }
            lastSynced = .now
        } catch {
            Self.log.error("iCloud state sync failed: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
        }
    }

    private func syncHistoryOnly() async {
        guard let dir = directory else { return }
        do {
            let historyChanges = try dir.syncHistory(Core.shared.history, deviceID: deviceID)
            let noteChanges = try dir.syncNotes(Core.shared.history)
            if historyChanges > 0 || noteChanges > 0 { lastSynced = .now }
            peerDevices = dir.peerDeviceCount(excluding: deviceID)
        } catch {
            Self.log.error("iCloud history sync failed: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
        }
    }

    private func syncPasswordsOnly() async {
        guard !usesNativeKeychainSync else {
            lastSynced = .now
            return
        }
        guard let dir = directory else { return }
        guard let key = Keychain.loadSyncKey() else {
            hasSyncKey = false
            remoteVaultNeedsPassphrase = dir.remotePasswordEnvelope()?.kdf != nil
            return
        }
        hasSyncKey = true
        let localRecords = Passwords.shared.syncedRecords()
        let kdf = loadSavedKDF()
        do {
            let result = try await Task.detached(priority: .utility) {
                try dir.syncPasswords(local: localRecords, key: key, kdf: kdf)
            }.value
            if result.changed { Passwords.shared.applySyncedRecords(result.merged) }
            remoteVaultNeedsPassphrase = false
            lastSynced = .now
        } catch {
            Self.log.error("iCloud password sync failed: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
        }
    }

    @discardableResult func syncSafariHistoryIfEnabled() -> Int {
        guard !Core.isTrial, Core.shared.state.settings.syncSafariHistory else { return 0 }
        let file = Self.safariHistoryFile
        safariHistoryAccessible = FileManager.default.isReadableFile(atPath: file.path)
        guard safariHistoryAccessible else { return 0 }
        let count = Core.shared.history.addFromSafari(file: file)
        if count > 0, Core.shared.state.settings.iCloudHistory { scheduleHistorySync() }
        return count
    }

    // MARK: Password sync key & passphrase management

    /// Sets a user passphrase for the encrypted iCloud password vault (or unlocks an existing remote vault with it).
    func configurePassphrase(_ passphrase: String) async throws {
        refreshEnvironment()
        guard let dir = directory else { throw Failure("iCloud Drive is not available on this Mac.") }
        let key: SymmetricKey
        let kdf: PasswordEnvelope.KDF
        if let existing = dir.remotePasswordEnvelope(), let remoteKDF = existing.kdf {
            key = try EncryptedVault.deriveKey(passphrase: passphrase, salt: remoteKDF.salt, iterations: remoteKDF.iterations)
            // Verify passphrase decrypts the existing vault before saving it into Keychain.
            let local = Passwords.shared.syncedRecords()
            let result = try dir.syncPasswords(local: local, key: key, kdf: remoteKDF)
            if result.changed { Passwords.shared.applySyncedRecords(result.merged) }
            kdf = remoteKDF
        } else {
            kdf = PasswordEnvelope.KDF(salt: EncryptedVault.randomSalt())
            key = try EncryptedVault.deriveKey(passphrase: passphrase, salt: kdf.salt, iterations: kdf.iterations)
            let local = Passwords.shared.syncedRecords()
            _ = try dir.syncPasswords(local: local, key: key, kdf: kdf)
        }
        guard Keychain.saveSyncKey(key) else { throw Failure("The Keychain could not store the sync key.") }
        saveKDF(kdf)
        hasSyncKey = true
        remoteVaultNeedsPassphrase = false
        lastError = nil
        lastSynced = .now
    }

    /// Generates a random 256-bit sync key, saves it in the Mac's Keychain, and encrypts the iCloud vault with it.
    func generateAndSaveSyncKey() async throws -> String {
        refreshEnvironment()
        guard let dir = directory else { throw Failure("iCloud Drive is not available on this Mac.") }
        let key = EncryptedVault.generateKey()
        guard Keychain.saveSyncKey(key) else { throw Failure("The Keychain could not store the sync key.") }
        try? FileManager.default.removeItem(at: kdfFile)
        hasSyncKey = true
        remoteVaultNeedsPassphrase = false
        let local = Passwords.shared.syncedRecords()
        let result = try dir.syncPasswords(local: local, key: key, kdf: nil)
        if result.changed { Passwords.shared.applySyncedRecords(result.merged) }
        lastSynced = .now
        return EncryptedVault.format(key)
    }

    /// Enters an existing 256-bit sync key copied from another Mac and merges the remote vault.
    func importSyncKey(_ text: String) async throws {
        refreshEnvironment()
        guard let dir = directory else { throw Failure("iCloud Drive is not available on this Mac.") }
        let key = try EncryptedVault.parseKey(text)
        let local = Passwords.shared.syncedRecords()
        let result = try dir.syncPasswords(local: local, key: key, kdf: nil)
        guard Keychain.saveSyncKey(key) else { throw Failure("The Keychain could not store the sync key.") }
        try? FileManager.default.removeItem(at: kdfFile)
        if result.changed { Passwords.shared.applySyncedRecords(result.merged) }
        hasSyncKey = true
        remoteVaultNeedsPassphrase = false
        lastError = nil
        lastSynced = .now
    }

    /// Returns the formatted 256-bit sync key after authenticating with Touch ID / Mac password.
    func revealFormattedSyncKey() async -> String? {
        guard await Passwords.shared.unlock("copy your iCloud password sync key"), let key = Keychain.loadSyncKey() else { return nil }
        return EncryptedVault.format(key)
    }

    // MARK: File presenter & periodic sync

    private func startPresenter(at url: URL) {
        if presenter?.presentedItemURL == url { return }
        stopPresenter()
        let p = SyncFilePresenter(url: url) { [weak self] in
            Task { @MainActor in self?.handleRemoteChange() }
        }
        NSFileCoordinator.addFilePresenter(p)
        presenter = p
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) {
            [weak self] _ in
            Task { @MainActor in await self?.syncNow() }
        }
    }

    private func stopPresenter() {
        if let presenter { NSFileCoordinator.removeFilePresenter(presenter) }
        presenter = nil
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
    }

    private func startPeriodic() {
        guard periodic == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.syncNow() }
        }
        timer.tolerance = 60
        periodic = timer
    }

    private func stopPeriodic() {
        periodic?.invalidate()
        periodic = nil
    }

    private func handleRemoteChange() {
        guard !isSyncing else { return }
        stateTask?.cancel()
        stateTask = Task {
            guard (try? await Task.sleep(for: .milliseconds(800))) != nil else { return }
            await syncNow()
        }
    }

    // MARK: Local metadata persistence

    private func loadMetadata() -> SyncMetadata {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let data = try? Data(contentsOf: metaFile), let meta = try? decoder.decode(SyncMetadata.self, from: data) else {
            return SyncMetadata(deviceID: deviceID, updatedAt: .distantPast)
        }
        return meta
    }

    private func saveMetadata(_ meta: SyncMetadata) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try? FileManager.default.createDirectory(at: Core.folder, withIntermediateDirectories: true)
        if let data = try? encoder.encode(meta) { try? data.write(to: metaFile, options: .atomic) }
    }

    private func loadSavedKDF() -> PasswordEnvelope.KDF? {
        guard let data = try? Data(contentsOf: kdfFile) else { return nil }
        return try? JSONDecoder().decode(PasswordEnvelope.KDF.self, from: data)
    }

    private func saveKDF(_ kdf: PasswordEnvelope.KDF) {
        try? FileManager.default.createDirectory(at: Core.folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(kdf) { try? data.write(to: kdfFile, options: .atomic) }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}

/// Bridges `NSFilePresenter` callbacks from Apple's CloudDocs daemon back to `ICloudSync`.
private final class SyncFilePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .utility
        return q
    }()
    private let onChange: @Sendable () -> Void

    init(url: URL, onChange: @escaping @Sendable () -> Void) {
        presentedItemURL = url
        self.onChange = onChange
    }

    func presentedItemDidChange() { onChange() }
    func presentedSubitemDidAppear(at url: URL) { onChange() }
    func presentedSubitemDidChange(at url: URL) { onChange() }
}
