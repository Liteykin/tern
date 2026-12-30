import AppKit
import LocalAuthentication
import Security
import SwiftUI
import WebKit

/// What the page area shows about logins: accounts to choose from, or an offer to save one.
struct LoginCard: Equatable {
    enum Kind: Equatable {
        case choose([Login], canSuggest: Bool)
        case save(Login, isNew: Bool)
    }
    var kind: Kind
    var tab: String
    /// Under the field, in the window's coordinates.
    var at: CGPoint?
}

struct LoginCardView: View {
    let win: WindowModel
    let card: LoginCard
    var body: some View {
        Group {
            switch card.kind {
            case .choose(let all, let canSuggest):
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(all) { l in row("key.fill", l.user.isEmpty ? "No user name" : l.user, l.site) { Task { await Passwords.shared.fill(l, win) } } }
                    if canSuggest {
                        row("wand.and.stars", "Use a Strong Password", "Tern makes one and offers to save it") { Task { await Passwords.shared.suggest(win) } }
                    }
                }.padding(5).frame(width: 270)
            case .save(let l, let isNew):
                VStack(alignment: .leading, spacing: 12) {
                    Text(isNew ? "Save this login?" : "Update this password?").font(.system(size: 14, weight: .semibold))
                    Text(l.user.isEmpty ? l.site : "\(l.user) at \(l.site)").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                    HStack {
                        if isNew { Button("Never Here") { Passwords.shared.answer(win, save: false, never: l.site) } }
                        Spacer()
                        Button("Not Now") { Passwords.shared.answer(win, save: false) }
                        Button(isNew ? "Save" : "Update") { Passwords.shared.answer(win, save: true) }.buttonStyle(.borderedProminent)
                    }
                }.padding(16).frame(width: 320)
            }
        }
        .background(Surface(radius: 12)).shadow(color: .black.opacity(0.25), radius: 16, y: 6)
    }
    private func row(_ symbol: String, _ title: String, _ detail: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13))
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                }.lineLimit(1)
                Spacer(minLength: 0)
            }.padding(.horizontal, 9).frame(height: 42).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
