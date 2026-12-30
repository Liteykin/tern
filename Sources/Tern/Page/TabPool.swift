import AppKit
import CryptoKit
import Observation
import TernCore
import WebKit

/// Keeps recently used pages alive and puts the rest to sleep.
@MainActor @Observable final class TabPool {
    private unowned let core: Core
    private(set) var live: [String: WebTab] = [:]
    @ObservationIgnored private var asleep: [String: Any] = [:]
    @ObservationIgnored var thumbnails: [String: Data] = [:]
    /// Pages playing sound or video, and pages the user has muted.
    private(set) var playing: Set<String> = []
    private(set) var muted: Set<String> = []

    init(core: Core) {
        self.core = core
    }

    func sound(_ id: String, on: Bool) {
        guard on != playing.contains(id) else { return }
        if on { playing.insert(id) } else { playing.remove(id) }
        Media.shared.tab(id, on: on, core: core)
        if #available(macOS 15.4, *), !core.isPrivate { Extensions.shared.changed(id, .playingAudio) }
    }

    func toggleMute(_ id: String) {
        if !muted.insert(id).inserted { muted.remove(id) }
        live[id]?.applyMute()
        if #available(macOS 15.4, *), !core.isPrivate { Extensions.shared.changed(id, .muted) }
    }

    func tab(_ item: Item, profile: String) -> WebTab {
        // A tab may be asked for several times before it is published below.
        if let t = existing(item.id) { return t }
        let t = WebTab(id: item.id, core: core, profile: profile, for: item.url)
        t.title = item.label
        t.url = item.url
        if item.isNote {
            t.loadNote(item)
        } else if let saved = asleep.removeValue(forKey: item.id) {
            t.web.interactionState = saved
            if t.web.url == nil, let u = item.url { t.load(u) }
        } else if let u = item.url {
            t.load(u)
        }
        // Publishing while SwiftUI is drawing is not allowed, so tell it afterwards.
        DispatchQueue.main.async { self.live[item.id] = t }
        pending[item.id] = t
        DispatchQueue.main.async { self.pending[item.id] = nil }
        return t
    }
    @ObservationIgnored private var pending: [String: WebTab] = [:]
    func existing(_ id: String) -> WebTab? { live[id] ?? pending[id] }

    func adopt(_ t: WebTab) { live[t.id] = t }

    func unload(_ id: String) {
        live[id]?.stop()
        live[id] = nil
        asleep[id] = nil
        sound(id, on: false)
        Media.shared.gone(id)
    }

    /// Puts one page to sleep right away.
    func rest(_ id: String) {
        guard let t = live[id] else { return }
        asleep[id] = t.web.interactionState
        t.stop()
        live[id] = nil
        Media.shared.gone(id)
    }
    /// Gives a tab a new page that starts at another address.
    func renew(_ id: String, at url: URL) {
        let old = live[id], shows = old?.window
        old?.stop()
        (live[id], pending[id], asleep[id]) = (nil, nil, nil)
        core.change {
            $0.items[id]?.tab?.url = url.absoluteString
            $0.items[id]?.tab?.title = ""
        }
        guard let item = core.state.items[id] else { return }
        let new = tab(item, profile: old?.profile ?? "default")
        new.window = shows
        live[id] = new
    }

    /// Puts pages to sleep as the core advises, and comes back when there may be more to do. Nothing runs in between.
    func trim(short: Bool = false) {
        for id in live.keys where core.state.items[id] == nil { unload(id) }
        for id in thumbnails.keys where core.state.items[id] == nil { thumbnails[id] = nil }
        later?.cancel()
        let seen = Set(core.windows.allObjects.flatMap { $0.shown.map(\.id) })
        let out = live.values.filter { !seen.contains($0.id) }
        if short { for tab in live.values { tab.dropBackPages() } }
        guard !out.isEmpty else { return }
        let favourites = Set(core.state.favorites.values.joined()), sharing = Dictionary(grouping: live.values, by: \.process).mapValues(\.count)
        let pages = out.map { t in
            PageRest.Page(
                id: t.id, memory: t.footprint / Double(sharing[t.process] ?? 1), hidden: max(0, Date().timeIntervalSince(t.lastShown)),
                isKept: favourites.contains(t.id), isBusy: !isIdle(t),
                hasBack: t.hasBackPages)
        }
        let plan = PageRest(pages, mode: core.state.settings.memory, installed: Double(ProcessInfo.processInfo.physicalMemory) / 1e6, short: short)
        for id in plan.back { live[id]?.dropBackPages() }
        later = Task {
            for id in plan.sleep {
                // Asking takes a moment, so check again afterwards.
                guard let t = live[id], await !t.holdsUnsentText(), !Task.isCancelled, live[id] === t, isIdle(t) else { continue }
                rest(id)
            }
            if !plan.sleep.isEmpty { Memory.giveBack() }
            // Pages that had to stay are asked again in a while.
            guard let next = plan.sleep.contains(where: { live[$0] != nil }) ? min(plan.next ?? 120, 120) : plan.next else { return }
            try? await Task.sleep(for: .seconds(next), tolerance: .seconds(max(1, next / 4)))
            if !Task.isCancelled { trim() }
        }
    }
    @ObservationIgnored private var later: Task<Void, Never>?
    private func isIdle(_ t: WebTab) -> Bool {
        // Some pages never finish loading. Out of sight, they get two minutes.
        (!t.loading || Date().timeIntervalSince(t.lastShown) > 120) && !playing.contains(t.id) && t.web.window == nil && t.web.cameraCaptureState == .none
            && t.web.microphoneCaptureState == .none
    }

    /// Small pictures for the hover preview, kept as compressed files because there may be hundreds.
    func thumbnail(_ id: String) -> NSImage? { thumbnails[id].flatMap(NSImage.init(data:)) }
}

enum Memory {
    /// Returns memory that was freed but is still held for reuse.
    static func giveBack() { DispatchQueue.global(qos: .utility).async { malloc_zone_pressure_relief(nil, 0) } }
}
