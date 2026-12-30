import AppKit
import TernCore
import WebKit

/// The functions in `BrowserFunction`, which also describes what each returns.
extension Assistant {
    private var core: Core { .shared }
    private var win: WindowModel { AppDelegate.shared.browserWindow(for: core).model }

    func perform(_ request: Door.Request) async throws -> JSON {
        let a = request.arguments
        func need(_ key: String) throws -> String {
            guard let text = a[key].string else { throw Oops("`\(key)` is missing.") }
            return text
        }
        switch request.function.name {
        case "overview": return overview()

        case "readPage":
            let tab = try await page(a)
            let script =
                switch a.format.string {
                case "html": "return document.documentElement.outerHTML"
                case "text": "return main().innerText"
                default: "return tidy(md(main()))"
                }
            return about(tab, ["text": .string(try await js(tab, script).string ?? "")])

        case "findElements":
            let tab = try await page(a)
            return try await js(
                tab, "return list(query, limit, hide)",
                ["query": .string(a.query.string ?? ""), "limit": .int(a.limit.int ?? 200), "hide": .bool(await holdsPassword(tab))])

        case "screenshot":
            let tab = try await page(a)
            guard await !holdsPassword(tab) else { throw Oops("This page holds a password, so no pictures of it until that is gone.") }
            return about(tab, ["picture": .string(try await picture(tab, full: a.full == true).base64EncodedString())])

        case "search": return .array(search(try need("in"), a.query.string ?? "", a.limit.int ?? 50))

        case "readNote":
            guard try item(try need("id")).isNote else { throw Oops("That is not a note.") }
            return .string(core.history.note(try need("id")))

        case "getSettings":
            let state = core.state
            return ["settings": try JSON(encoding: state.settings), "styles": try JSON(encoding: state.styles), "rules": try JSON(encoding: state.rules)]

        case "wait": return try await wait(a)
        case "open": return try await open(try need("address"), a)
        case "changeTabs": try await changeTabs(try need("action"), a)
        case "moveTabs": try moveTabs(to: try need("to"), a)
        case "changeSpace": return try changeSpace(a)
        case "changeFolder": return try await changeFolder(a)
        case "split": try split(a)

        case "click":
            let tab = try await page(a)
            try await click(tab, try need("ref"), double: a["double"] == true)
            return await after(tab)

        case "type":
            let tab = try await page(a)
            let now = try await js(
                tab, "return write(byRef(ref), text, add)", ["ref": .string(try need("ref")), "text": .string(try need("text")), "add": .bool(a.add == true)])
            guard a.submit == true else { return about(tab, ["value": now]) }
            try await press(tab, "Enter")
            return await after(tab)

        case "pressKey":
            let tab = try await page(a)
            for _ in 0..<min(50, max(1, a.times.int ?? 1)) { try await press(tab, try need("key")) }
            return await after(tab)

        case "scroll":
            let tab = try await page(a)
            return ["percent": try await js(tab, "return scrollIt(to, ref)", ["to": .string(a.to.string ?? "down"), "ref": .string(a.ref.string ?? "")])]

        case "writeNote": return ["id": .string(try writeNote(try need("text"), a))]
        case "media": return try await media(try need("action"))

        case "command":
            let name = try need("name")
            guard MainMenu.names.contains(name) else { throw Oops("There is no command “\(name)”. `search` in `commands` lists them.") }
            AppDelegate.shared.run(name, in: win, page: win.page)

        case "changeSettings": try changeSettings(a)
        case "runScript": return try await runScript(try need("code"), a)
        case "remove": try await remove(try need("what"), a.id.string, for: request.client)
        default: throw Oops("This version of Tern has no such function.")
        }
        return .null
    }

    // MARK: Finding things

    private func space(_ name: String?) throws -> Space {
        guard let name else { return win.space }
        guard let space = core.state.space(name) ?? core.state.spaces.first(where: { $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw Oops("There is no Space “\(name)”. `overview` lists them.")
        }
        return space
    }

    private func item(_ id: String) throws -> Item {
        guard let item = core.state.items[id] else { throw Oops("Nothing here has the id \(id). `overview` lists the ids.") }
        return item
    }

    private func ids(_ a: JSON) throws -> [String] {
        if let all = a.ids.array?.compactMap(\.string), !all.isEmpty { return try all.map { LittleTern.holding($0, in: core) == nil ? try item($0).id : $0 } }
        guard let selected = win.selectedID else { throw Oops("No tab is on screen, so give `ids`.") }
        return [selected]
    }

    /// The page an assistant means, once it has loaded.
    private func page(_ a: JSON) async throws -> WebTab {
        var tab = win.page
        if let id = a.tab.string {
            if let little = LittleTern.holding(id, in: core) {
                tab = little.tab
            } else {
                var item = try item(id)
                if item.isSplit, let first = item.children.first { item = try self.item(first) }
                guard !item.isFolder else { throw Oops("\(id) is a folder, not a tab.") }
                // The page must use the logins of the Space it lives in, whichever Space is on screen.
                tab = core.pool.tab(item, profile: core.state.space(showing: item.id)?.profile ?? win.space.profile)
                if tab?.window == nil { tab?.window = win }
            }
        }
        guard let tab else { throw Oops("No page is open. Use `open` first.") }
        await settle(tab, .seconds(10))
        return tab
    }

    // MARK: Looking

    private func overview() -> JSON {
        let w = win, shown = Set(w.shown.map(\.id)), state = core.state
        func describe(_ id: String) -> JSON? {
            guard let item = state.items[id] else { return nil }
            let title = item.isSplit && item.name == nil ? item.children.compactMap { state.items[$0]?.label }.joined(separator: " | ") : item.label
            let kind =
                switch item.kind {
                case .folder(let folder): folder.feed == nil ? "folder" : "feed"
                case .note(let note): note.board ? "easel" : "note"
                case .split: "split"
                case .tab: "tab"
                }
            var r: JSON = ["id": .string(id), "title": .string(title), "kind": .string(kind)]
            if let tab = item.tab { r.url = .string(tab.url) }
            if !item.children.isEmpty { r.items = .array(item.children.compactMap(describe)) }
            if shown.contains(id) { r.onScreen = true }
            if core.pool.playing.contains(id) { r.playing = true }
            if core.pool.muted.contains(id) { r.muted = true }
            return r
        }
        func list(_ ids: [String]) -> JSON { .array(ids.compactMap(describe)) }
        let spaces = state.spaces.map { s -> JSON in
            [
                "id": .string(s.id), "title": .string(s.title), "icon": .string(s.icon), "onScreen": .bool(s.id == w.spaceID),
                "favorites": list(state.favorites[s.profile] ?? []),
                "pinned": list(s.pinned), "tabs": list(s.today),
            ]
        }
        var r: JSON = ["spaces": .array(spaces)]
        if let page = w.page { r.page = about(page) }
        let little = LittleTern.open.filter { $0.tab.core === core }.map { about($0.tab) }
        if !little.isEmpty { r.little = .array(little) }
        return r
    }

    private func search(_ place: String, _ query: String, _ limit: Int) -> [JSON] {
        func fits(_ parts: String?...) -> Bool { query.isEmpty || parts.contains { $0?.localizedCaseInsensitiveContains(query) == true } }
        func entry(_ item: Item) -> JSON {
            var r: JSON = ["id": .string(item.id), "title": .string(item.label)]
            if let tab = item.tab { r.url = .string(tab.url) }
            return r
        }
        let found: [JSON] =
            switch place {
            case "tabs": core.state.items.values.filter { $0.isPage && fits($0.label, $0.tab?.url) }.sorted { $0.active > $1.active }.map(entry)
            case "history": core.history.find(query).map { ["title": .string($0.title), "url": .string($0.url)] }
            case "archive": core.state.archive.map(\.item).filter { fits($0.label, $0.tab?.url) }.map(entry)
            case "downloads":
                Downloads.shared.entries.filter { fits($0.file?.lastPathComponent) }.map {
                    ["title": .string($0.file?.lastPathComponent ?? ""), "file": .string($0.file?.path ?? ""), "status": .string($0.status)]
                }
            default: MainMenu.names.filter { fits($0, MainMenu.title($0)) }.map { ["name": .string($0), "title": .string(MainMenu.title($0))] }
            }
        return Array(found.prefix(max(1, limit)))
    }

    private func wait(_ a: JSON) async throws -> JSON {
        let tab = try await page(a), end = ContinuousClock.now + .seconds(min(30, max(0.1, a.seconds.double ?? 10)))
        repeat {
            // A page that is just changing cannot answer, which is no reason to give up.
            let script = "const now = document.body?.innerText || ''; return (!text || now.includes(text)) && (!gone || !now.includes(gone))"
            let isThere = try? await js(tab, script, ["text": .string(a.text.string ?? ""), "gone": .string(a.gone.string ?? "")])
            if isThere == true, !tab.loading, a.url.string.map({ tab.url?.absoluteString.contains($0) == true }) ?? true { return about(tab) }
            try await Task.sleep(for: .milliseconds(120))
        } while .now < end
        throw Oops("That did not happen in time. The page is “\(tab.title)”, \(tab.url?.absoluteString ?? "").")
    }

    // MARK: Opening and arranging

    private func open(_ address: String, _ a: JSON) async throws -> JSON {
        guard let url = core.resolve(address), ["http", "https"].contains(url.scheme) else { throw Oops("Only web addresses and searches can be opened.") }
        let place = a.where.string ?? "tab", space = try space(a.space.string), w = win
        if place == "little" {
            let tab = LittleTern.open(url, core: core).tab
            await settle(tab, .seconds(15))
            return about(tab)
        }
        if place == "here", let page = w.page {
            page.load(url)
            await settle(page, .seconds(15))
            return about(page)
        }
        let here = w.focusedItem?.id
        guard let id = core.change({ $0.openTab(url.absoluteString, in: space.id, select: place == "tab") }) else { throw Oops("That could not be opened.") }
        if place == "tab" || place == "here" {
            if space.id != w.spaceID { w.show(space: space.id) }
            w.select(id)
        }
        if place == "split" { if let here { w.join(here, id) } else { w.select(id) } }
        let tab = try await page(["tab": .string(id)])
        await settle(tab, .seconds(5))
        return about(tab)
    }

    private func changeTabs(_ action: String, _ a: JSON) async throws {
        let w = win
        if action == "restore" { return w.restore(a.ids[0].string) }
        for id in try ids(a) {
            if let little = LittleTern.holding(id, in: core) {
                switch action {
                case "show": little.window.bringForward()
                case "close": little.window.close()
                default: throw Oops("\(id) is a Little Tern. It can be shown or closed, and `command` with `keep` makes a tab of the one in front.")
                }
                continue
            }
            let item = try item(id), isKept = core.state.isKept(id)
            switch action {
            case "show":
                if let space = core.state.space(showing: id), space.id != w.spaceID { w.show(space: space.id) }
                w.select(id)
            case "close": if item.isFolder { core.change { $0.archive(id) } } else { w.close(id) }
            case "pin": if !isKept { core.change { $0.togglePin(id) } }
            case "unpin": if isKept { core.change { $0.togglePin(id) } }
            case "favorite":
                let profile = core.state.space(showing: id)?.profile ?? w.space.profile
                core.change { $0.move(id, to: .favorites(profile: profile), at: .max) }
            case "rename": core.change { $0.rename(id, to: a.value.string ?? "") }
            case "icon": core.change { $0.items[id]?.icon = a.value.string }
            case "mute", "unmute": if core.pool.muted.contains(id) != (action == "mute") { core.pool.toggleMute(id) }
            case "sleep": if !w.shown.contains(where: { $0.id == id }) { core.pool.unload(id) }
            default:
                let tab = try await page(["tab": .string(id)])
                switch action {
                case "reload": tab.reload()
                case "back": tab.web.goBack()
                case "forward": tab.web.goForward()
                case "stop": tab.web.stopLoading()
                default:
                    guard let home = item.tab?.home.flatMap({ URL(string: $0) }) else { throw Oops("Only pinned tabs have a page of their own to return to.") }
                    tab.load(home)
                }
                _ = await after(tab)
            }
        }
    }

    private func moveTabs(to list: String, _ a: JSON) throws {
        let space = try space(a.space.string), all = try ids(a), target: Place
        switch list {
        case "today": target = .today(space: space.id)
        case "pinned": target = .pinned(space: space.id)
        case "favorites": target = .favorites(profile: space.profile)
        default:
            guard let id = a.folder.string, try item(id).isFolder else { throw Oops("`folder` must be a folder’s id.") }
            target = .folder(id)
        }
        for (n, id) in all.enumerated() {
            guard core.change({ $0.move(id, to: target, at: (a.index.int ?? 0) + n) }) else {
                throw Oops("“\(try item(id).label)” cannot go there. Folders are pinned, and favourites are single tabs.")
            }
        }
    }

    private func changeSpace(_ a: JSON) throws -> JSON {
        var custom: Theme?
        if let colors = a.colors.array {
            let mixed = colors.compactMap { $0.string.flatMap { Int($0.replacing("#", with: ""), radix: 16) } }
            guard mixed.count == 2 else { throw Oops("`colors` takes two colours, such as ['#335566', '#223344'].") }
            custom = Theme(top: mixed[0], bottom: mixed[1])
        }
        if a.action == "add" {
            let new = Space(
                title: a.title.string ?? "New Space", icon: a.icon.string ?? "circle", tint: core.state.spaces.count % 10, custom: custom,
                profile: a.separateLogins == true ? UUID().uuidString : "default")
            core.change { _ = $0.add(new) }
            win.show(space: new.id)
            return ["id": .string(new.id)]
        }
        guard let name = a.space.string else { throw Oops("`space` is missing.") }
        let space = try space(name)
        if a.action == "show" {
            win.show(space: space.id)
        } else {
            core.change {
                $0.edit(space: space.id) {
                    $0.title = a.title.string ?? $0.title
                    $0.icon = a.icon.string ?? $0.icon
                    $0.custom = custom ?? $0.custom
                }
            }
        }
        return ["id": .string(space.id)]
    }

    private func changeFolder(_ a: JSON) async throws -> JSON {
        guard a.action == "add" else {
            guard let id = a.id.string, try item(id).isFolder else { throw Oops("That is not a folder.") }
            core.change { $0.items[id]?.folder?.open = a.action == "open" }
            return ["id": .string(id)]
        }
        let space = try space(a.space.string)
        guard let id = core.change({ $0.newFolder(a.name.string ?? "New Folder", in: space.id, feed: a.feed.string) }) else {
            throw Oops("The folder could not be added.")
        }
        var r: JSON = ["id": .string(id)]
        if a.feed.string != nil {
            await Feeds.shared.refresh(id, in: core)
            if let trouble = Feeds.shared.trouble[id] { r.problem = .string(trouble) }
        }
        return r
    }

    private func split(_ a: JSON) throws {
        let all = try ids(a), w = win
        if a.separate == true { return core.change { state in for other in all { state.unsplit(other) } } }
        guard (2...BrowserState.mostPanes).contains(all.count) else { throw Oops("Give two to four ids.") }
        w.select(all[0])
        for other in all.dropFirst() { w.join(all[0], other, stacked: a.stacked == true) }
        guard all.allSatisfy({ id in w.shown.contains { $0.id == id } }) else {
            throw Oops("These could not all be shown together. Favourites open on their own.")
        }
    }

    // MARK: Notes, media and settings

    private func writeNote(_ words: String, _ a: JSON) throws -> String {
        func escaped(_ text: Substring) -> String { String(text).replacing("&", with: "&amp;").replacing("<", with: "&lt;") }
        let isHTML = words.contains("</") || words.contains("<br")
        let html =
            isHTML ? words : words.split(separator: "\n", omittingEmptySubsequences: false).map { "<p>\($0.isEmpty ? "<br>" : escaped($0))</p>" }.joined()

        let space = try space(a.space.string)
        guard let id = try a.id.string.map({ try item($0).id }) ?? core.change({ $0.newNote(in: space.id) }), try item(id).note?.board == false else {
            throw Oops("That is not a written note.")
        }
        let whole = (a.add == true ? core.history.note(id) : "") + html
        let plain = whole.replacing(/<\/(p|div|h[1-6]|li)>|<br/) { "\n\($0.output.0)" }.replacing(/<[^>]*>/, with: "")
        let title = plain.split(separator: "\n").first?.replacing("&lt;", with: "<").replacing("&amp;", with: "&").trimmingCharacters(in: .whitespaces) ?? ""
        core.setNote(id, whole, title: String(title.prefix(80)))
        // An open note still shows the old text, so show it again.
        if let tab = core.pool.existing(id), let item = core.state.items[id] { tab.loadNote(item) }
        return id
    }

    private func media(_ action: String) async throws -> JSON {
        let media = Media.shared
        switch action {
        case "toggle": media.press(.toggle)
        case "next": media.press(.next)
        case "previous": media.press(.previous)
        case "float": guard let page = win.page, await page.pip() else { throw Oops("There is no video to float on this page.") }
        default: break
        }
        if action != "status" { try await Task.sleep(for: .milliseconds(200)) }
        return media.source == nil ? .null : ["playing": .bool(media.isPlaying), "title": .string(media.track.title), "artist": .string(media.track.artist)]
    }

    private func changeSettings(_ a: JSON) throws {
        if let new = a.settings.object {
            var all = try JSON(encoding: core.state.settings)
            for (key, value) in new {
                guard all.object?[key] != nil else { throw Oops("There is no setting “\(key)”. `getSettings` lists them.") }
                guard !["assistants", "save_passwords", "download_folder"].contains(key) else {
                    throw Oops("Only the user can change “\(key)”, in Tern’s Settings.")
                }
                all[key] = value
            }
            guard let settings = try? all.decode(BrowserSettings.self) else {
                throw Oops("One of these values is not of the kind its setting takes. `getSettings` shows examples.")
            }
            core.save(settings)
        }
        if a.style.object != nil {
            guard let host = a.style.host.string, let css = a.style.css.string else { throw Oops("`style` needs `host` and `css`.") }
            core.save(SiteStyle(host: host, css: css, on: a.style.on.bool ?? true))
        }
        if let rules = a.rules.array {
            let new = try rules.map { rule in
                guard let text = rule.text.string else { throw Oops("Each rule needs `text` and `space`.") }
                return LinkRule(text: text, space: try space(rule.space.string ?? "").id)
            }
            core.change { $0.rules = new }
        }
    }

    private func remove(_ what: String, _ id: String?, for client: String) async throws {
        let space = what == "space" ? try space(id ?? "") : nil
        if space != nil, core.state.spaces.count < 2 { throw Oops("The last Space cannot be deleted.") }
        if what == "page", id == nil { throw Oops("`id` must be the page’s address.") }
        let name =
            switch what {
            case "page": "this page from your history"
            case "history": "all of your history"
            case "archive": "your whole archive"
            default: "the Space “\(space?.title ?? "")” and its tabs"
            }
        let answer = await confirm("Let “\(client)” delete \(name)?", (what == "page" ? "\(id ?? "")\n\n" : "") + "This cannot be undone.", "Delete", nil)
        guard answer == .yes else { throw Oops("The user did not allow this.") }
        switch what {
        case "page": core.history.forget(id ?? "")
        case "history": core.history.clear()
        case "archive": core.change { $0.archive = [] }
        default: if let space { core.change { $0.removeSpace(space.id) } }
        }
    }

    private func runScript(_ code: String, _ a: JSON) async throws -> JSON {
        let tab = try await page(a)
        guard await !holdsPassword(tab) else { throw Oops("This page holds a password, so no scripts until that is gone.") }
        tab.isScripted = true
        let arguments = a.args.object?.mapValues(\.bridged) ?? [:]
        let value = try await Self.explained { try await tab.web.callAsyncJavaScript(code, arguments: arguments, in: nil, contentWorld: .page) }
        guard JSONSerialization.isValidJSONObject([value ?? NSNull()]) else { throw Oops("That gave something that cannot be passed on. Return plain values.") }
        return JSON(bridging: value)
    }
}
