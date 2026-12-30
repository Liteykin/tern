import AVFoundation
import AppKit
import TernCore
import WebKit

/// What extensions get from the Mac itself: notifications, a voice, the state of the machine, files.
@available(macOS 15.4, *)
extension ExtensionCalls {
    func mac(_ name: String, _ args: [JSON]) async throws -> JSON {
        let first = args.first ?? .null
        switch name {
        // Notifications
        case "notifications.create":
            let id = first.string ?? UUID().uuidString, options = args.last ?? .null
            guard options.title.string != nil else { throw Oops("Some of the required properties are missing: type, iconUrl, title and message.") }
            try await Notices.shared.show(id, options, for: addOn)
            return .string(id)
        case "notifications.update":
            guard Notices.shared.all(of: addOn).contains(first.string ?? "") else { return false }
            try await Notices.shared.show(first.string ?? "", args.last ?? .null, for: addOn)
            return true
        case "notifications.clear": return .bool(Notices.shared.clear(first.string ?? "", of: addOn))
        case "notifications.getAll": return .object(Dictionary(uniqueKeysWithValues: Notices.shared.all(of: addOn).map { ($0, true) }))
        case "notifications.getPermissionLevel": return .string(await Notices.shared.isAllowed ? "granted" : "denied")

        // Voice
        case "tts.speak": Voice.shared.say(first.string ?? "", args.dropFirst().first ?? .null)
        case "tts.finished": await Voice.shared.finished()
        case "tts.stop": Voice.shared.speech.stopSpeaking(at: .immediate)
        case "tts.pause": Voice.shared.speech.pauseSpeaking(at: .word)
        case "tts.resume": Voice.shared.speech.continueSpeaking()
        case "tts.isSpeaking": return .bool(Voice.shared.speech.isSpeaking)
        case "tts.getVoices":
            return .array(
                AVSpeechSynthesisVoice.speechVoices().map {
                    ["voiceName": .string($0.name), "lang": .string($0.language), "remote": false, "eventTypes": ["start", "end"]]
                })

        // The machine
        case "power.requestKeepAwake": Watch.shared.keepAwake(for: addOn.id, display: first.string != "system")
        case "power.releaseKeepAwake": Watch.shared.letSleep(addOn.id)
        case "idle.queryState": return .string(Watch.shared.state(after: first.double ?? 60))
        case "idle.setDetectionInterval": Watch.shared.idleAfter[addOn.id] = max(15, first.double ?? 60)
        case "system.cpu.getInfo":
            let n = ProcessInfo.processInfo.activeProcessorCount
            return [
                "numOfProcessors": .int(n), "archName": "arm64", "modelName": .string(Self.chip), "features": [], "temperatures": [],
                "processors": .array((0..<n).map { _ in ["usage": ["user": 0, "kernel": 0, "idle": 0, "total": 0]] }),
            ]
        case "system.memory.getInfo":
            return ["capacity": .double(Double(ProcessInfo.processInfo.physicalMemory)), "availableCapacity": .double(Double(freeMemory()))]
        case "system.storage.getInfo":
            let disk = try? URL(filePath: "/").resourceValues(forKeys: [.volumeNameKey, .volumeTotalCapacityKey])
            return [["id": "disk", "name": .string(disk?.volumeName ?? ""), "type": "fixed", "capacity": .int(disk?.volumeTotalCapacity ?? 0)]]
        case "system.display.getInfo":
            let height = NSScreen.screens.first?.frame.maxY ?? 0
            func box(_ r: NSRect) -> JSON {
                ["left": .int(Int(r.minX)), "top": .int(Int(height - r.maxY)), "width": .int(Int(r.width)), "height": .int(Int(r.height))]
            }
            return .array(
                NSScreen.screens.enumerated().map { n, s in
                    [
                        "id": .string("\(n)"), "name": .string(s.localizedName), "isPrimary": .bool(n == 0), "isInternal": .bool(n == 0), "isEnabled": true,
                        "bounds": box(s.frame),
                        "workArea": box(s.visibleFrame), "dpiX": .double(72 * s.backingScaleFactor), "dpiY": .double(72 * s.backingScaleFactor), "rotation": 0,
                        "overscan": ["left": 0, "top": 0, "right": 0, "bottom": 0],
                    ]
                })
        case "fontSettings.getFontList":
            return .array(NSFontManager.shared.availableFontFamilies.map { ["fontId": .string($0), "displayName": .string($0)] })
        default: throw Missing(name)
        }
        return .null
    }
    private static let chip: String = {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var text = [UInt8](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &text, &size, nil, 0)
        return String(decoding: text.prefix { $0 != 0 }, as: UTF8.self)
    }()
    /// Memory nobody uses right now.
    private func freeMemory() -> UInt64 {
        var stats = vm_statistics64(), count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let ok = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        return ok == KERN_SUCCESS ? (UInt64(stats.free_count) + UInt64(stats.inactive_count)) * UInt64(getpagesize()) : 0
    }

    // MARK: Downloads

    func downloads(_ name: String, _ args: [JSON]) async throws -> JSON {
        let list = Downloads.shared, first = args.first ?? .null
        func entry(_ v: JSON) throws -> Downloads.Entry {
            guard let e = list.entries.first(where: { $0.number == v.int }) else { throw Oops("Invalid download id") }
            return e
        }
        switch name {
        case "downloads.download":
            guard let url = first.url.string.flatMap(URL.init(string:)), ["http", "https", "data", "file"].contains(url.scheme) || Extensions.isOwn(url) else {
                throw Oops("Invalid URL")
            }
            var name = first.filename.string
            if first.saveAs.bool == true {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = (name ?? url.lastPathComponent).split(separator: "/").last.map(String.init) ?? "Download"
                guard await panel.begin() == .OK, let to = panel.url else { throw Oops("USER_CANCELED") }
                name = to.path
            }
            let place = name.map { first.saveAs.bool == true ? URL(filePath: $0) : Self.inside(list.folder, $0) }
            if url.scheme == "data" || Extensions.isOwn(url) || url.isFileURL {
                guard !url.isFileURL || addOn.record.sites.contains("file:///*") else { throw Oops("Invalid URL") }
                let own = Extensions.isOwn(url) && url.host() == addOn.id ? addOn.folder.appending(path: url.path()) : nil
                let data = try own.map { try Data(contentsOf: $0) } ?? Data(contentsOf: url)
                return .int(try list.keep(data, as: place, from: url))
            }
            var request = URLRequest(url: url)
            request.httpMethod = first.method.string ?? "GET"
            request.httpBody = first.body.string.map { Data($0.utf8) }
            for h in first.headers.array ?? [] { if let k = h.name.string { request.setValue(h.value.string, forHTTPHeaderField: k) } }
            return .int(await list.start(request, as: place))
        case "downloads.search":
            let words = (first.query.array?.compactMap(\.string) ?? first.query.string.map { [$0] } ?? []).map { $0.lowercased() }
            let found = list.entries.filter { e in
                let text = "\(e.file?.path ?? "") \(e.url?.absoluteString ?? "")".lowercased()
                return (first.id.int == nil || first.id.int == e.number) && (first.state.string == nil || first.state.string == e.state)
                    && (first.url.string == nil || first.url.string == e.url?.absoluteString) && words.allSatisfy { text.contains($0) }
            }
            return .array(found.prefix(first.limit.int.map { $0 == 0 ? 1000 : $0 } ?? 1000).map(\.json))
        case "downloads.pause": await list.pause(try entry(first))
        case "downloads.resume": await list.resume(try entry(first))
        case "downloads.cancel": if let e = try? entry(first), !e.done { list.cancel(e) }
        case "downloads.show": if let file = try entry(first).file { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        case "downloads.showDefaultFolder": NSWorkspace.shared.open(list.folder)
        case "downloads.open":
            // Opening a file runs whatever it is, so that stays a click of the user's.
            throw Oops("User gesture required")
        case "downloads.erase":
            let gone = try await downloads("downloads.search", [first]).array?.compactMap(\.id.int) ?? []
            list.entries.removeAll { gone.contains($0.number) && $0.done }
            return .array(gone.map(JSON.int))
        case "downloads.removeFile":
            guard let file = try entry(first).file else { throw Oops("Download file already deleted") }
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        case "downloads.acceptDanger", "downloads.setUiOptions", "downloads.setShelfEnabled": break
        case "downloads.getFileIcon":
            guard let file = try entry(first).file,
                let picture = NSWorkspace.shared.icon(forFile: file.path).tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)),
                let png = picture.representation(using: .png, properties: [:])
            else { return .null }
            return .string("data:image/png;base64," + png.base64EncodedString())
        default: throw Missing(name)
        }
        return .null
    }
    /// A place below the downloads folder, whatever the name tries.
    static func inside(_ folder: URL, _ name: String) -> URL {
        let parts = name.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return parts.reduce(folder) { $0.appending(path: $1.hasPrefix(".") ? "_" + $1.dropFirst() : $1) }
    }

    // MARK: Clearing up

    func erase(_ name: String, _ args: [JSON]) async throws -> JSON {
        let kinds: [String: Set<String>] = [
            "cache": [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache], "appcache": [WKWebsiteDataTypeOfflineWebApplicationCache],
            "cacheStorage": [WKWebsiteDataTypeFetchCache], "cookies": [WKWebsiteDataTypeCookies], "fileSystems": [WKWebsiteDataTypeFileSystem],
            "indexedDB": [WKWebsiteDataTypeIndexedDBDatabases], "localStorage": [WKWebsiteDataTypeLocalStorage],
            "serviceWorkers": [WKWebsiteDataTypeServiceWorkerRegistrations], "webSQL": [WKWebsiteDataTypeWebSQLDatabases],
        ]
        let last = name.split(separator: ".").last.map(String.init) ?? "", options = args.first ?? .null
        if last == "settings" { return ["options": ["since": 0], "dataToRemove": [:], "dataRemovalPermitted": [:]] }
        var wanted: Set<String> = []
        if last == "remove" {
            wanted = Set((args.dropFirst().first?.object ?? [:]).filter { $0.value.bool == true }.keys)
        } else {
            let short = last.dropFirst("remove".count)
            wanted = [["IndexedDB": "indexedDB", "WebSQL": "webSQL"][String(short)] ?? short.prefix(1).lowercased() + short.dropFirst()]
        }
        // Passwords are the user's to delete, one by one, behind Touch ID.
        guard !wanted.contains("passwords") else { throw Missing("browsingData.removePasswords") }
        let since = Self.date(options.since) ?? .distantPast, types = wanted.reduce(into: Set<String>()) { $0.formUnion(kinds[$1] ?? []) }
        if wanted.contains("history") { core.history.clear(since: since) }
        if wanted.contains("downloads") { Downloads.shared.entries.removeAll(where: \.done) }
        guard !types.isEmpty else { return .null }
        let hosts = options.origins.array?.compactMap { $0.string.flatMap(URL.init(string:))?.host() }
        for store in Engine.allStores {
            if let hosts {
                let records = await store.dataRecords(ofTypes: types).filter { r in hosts.contains { $0 == r.displayName || $0.hasSuffix("." + r.displayName) }
                }
                await store.removeData(ofTypes: types, for: records)
            } else {
                await store.removeData(ofTypes: types, modifiedSince: since)
            }
        }
        return .null
    }

    // MARK: The side panel

    func panel(_ name: String, _ args: [JSON]) throws -> JSON {
        let first = args.first ?? .null
        func key(_ v: JSON) throws -> String? { v.tabPlace.isNull ? nil : try tab(v.tabPlace).id }
        switch name {
        case "sidePanel.setOptions", "sidebarAction.setPanel":
            let id = try key(first), old = addOn.panels[id]
            addOn.panels[id] = (first.path.string ?? first.panel.string ?? old?.path, first.enabled.bool ?? old?.isOn ?? true)
            for w in core.windows.allObjects { w.panelFollows() }
        case "sidePanel.getOptions", "sidebarAction.getPanel":
            let p = try addOn.panels[key(first)] ?? addOn.panels[nil]
            return ["path": (p?.path ?? addOn.manifest?.panel).map(JSON.string) ?? .null, "enabled": .bool(p?.isOn ?? true)]
        case "sidePanel.setPanelBehavior": addOn.opensPanel = first.openPanelOnActionClick.bool ?? false
        case "sidePanel.getPanelBehavior": return ["openPanelOnActionClick": .bool(addOn.opensPanel)]
        case "sidePanel.open", "sidebarAction.open": try window().open(panelOf: addOn)
        case "sidePanel.close", "sidebarAction.close": if try window().panel?.id == addOn.id { try window().panel = nil }
        case "sidebarAction.toggle": try window().toggle(panelOf: addOn)
        case "sidePanel.isOpen", "sidebarAction.isOpen": return .bool(core.windows.allObjects.contains { $0.panel?.id == addOn.id })
        default: throw Missing(name)
        }
        return .null
    }
}
