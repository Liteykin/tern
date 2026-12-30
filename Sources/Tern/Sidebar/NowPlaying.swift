import SwiftUI
import TernCore
import UniformTypeIdentifiers

/// What is playing out of sight, with its controls.
struct NowPlaying: View {
    let win: WindowModel
    let core: Core
    private let media = Media.shared
    @State private var hover = false

    private var show: Bool {
        switch media.source {
        case .tab(let id): media.core === core && !win.shown.contains { $0.id == id }
        case .app: !core.isPrivate
        case nil: false
        }
    }
    var body: some View {
        if show {
            HStack(spacing: 8) {
                Button {
                    win.goToMedia()
                } label: {
                    HStack(spacing: 8) {
                        cover.frame(width: 30, height: 30).clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(media.track.title).font(.system(size: 12, weight: .medium))
                            Text(media.track.artist).font(.system(size: 11)).opacity(0.65)
                        }.lineLimit(1)
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Now playing, \(media.track.title)")
                HStack(spacing: 0) {
                    if hover, media.track.skips { IconButton(symbol: "backward.fill", help: "Previous") { media.press(.previous) } }
                    IconButton(symbol: media.isPlaying ? "pause.fill" : "play.fill", help: media.isPlaying ? "Pause" : "Play") { media.press(.toggle) }
                    if media.track.skips { IconButton(symbol: "forward.fill", help: "Next") { media.press(.next) } }
                    if hover, !media.isPlaying { IconButton(symbol: "xmark", help: "Hide") { withAnimation(.snappy(duration: 0.18)) { media.clear() } } }
                }
            }
            .padding(.leading, 7).padding(.trailing, 3).frame(height: 44)
            .background(.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 11))
            .onHover { hover = $0 }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
    @ViewBuilder private var cover: some View {
        if case .app(let id) = media.source, let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable()
        } else if let art = media.track.art, art.hasPrefix("https://"), let u = URL(string: art) {
            AsyncImage(url: u) {
                $0.resizable().scaledToFill()
            } placeholder: {
                Color.primary.opacity(0.1)
            }
        } else if case .tab(let id) = media.source {
            SiteIcon(item: core.state.items[id], size: 22)
        }
    }
}

struct MeetingChip: View {
    private let agenda = Agenda.shared
    var body: some View {
        if let m = agenda.next {
            HStack(spacing: 8) {
                Image(systemName: m.link == nil ? "calendar" : "video.fill").font(.system(size: 12)).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(m.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    // Redrawn once a minute, and only while there is a meeting to show.
                    TimelineView(.everyMinute) { t in Text(Self.when(m, t.date)).font(.system(size: 11)).opacity(0.65) }
                }
                Spacer(minLength: 0)
                if let l = m.link {
                    Button("Join") { AppDelegate.shared.openFromOutside(l) }.buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 11).frame(height: 26).background(.primary.opacity(0.2), in: Capsule())
                }
            }
            .padding(.leading, 9).padding(.trailing, 7).frame(height: 44)
            .background(.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 11))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
    static func when(_ m: Meeting, _ now: Date) -> String {
        let n = Int((m.start.timeIntervalSince(now) / 60).rounded(.up))
        return n > 0 ? "In \(n) min" : n == 0 ? "Starting now" : "Started \(-n) min ago"
    }
}
