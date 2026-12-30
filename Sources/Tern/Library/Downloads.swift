import AppKit
import CryptoKit
import Observation
import TernCore
import WebKit

@MainActor @Observable final class Downloads: NSObject, WKDownloadDelegate {
    static let shared = Downloads()
    struct Entry: Identifiable {
        let id = UUID()
        /// Extensions know downloads by number.
        let number: Int
        /// Nil for a file that was there at once.
        fileprivate(set) var download: WKDownload?
        fileprivate(set) var url: URL?
        let began = Date.now
        /// What it takes to go on with a download that was paused.
        fileprivate(set) var rest: Data?
        var file: URL?
        var status = "Starting"
        var fraction = 0.0
        var done = false
    }
    var entries: [Entry] = []
    @ObservationIgnored private var watchers: [ObjectIdentifier: NSKeyValueObservation] = [:]

    @ObservationIgnored private var count = 0
    @ObservationIgnored private var places: [ObjectIdentifier: URL] = [:]
    /// Fetches things for extensions. Nobody sees it, but it has the user's logins.
    @ObservationIgnored private lazy var hands = WKWebView(frame: .zero, configuration: Engine.configuration(core: .shared, profile: "default"))

    @discardableResult func add(_ d: WKDownload, as place: URL? = nil) -> Int {
        count += 1
        entries.insert(Entry(number: count, download: d, url: d.originalRequest?.url), at: 0)
        places[ObjectIdentifier(d)] = place
        follow(d)
        tell(count, isNew: true)
        return count
    }
    private func follow(_ d: WKDownload) {
        d.delegate = self
        watchers[ObjectIdentifier(d)] = d.progress.observe(\.fractionCompleted) { [weak self] p, _ in
            let f = p.fractionCompleted
            DispatchQueue.main.async { self?.edit(d) { $0.fraction = f } }
        }
    }

    func start(_ request: URLRequest, as place: URL?) async -> Int { add(await hands.startDownload(using: request), as: place) }
    /// Saves something that is here already.
    func keep(_ data: Data, as place: URL?, from url: URL) throws -> Int {
        let file = free(place ?? folder.appending(path: "download"))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
        count += 1
        entries.insert(Entry(number: count, url: url, file: file, status: "Done", fraction: 1, done: true), at: 0)
        tell(count, isNew: true)
        return count
    }
    func pause(_ e: Entry) async {
        guard let d = e.download, !e.done, e.rest == nil else { return }
        let rest = await d.cancel()
        edit(d) { ($0.rest, $0.status) = (rest ?? Data(), "Paused") }
        tell(e.number)
    }
    func resume(_ e: Entry) async {
        guard let rest = e.rest, let old = e.download, let n = entries.firstIndex(where: { $0.id == e.id }) else { return }
        // Some servers cannot go on where they stopped. Then it starts over.
        let new =
            rest.isEmpty ? await hands.startDownload(using: old.originalRequest ?? URLRequest(url: e.url!)) : await hands.resumeDownload(fromResumeData: rest)
        places[ObjectIdentifier(new)] = e.file
        (entries[n].download, entries[n].rest, entries[n].status) = (new, nil, "Downloading")
        follow(new)
        tell(e.number)
    }
    private func tell(_ number: Int, isNew: Bool = false) {
        guard #available(macOS 15.4, *), let e = entries.first(where: { $0.number == number }) else { return }
        if isNew { return Extensions.shared.tell("downloads.onCreated", e.json) }
        Extensions.shared.tell(
            "downloads.onChanged",
            [
                "id": .int(number), "state": ["current": .string(e.state)], "paused": ["current": .bool(e.rest != nil)],
                "filename": ["current": .string(e.file?.path ?? "")],
            ])
    }

    /// WebKit does not report a cancelled download as finished, so it is settled here.
    func cancel(_ e: Entry) {
        guard let d = e.download else { return }
        let file = entries.first { $0.id == e.id }?.file
        d.cancel { [weak self] _ in
            if let file { try? FileManager.default.removeItem(at: file) }
            self?.edit(d) {
                $0.status = "Cancelled"
                $0.done = true
                $0.rest = nil
            }
            self?.tell(e.number)
            self?.watchers[ObjectIdentifier(d)] = nil
        }
    }

    private func edit(_ d: WKDownload, _ change: (inout Entry) -> Void) {
        if let i = entries.firstIndex(where: { $0.download === d }) { change(&entries[i]) }
    }

    var folder: URL {
        let chosen = Core.shared.state.settings.downloadFolder
        return (ProcessInfo.processInfo.environment["TERN_DOWNLOADS"] ?? (FileManager.default.fileExists(atPath: chosen) ? chosen : nil)).map {
            URL(fileURLWithPath: $0)
        }
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }
    /// The place itself, or one with a number if there is a file already.
    private func free(_ place: URL) -> URL {
        let folder = place.deletingLastPathComponent(), base = place.deletingPathExtension().lastPathComponent, ext = place.pathExtension
        var file = place, n = 2
        while FileManager.default.fileExists(atPath: file.path) {
            file = folder.appendingPathComponent("\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            n += 1
        }
        return file
    }

    func download(_ d: WKDownload, decideDestinationUsing r: URLResponse, suggestedFilename name: String) async -> URL? {
        let file = free(places.removeValue(forKey: ObjectIdentifier(d)) ?? folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-")))
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        edit(d) {
            $0.file = file
            $0.status = "Downloading"
        }
        // Finder shows the progress on the file itself.
        d.progress.kind = .file
        d.progress.fileOperationKind = .downloading
        d.progress.fileURL = file
        d.progress.publish()
        return file
    }

    /// Swaps a name like `a8f3…91.pdf` for one a person can read. The ending never changes.
    private func tidy(_ file: URL) {
        guard Intelligence.isUnreadable(file.deletingPathExtension().lastPathComponent) else { return }
        Task {
            guard let name = await Intelligence.fileName(for: file) else { return }
            let better = file.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension(file.pathExtension)
            guard !FileManager.default.fileExists(atPath: better.path), (try? FileManager.default.moveItem(at: file, to: better)) != nil,
                let n = entries.firstIndex(where: { $0.file == file })
            else { return }
            entries[n].file = better
        }
    }

    func downloadDidFinish(_ d: WKDownload) {
        d.progress.unpublish()
        // Makes the Downloads stack in the Dock bounce.
        if let f = entries.first(where: { $0.download === d })?.file {
            DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: f.path)
        }
        edit(d) {
            $0.status = "Done"
            $0.done = true
            $0.fraction = 1
        }
        if Core.shared.state.settings.tidyDownloads, let n = entries.firstIndex(where: { $0.download === d }), let file = entries[n].file { tidy(file) }
        watchers[ObjectIdentifier(d)] = nil
        if let e = entries.first(where: { $0.download === d }) { tell(e.number) }
    }

    func download(_ d: WKDownload, didFailWithError e: any Error, resumeData: Data?) {
        d.progress.unpublish()
        edit(d) {
            $0.status = e.localizedDescription
            $0.done = true
        }
        watchers[ObjectIdentifier(d)] = nil
        if let e = entries.first(where: { $0.download === d }) { tell(e.number) }
    }
}

extension Downloads.Entry {
    /// In Chrome's words.
    var state: String { !done ? "in_progress" : status == "Done" ? "complete" : "interrupted" }
    var json: JSON {
        let size = JSON.double(download.map { Double($0.progress.totalUnitCount) } ?? -1)
        var out: JSON = [
            "id": .int(number), "url": .string(url?.absoluteString ?? ""), "finalUrl": .string(url?.absoluteString ?? ""), "referrer": "",
            "filename": .string(file?.path ?? ""),
            "incognito": false, "danger": "safe", "mime": "", "startTime": .string(began.formatted(.iso8601)), "state": .string(state),
            "paused": .bool(rest != nil),
            "canResume": .bool(rest != nil), "bytesReceived": .double(Double(download?.progress.completedUnitCount ?? 0)), "totalBytes": size, "fileSize": size,
            "exists": .bool(file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false),
        ]
        if state == "interrupted" { out.error = status == "Cancelled" ? "USER_CANCELED" : "NETWORK_FAILED" }
        return out
    }
}
