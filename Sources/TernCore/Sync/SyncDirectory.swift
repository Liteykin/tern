import CryptoKit
import Foundation

/// Coordinated file-based sync repository targeting iCloud Drive (CloudDocs) or an iCloud Ubiquity Container.
/// Pure and directory-injected so tests can verify multi-device sync deterministically on a local folder.
package final class SyncDirectory: Sendable {
    package let root: URL
    private var stateFile: URL { root.appending(path: "state.json") }
    private var metaFile: URL { root.appending(path: "state.meta.json") }
    private var historyFolder: URL { root.appending(path: "history") }
    private var notesFolder: URL { root.appending(path: "notes") }
    private var passwordsFile: URL { root.appending(path: "passwords.vault") }

    package init(root: URL) throws {
        self.root = root
        let files = FileManager.default
        for folder in [root, historyFolder, notesFolder] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let note = root.appending(path: "README.txt")
        if !files.fileExists(atPath: note.path) {
            let text =
                "This folder holds Tern's iCloud sync data (Spaces, tabs, history, notes, and AES-256-GCM encrypted passwords).\nDo not edit or remove these files while iCloud sync is enabled in Tern.\n"
            try? Data(text.utf8).write(to: note)
        }
    }

    /// Reads and merges `BrowserState` + `SyncMetadata` with iCloud, resolving any CloudDocs conflict versions.
    package func syncState(local: BrowserState, metadata: SyncMetadata) throws -> StateMerger.Result {
        ensureDownloaded(stateFile)
        ensureDownloaded(metaFile)

        var mergedState = local
        var mergedMeta = metadata
        var localChanged = false

        let remoteCandidates = readStateVersions()
        for (remoteState, remoteMeta) in remoteCandidates {
            let step = StateMerger.merge(local: mergedState, localMeta: mergedMeta, remote: remoteState, remoteMeta: remoteMeta)
            if step.localChanged { localChanged = true }
            mergedState = step.state
            mergedMeta = step.metadata
        }

        // Write back if remote did not exist yet or merged state differs from what is currently on disk.
        let encoder = Self.encoder()
        let stateData = try encoder.encode(mergedState)
        let metaData = try encoder.encode(mergedMeta)

        let existingState = try? coordinateRead(stateFile)
        let existingMeta = try? coordinateRead(metaFile)
        if existingState != stateData || existingMeta != metaData {
            try coordinateWrite(stateData, to: stateFile)
            try coordinateWrite(metaData, to: metaFile)
        }
        resolveConflicts(at: stateFile)
        resolveConflicts(at: metaFile)
        return StateMerger.Result(state: mergedState, metadata: mergedMeta, localChanged: localChanged)
    }

    /// Exports this device's history into `history/<device-id>.json` and merges every peer device's snapshot.
    @discardableResult package func syncHistory(_ history: History, deviceID: String) throws -> Int {
        let files = FileManager.default
        let entries = (try? files.contentsOfDirectory(at: historyFolder, includingPropertiesForKeys: nil)) ?? []
        var peerSnapshots: [HistorySnapshot] = []
        let decoder = Self.decoder()
        for url in entries where url.pathExtension == "json" || url.lastPathComponent.hasSuffix(".json.icloud") {
            let target = unstubbedURL(url)
            ensureDownloaded(target)
            guard target.deletingPathExtension().lastPathComponent != deviceID else { continue }
            guard let data = try? coordinateRead(target), let snapshot = try? decoder.decode(HistorySnapshot.self, from: data) else { continue }
            peerSnapshots.append(snapshot)
        }
        let applied = history.merge(peerSnapshots)
        let ownFile = historyFolder.appending(path: "\(deviceID).json")
        let ownSnapshot = history.exportSnapshot(deviceID: deviceID)
        let data = try Self.encoder().encode(ownSnapshot)
        try coordinateWrite(data, to: ownFile)
        resolveConflicts(at: ownFile)
        return applied
    }

    /// Syncs every note as its own timestamped JSON file so edits to different notes never collide.
    @discardableResult package func syncNotes(_ history: History) throws -> Int {
        let files = FileManager.default
        let decoder = Self.decoder()
        let entries = (try? files.contentsOfDirectory(at: notesFolder, includingPropertiesForKeys: nil)) ?? []
        var remoteNotes: [SyncedNote] = []
        for url in entries where url.pathExtension == "json" || url.lastPathComponent.hasSuffix(".json.icloud") {
            let target = unstubbedURL(url)
            ensureDownloaded(target)
            if let data = try? coordinateRead(target), let note = try? decoder.decode(SyncedNote.self, from: data) {
                remoteNotes.append(note)
            }
            for version in conflictVersions(of: target) {
                if let data = try? Data(contentsOf: version.url), let note = try? decoder.decode(SyncedNote.self, from: data) {
                    remoteNotes.append(note)
                }
            }
            resolveConflicts(at: target)
        }
        let applied = history.mergeNotes(remoteNotes)
        let remoteByID = Dictionary(remoteNotes.map { ($0.id, $0) }) { $0.updatedAt >= $1.updatedAt ? $0 : $1 }
        let encoder = Self.encoder()
        for note in history.allNotes() {
            if let remote = remoteByID[note.id], remote.updatedAt >= note.updatedAt, remote.body == note.body { continue }
            let file = notesFolder.appending(path: "\(safeFileName(note.id)).json")
            try coordinateWrite(try encoder.encode(note), to: file)
        }
        return applied
    }

    /// Peeks at the remote encrypted password vault header (if it exists) so a second Mac can detect whether a passphrase is required.
    package func remotePasswordEnvelope() -> PasswordEnvelope? {
        ensureDownloaded(passwordsFile)
        guard let data = try? coordinateRead(passwordsFile) else { return nil }
        return try? EncryptedVault.peek(data)
    }

    /// Bidirectionally syncs local logins with the end-to-end encrypted `passwords.vault` file in iCloud Drive.
    package func syncPasswords(
        local: [SyncedLogin], key: SymmetricKey, kdf: PasswordEnvelope.KDF? = nil
    ) throws -> (merged: [SyncedLogin], changed: Bool) {
        ensureDownloaded(passwordsFile)
        var remoteRecords: [SyncedLogin] = []
        var hadRemote = false

        if let data = try? coordinateRead(passwordsFile) {
            remoteRecords += try EncryptedVault.open(data, key: key)
            hadRemote = true
        }
        for version in conflictVersions(of: passwordsFile) {
            if let data = try? Data(contentsOf: version.url), let records = try? EncryptedVault.open(data, key: key) {
                remoteRecords += records
            }
        }
        let merged = EncryptedVault.merge(local: local, remote: remoteRecords)
        let localSorted = local.sorted { $0.key < $1.key }
        let remoteSorted = remoteRecords.sorted { $0.key < $1.key }
        if !hadRemote || merged != remoteSorted {
            let sealed = try EncryptedVault.seal(merged, key: key, kdf: kdf)
            try coordinateWrite(sealed, to: passwordsFile)
        }
        resolveConflicts(at: passwordsFile)
        return (merged, merged != localSorted)
    }

    /// Number of peer devices that have written history snapshots into this iCloud folder.
    package func peerDeviceCount(excluding deviceID: String) -> Int {
        let entries = (try? FileManager.default.contentsOfDirectory(at: historyFolder, includingPropertiesForKeys: nil)) ?? []
        let names = Set(
            entries.compactMap { url -> String? in
                let target = unstubbedURL(url)
                guard target.pathExtension == "json" else { return nil }
                return target.deletingPathExtension().lastPathComponent
            })
        return names.filter { $0 != deviceID }.count
    }

    // MARK: File coordination & CloudDocs helpers

    private func readStateVersions() -> [(BrowserState, SyncMetadata)] {
        let decoder = Self.decoder()
        var pairs: [(BrowserState, SyncMetadata)] = []
        let baseMeta = (try? coordinateRead(metaFile)).flatMap { try? decoder.decode(SyncMetadata.self, from: $0) } ?? SyncMetadata()
        if let data = try? coordinateRead(stateFile), let state = try? decoder.decode(BrowserState.self, from: data) {
            pairs.append((state, baseMeta))
        }
        for version in conflictVersions(of: stateFile) {
            if let data = try? Data(contentsOf: version.url), let state = try? decoder.decode(BrowserState.self, from: data) {
                pairs.append((state, baseMeta))
            }
        }
        return pairs
    }

    private func coordinateRead(_ url: URL) throws -> Data {
        var coordinationError: NSError?
        var readResult: Result<Data, any Error> = .failure(CocoaError(.fileReadNoSuchFile))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { actual in
            readResult = Result { try Data(contentsOf: actual) }
        }
        if let coordinationError { throw coordinationError }
        return try readResult.get()
    }

    private func coordinateWrite(_ data: Data, to url: URL) throws {
        var coordinationError: NSError?
        var writeError: (any Error)?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { actual in
            do { try data.write(to: actual, options: .atomic) } catch { writeError = error }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
    }

    private func ensureDownloaded(_ url: URL) {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
    }

    private func conflictVersions(of url: URL) -> [NSFileVersion] {
        NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
    }

    private func resolveConflicts(at url: URL) {
        guard let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !conflicts.isEmpty else { return }
        for version in conflicts { version.isResolved = true }
        try? NSFileVersion.removeOtherVersionsOfItem(at: url)
    }

    /// Converts a CloudDocs `.foo.json.icloud` placeholder path into its real `foo.json` URL.
    private func unstubbedURL(_ url: URL) -> URL {
        let name = url.lastPathComponent
        guard name.hasPrefix("."), name.hasSuffix(".icloud") else { return url }
        let real = String(name.dropFirst().dropLast(".icloud".count))
        return url.deletingLastPathComponent().appending(path: real)
    }

    private func safeFileName(_ id: String) -> String {
        id.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
