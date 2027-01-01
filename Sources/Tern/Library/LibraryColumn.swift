import SwiftUI
import TernCore
import UniformTypeIdentifiers

/// Closed tabs, history and downloads, in a column of their own at the far left of the window.
struct LibraryColumn: View {
    let win: WindowModel
    let core: Core
    private let downloads = Downloads.shared
    @State private var query = ""
    @State private var archive: [Archived] = []
    @State private var visits: [Visit] = []
    /// Pages that fit a description, though they do not have its words.
    @State private var recalled: [Visit] = []
    @State private var recalling: Task<Void, Never>?
    @FocusState private var searching: Bool
    /// Stays as it was while the column closes.
    @State private var last = LibraryTab.history
    private var tab: LibraryTab { win.library ?? last }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The window buttons sit at the left of this line.
            HStack(spacing: 2) {
                Spacer()
                ForEach(LibraryTab.allCases, id: \.self) { t in
                    Button {
                        win.library = t
                    } label: {
                        Image(systemName: t.symbol).font(.system(size: 13)).frame(width: 28, height: 26)
                            .background(.primary.opacity(t == tab ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 7)).opacity(t == tab ? 1 : 0.6).contentShape(
                                Rectangle())
                    }.buttonStyle(.plain).help(t.rawValue).accessibilityLabel(t.rawValue).accessibilityAddTraits(t == tab ? .isSelected : [])
                }
                IconButton(symbol: "xmark", help: "Close Library") {
                    win.library = nil
                    win.focusPage()
                }
            }.frame(height: 40)
            Text(tab.rawValue).font(.system(size: 17, weight: .semibold)).padding(.horizontal, 8).accessibilityAddTraits(.isHeader)
            if tab != .downloads {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).opacity(0.6)
                    TextField(tab == .history && PageMemory.isOn(core) ? "Find, or describe a page" : "Find in \(tab.rawValue)", text: $query).textFieldStyle(
                        .plain
                    ).font(.system(size: 13)).focused($searching)
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 11)).opacity(0.6)
                        }.buttonStyle(.plain).accessibilityLabel("Clear")
                    }
                }.padding(.horizontal, 10).frame(height: 30).background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    switch tab {
                    case .archive: archiveRows
                    case .history: historyRows
                    case .downloads: downloadRows
                    }
                }
            }.scrollIndicators(.never)
            if tab == .history, !visits.isEmpty { Button("Clear History…") { clearHistory() }.buttonStyle(.plain).font(.system(size: 12)).opacity(0.65) }
        }
        .padding(.horizontal, 10).padding(.bottom, 12)
        // A line keeps it apart from the sidebar, which has the same background.
        .overlay(alignment: .trailing) { Rectangle().fill(.primary.opacity(0.1)).frame(width: 1).padding(.vertical, 12) }
        .environment(\.colorScheme, win.space.palette.isPale && !core.isPrivate ? .light : .dark)
        .onAppear {
            begin()
            searching = true
        }
        .onChange(of: win.library) {
            if let t = win.library {
                last = t
                begin()
            }
        }
        .onChange(of: win.librarySearch) { if !win.librarySearch.isEmpty { begin() } }
        .onChange(of: query) { load() }
        .onChange(of: win.page?.url) { if tab == .history, query.isEmpty { load() } }
        .onChange(of: win.space.today) { if tab == .archive { load() } }
        .onExitCommand {
            win.library = nil
            win.focusPage()
        }
    }

    private func begin() {
        query = win.librarySearch
        win.librarySearch = ""
        load()
    }
    private func load() {
        switch tab {
        case .archive:
            let q = query.lowercased()
            archive = core.state.archive.filter { a in
                q.isEmpty || ([a.item] + a.inner).contains { ($0.label + ($0.tab?.url ?? "")).lowercased().contains(q) }
            }
        case .history:
            visits = core.history.find(query)
            recall()
        case .downloads: break
        }
    }

    /// Looks by meaning once the typing stops, unless the words themselves found plenty.
    private func recall() {
        recalling?.cancel()
        recalled = []
        PageMemory.catchUp(core)
        guard !core.isPrivate, query.count > 3, visits.count < 12 else { return }
        recalling = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let found = await core.recall(query)
            guard !Task.isCancelled else { return }
            recalled = found.filter { v in !visits.contains { $0.url == v.url } }
        }
    }

    @ViewBuilder private var archiveRows: some View {
        if archive.isEmpty { empty("Closed tabs are kept here.") }
        ForEach(archive) { a in
            line(
                icon: { a.item.isTab ? AnyView(SiteIcon(item: a.item)) : AnyView(Image(systemName: a.item.isFolder ? "folder" : "rectangle.split.2x1")) },
                title: a.item.label, detail: a.item.url?.host ?? "\(a.inner.count) items", at: a.at
            ) {
                win.restore(a.id)
            }
        }
    }

    @ViewBuilder private var historyRows: some View {
        if visits.isEmpty, recalled.isEmpty { empty(core.isPrivate ? "Private windows do not keep history." : "No pages found.") }
        ForEach(visits) { page($0) }
        if !recalled.isEmpty {
            Text("You May Mean").font(.system(size: 11, weight: .semibold)).opacity(0.6).padding(.horizontal, 8).padding(.top, visits.isEmpty ? 2 : 14).padding(
                .bottom, 2
            ).accessibilityAddTraits(.isHeader)
            ForEach(recalled) { page($0) }
        }
    }
    private func page(_ v: Visit) -> some View {
        line(
            icon: { AnyView(SiteIcon(url: URL(string: v.url))) }, title: v.title.isEmpty ? v.url : v.title,
            detail: URL(string: v.url)?.host ?? "", at: v.last
        ) {
            if let u = URL(string: v.url) { win.open(u, .foreground) }
        }
        .contextMenu {
            Button("Remove from History") {
                core.history.forget(v.url)
                if core === Core.shared { ICloudSync.shared.scheduleHistorySync() }
                load()
            }
        }
    }

    @ViewBuilder private var downloadRows: some View {
        if downloads.entries.isEmpty { empty("Files you download in this session appear here.") }
        ForEach(downloads.entries) { d in
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(for: .init(filenameExtension: d.file?.pathExtension ?? "") ?? .data)).resizable().frame(
                    width: 24, height: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(d.file?.lastPathComponent ?? "Preparing").font(.system(size: 13)).lineLimit(1)
                    if d.done {
                        Text(d.status).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        ProgressView(value: d.fraction).controlSize(.small)
                    }
                }
                Spacer(minLength: 0)
                if !d.done {
                    IconButton(symbol: "xmark", help: "Cancel") { downloads.cancel(d) }
                } else if let f = d.file, d.fraction >= 1 {
                    IconButton(symbol: "folder", help: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f]) }
                }
            }.padding(.horizontal, 8).frame(height: 48)
                .contentShape(Rectangle()).onTapGesture(count: 2) { if let f = d.file, d.fraction >= 1 { NSWorkspace.shared.open(f) } }
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 60)
    }

    private func line(icon: () -> AnyView, title: String, detail: String, at: Date, act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 10) {
                icon().frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13)).lineLimit(1)
                    HStack(spacing: 4) {
                        Text(detail).lineLimit(1)
                        Text("·")
                        Text(at, format: .relative(presentation: .named)).lineLimit(1).fixedSize()
                    }.font(.system(size: 11)).opacity(0.6)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 8).frame(height: 44).contentShape(Rectangle())
        }.buttonStyle(HoverRow())
    }

    private func clearHistory() {
        let a = NSAlert()
        a.messageText = "Clear history?"
        a.informativeText = "This cannot be undone. Tabs, the archive and logins are not affected."
        for title in ["Last Hour", "Everything", "Cancel"] { a.addButton(withTitle: title) }
        Task {
            switch await a.show(on: win.window) {
            case .alertFirstButtonReturn: core.history.clear(since: .now - 3600)
            case .alertSecondButtonReturn: core.history.clear()
            default: return
            }
            if core === Core.shared { ICloudSync.shared.scheduleHistorySync() }
            load()
        }
    }
}
