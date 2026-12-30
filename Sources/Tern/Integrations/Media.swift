import AppKit
import EventKit
import TernCore
import WebKit

/// What is playing, from a tab or from the Music and Spotify apps. Both report changes, so nothing is polled.
@MainActor @Observable final class Media {
    static let shared = Media()
    enum Source: Equatable {
        case tab(String)
        case app(String)
    }
    struct Track: Equatable, Decodable {
        var title = ""
        var artist = ""
        var art: String?
        var skips = false
        var video = false
    }
    static let apps = ["com.apple.Music": "Music", "com.spotify.client": "Spotify"]

    private(set) var source: Source?
    private(set) var track = Track()
    private(set) var isPlaying = false
    @ObservationIgnored private(set) weak var core: Core?
    @ObservationIgnored private var listening = false
    private let scripts = DispatchQueue(label: "tern.media")

    func listen(_ on: Bool) {
        let all = DistributedNotificationCenter.default()
        if !on {
            all.removeObserver(self)
            listening = false
            if case .app = source { clear() }
            return
        }
        guard !listening else { return }
        listening = true
        for name in ["com.apple.Music.playerInfo", "com.spotify.client.PlaybackStateChanged"] {
            all.addObserver(self, selector: #selector(heard), name: .init(name), object: nil, suspensionBehavior: .deliverImmediately)
        }
    }

    @objc private func heard(_ n: Notification) {
        app(n.name.rawValue.hasPrefix("com.spotify") ? "com.spotify.client" : "com.apple.Music", n.userInfo ?? [:])
    }

    func app(_ id: String, _ info: [AnyHashable: Any]) {
        let on = info["Player State"] as? String == "Playing"
        // A paused app does not push aside a tab that is playing.
        guard on || source == .app(id) else { return }
        if info["Player State"] as? String == "Stopped" { return clear() }
        source = .app(id)
        isPlaying = on
        track = Track(title: info["Name"] as? String ?? "", artist: info["Artist"] as? String ?? "", skips: true)
    }

    func tab(_ id: String, on: Bool, core: Core) {
        guard on || source == .tab(id) else { return }
        source = .tab(id)
        self.core = core
        isPlaying = on
        if on { refresh(id) }
    }

    /// Reads the title again, for sites that move to the next song without a pause.
    func refresh(_ id: String) {
        guard source == .tab(id), let web = core?.page(id)?.web else { return }
        web.callAsyncJavaScript(Self.reader, arguments: ["next": Self.next], in: nil, in: .defaultClient) { [weak self] r in
            guard let self, self.source == .tab(id), let text = try? r.get() as? String,
                let t = try? JSONDecoder().decode(Track.self, from: Data(text.utf8))
            else { return }
            if t != self.track { self.track = t }
        }
    }

    func gone(_ id: String) { if source == .tab(id) { clear() } }
    func clear() {
        source = nil
        isPlaying = false
        track = Track()
    }

    enum Press: String {
        case toggle = "playpause"
        case next = "next track"
        case previous = "previous track"
    }
    func press(_ p: Press) {
        switch source {
        case .app(let id):
            let script = "tell application id \"\(id)\" to \(p.rawValue)"
            scripts.async { NSAppleScript(source: script)?.executeAndReturnError(nil) }
        case .tab(let id):
            guard let web = core?.page(id)?.web else { return }
            let button = p == .next ? Self.next : p == .previous ? Self.previous : ""
            web.callAsyncJavaScript(
                p == .toggle ? Self.toggle : "document.querySelector(button)?.click()", arguments: ["button": button], in: nil, in: .defaultClient
            ) { [weak self] _ in
                self?.refresh(id)
            }
        case nil: break
        }
    }

    // Skipping has no web standard a browser can call, so these press the site's own buttons:
    // Spotify, YouTube, YouTube Music and SoundCloud.
    private static let next = "[data-testid=control-button-skip-forward], .ytp-next-button, ytmusic-player-bar .next-button, .skipControl__next"
    private static let previous = "[data-testid=control-button-skip-back], .ytp-prev-button, ytmusic-player-bar .previous-button, .skipControl__previous"
    private static let reader = """
        const m = navigator.mediaSession?.metadata;
        return JSON.stringify({ title: m?.title || document.title, artist: m?.artist || location.hostname.replace(/^www\\./, ''),
          art: m?.artwork?.[m.artwork.length - 1]?.src || null, skips: !!document.querySelector(next),
          video: [...document.querySelectorAll('video')].some(v => v.videoWidth > 0) });
        """
    private static let toggle = """
        const all = [...document.querySelectorAll('video,audio')], on = all.filter(m => !m.paused && !m.ended);
        if (on.length) { window.ternHeld = on; on.forEach(m => m.pause()); }
        else if (all.length) { (window.ternHeld || all.slice(0, 1)).forEach(m => m.play()); }
        else { document.querySelector('[data-testid=control-button-playpause]')?.click(); }
        """
}

extension WebTab {
    /// Floats the page's largest video over other windows, or puts it back.
    func pip(_ want: Bool? = nil) async -> Bool {
        let script = """
            const v = [...document.querySelectorAll('video')].filter(v => v.videoWidth > 0 && v.webkitSupportsPresentationMode?.('picture-in-picture'))
              .sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight)[0];
            if (!v) return false;
            const on = v.webkitPresentationMode === 'picture-in-picture', to = want === null ? !on : want;
            if (to && want !== null && (v.paused || v.muted)) return false;
            if (to !== on) v.webkitSetPresentationMode(to ? 'picture-in-picture' : 'inline');
            return true;
            """
        return (try? await web.callAsyncJavaScript(script, arguments: ["want": want.map { $0 as Any } ?? NSNull()], in: nil, contentWorld: .defaultClient))
            as? Bool ?? false
    }
}
