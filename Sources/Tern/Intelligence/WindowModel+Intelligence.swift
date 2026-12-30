import AppKit
import SwiftUI
import TernCore
import WebKit

/// What the Mac's own model does for a window.
extension WindowModel {
    /// Answers a question about the page, or sums it up when there is no question.
    func ask(_ question: String?) {
        guard let web = page?.web else { return }
        answer(titled: question ?? "Summary") { show in
            let text = await web.words
            // A page that is mostly drawn has little text, so the model looks at it instead.
            let picture = text.count < 200 && Intelligence.seesPictures ? try? await web.takeSnapshot(configuration: nil) : nil
            if let question {
                try await Intelligence.ask(question, about: text, picture: picture, show: show)
            } else {
                try await Intelligence.summarize(text, picture: picture, show: show)
            }
        }
    }

    /// Says what the picture at a point in the page shows. It uses what is on screen, so nothing is loaded again.
    func describePicture(at p: NSPoint) {
        guard let web = page?.web else { return }
        answer(titled: "What This Picture Shows") { show in
            let zoom = web.pageZoom * web.magnification
            let found =
                try await web.callAsyncJavaScript(
                    """
                    const e = document.elementsFromPoint(x, y).find(e => /^(IMG|CANVAS|VIDEO|svg)$/i.test(e.tagName) || getComputedStyle(e).backgroundImage.includes('url('));
                    if (!e) return null;
                    const r = e.getBoundingClientRect(), left = Math.max(0, r.left), top = Math.max(0, r.top);
                    return { caption: e.alt || e.ariaLabel || e.title || '', area: [left, top, Math.min(innerWidth, r.right) - left, Math.min(innerHeight, r.bottom) - top] };
                    """, arguments: ["x": p.x / zoom, "y": p.y / zoom], in: nil, contentWorld: .defaultClient) as? [String: Any]
            guard let found, let a = found["area"] as? [Double], a.count == 4, a[2] > 4, a[3] > 4 else { return show("There is no picture here.") }
            let c = WKSnapshotConfiguration()
            c.rect = CGRect(x: a[0] * zoom, y: a[1] * zoom, width: a[2] * zoom, height: a[3] * zoom)
            try await Intelligence.describe(web.takeSnapshot(configuration: c), caption: found["caption"] as? String ?? "", show: show)
        }
    }

    private func answer(titled title: String, _ job: @escaping (@escaping (String) -> Void) async throws -> Void) {
        guard Intelligence.isReady else { return say("This needs Apple Intelligence, on macOS 26 or later") }
        asking?.cancel()
        finding = true
        answer = Answer(title: title)
        asking = Task {
            let show: (String) -> Void = { if !Task.isCancelled { self.answer?.text = $0 } }
            do { try await job(show) } catch { show("The Mac’s model could not answer this.") }
            if !Task.isCancelled { answer?.busy = false }
        }
    }
    func stopAsking() {
        asking?.cancel()
        answer = nil
    }

    /// Opens the history with these words, as if they had been typed there.
    func search(_ text: String) {
        librarySearch = text
        library = .history
    }

    // MARK: Tidy tabs

    /// Whether sorting is worth offering.
    var canTidy: Bool { !core.isPrivate && Intelligence.isReady && space.today.count > 5 }

    /// Sorts the unpinned tabs into folders by subject. Tabs that share theirs with no other stay where they are.
    func tidyTabs() {
        guard Intelligence.isReady else { return say("This needs Apple Intelligence, on macOS 26 or later") }
        let home = spaceID, before = space.today, tabs = before.compactMap { core.state.items[$0] }.filter(\.isTab)
        guard tabs.count > 2, !isTidying else { return say("There are too few tabs to sort") }
        isTidying = true
        Task {
            defer { isTidying = false }
            // Long lists are read in parts. The subjects are broad enough to match between them.
            var sorted: [(name: String, ids: [String])] = []
            for start in stride(from: 0, to: tabs.count, by: 25) {
                let part = Array(tabs[start..<min(start + 25, tabs.count)])
                guard let subjects = await Intelligence.subjects(of: part.map { "\($0.label) — \($0.url?.host ?? "")" }) else {
                    return say("The Mac’s model could not sort these tabs")
                }
                for (tab, name) in zip(part, subjects) where !name.isEmpty {
                    if let n = sorted.firstIndex(where: { $0.name == name }) { sorted[n].ids.append(tab.id) } else { sorted.append((name, [tab.id])) }
                }
            }
            // Tabs closed or moved in the meantime are left alone.
            let still = Set(core.state.space(home)?.today ?? [])
            let groups = sorted.map { ($0.name, $0.ids.filter(still.contains)) }.filter { $0.1.count > 1 }
            guard !groups.isEmpty else { return say("These tabs have little in common") }
            var folders: [String] = []
            for (name, ids) in groups {
                guard let f = core.change({ $0.newFolder(name, in: home) }) else { continue }
                folders.append(f)
                for (n, id) in ids.enumerated() { core.change { $0.move(id, to: .folder(f), at: n) } }
            }
            untidy = (before, folders)
            say("Sorted into \(folders.count) folder\(folders.count == 1 ? "" : "s")")
            Task {
                try? await Task.sleep(for: .seconds(20))
                if untidy?.folders == folders { untidy = nil }
            }
        }
    }

    /// Puts sorted tabs back where they were. Folders that were filled further in the meantime stay.
    func untidyTabs() {
        guard let u = untidy, let first = u.folders.first, let home = core.state.spaces.first(where: { $0.pinned.contains(first) }) else { return untidy = nil }
        untidy = nil
        let sorted = Set(u.folders.flatMap { core.state.items[$0]?.children ?? [] })
        for (n, id) in u.order.enumerated() where sorted.contains(id) { core.change { $0.move(id, to: .today(space: home.id), at: n) } }
        for f in u.folders where core.state.items[f]?.children.isEmpty == true { core.change { $0.discard(f) } }
    }
}

extension WKWebView {
    /// The text of the page, from the part it marks as its own where there is one.
    var words: String {
        get async {
            (try? await callAsyncJavaScript(
                "return (document.querySelector('main, article') || document.body).innerText", arguments: [:], in: nil, contentWorld: .defaultClient) as? String)
                ?? ""
        }
    }
}
