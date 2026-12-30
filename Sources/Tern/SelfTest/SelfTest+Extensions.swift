import AppKit
import SwiftUI
import TernCore
import UserNotifications
import WebKit

/// Extensions: from the stand-in store to every feature Tern adds to WebKit's.
@available(macOS 15.4, *)
extension SelfTest {
    func extensions() async {
        let all = Extensions.shared, core = Core.shared, samples = URL(filePath: ProcessInfo.processInfo.environment["TERN_TEST_EXTENSIONS"] ?? "")
        let site = "http://localhost:\(base)"
        AppDelegate.shared.newWindow(nil)
        let w = AppDelegate.shared.current ?? AppDelegate.shared.browserWindow(for: core).model
        func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func ready(_ t: WebTab?) async { for _ in 0..<60 where t?.loading != false || t?.web.url == nil { await pause(50) } }
        /// Runs a script in a page and gives what it returns, or the words of its error.
        func ask(_ t: WebTab?, _ js: String) async -> JSON {
            guard let web = t?.web else { return "no page" }
            let safe = "try { return await (async () => { \(js) })() ?? null } catch (e) { return 'error: ' + (e?.message ?? e) }"
            // JavaScript has only one kind of number.
            func whole(_ v: JSON) -> JSON {
                switch v {
                case .double(let d) where d == d.rounded() && abs(d) < 1e15: .int(Int(d))
                case .array(let all): .array(all.map(whole))
                case .object(let all): .object(all.mapValues(whole))
                default: v
                }
            }
            do { return whole(JSON(bridging: try await web.callAsyncJavaScript(safe, arguments: [:], in: nil, contentWorld: .page))) } catch {
                return .string("failed: \(error)")
            }
        }
        func expect(_ what: String, _ got: JSON, _ ok: Bool) async {
            await check(what, ok)
            if !ok { print("       got", String(got.description.prefix(400))) }
        }

        // MARK: Adding

        var questions: [String] = []
        all.answers = { a in
            questions.append(a.messageText + " " + a.informativeText)
            return false
        }
        let listing = ExtensionShop.Listing(.chrome, ExtensionMakerID.chrome)
        var isRefused = false
        do { isRefused = try await all.add(listing) == nil } catch { print("       ", error) }
        await check(
            "store: a no adds nothing",
            isRefused && all.all.isEmpty && questions.first?.contains("Read and change everything on 127.0.0.1 and localhost") == true)
        await check("store: the question says what will not work", questions.first?.contains("will not work in Tern:\n•  Steer pages") == true)
        all.answers = { a in
            questions.append(a.messageText + " " + a.informativeText)
            return true
        }
        do { try await all.add(listing) } catch { print("       ", error.localizedDescription, error) }
        guard let a = all[listing] else {
            await check("store: an extension is added", false)
            return finish()
        }
        await check("store: an extension is added", a.isRunning && a.name == "Tern test extension" && a.id == listing.id)
        await check("store: nothing about it is wrong for WebKit", a.context?.errors.isEmpty == true)
        for e in a.context?.errors ?? [] { print("       ", e.localizedDescription) }
        await check("store: its button is in the sidebar", a.record.isPinned)
        var wrong = ""
        do { try await all.add(.init(.chrome, String(repeating: "b", count: 32))) } catch { wrong = error.localizedDescription }
        await check("store: a package with another ID is refused", wrong.contains("does not belong") && all.all.count == 1)
        do { try await all.add(.init(.chrome, String(repeating: "c", count: 32))) } catch { wrong = error.localizedDescription }
        await check("store: one that is not there is reported", wrong.contains("no version") && all.all.count == 1)

        // MARK: Its pages

        w.open(URL(string: "chrome-extension://\(a.id)/bench.html")!, .foreground)
        await pause(200)
        await ready(w.page)
        let bench = w.page
        await check("pages: one opens in a tab", bench?.title == "Workbench" && bench?.guest == a.id)
        func run(_ js: String) async -> JSON { await ask(bench, js) }
        func heard(_ name: String) async -> [JSON] {
            for _ in 0..<30 {
                let seen = await run("return chrome.runtime.sendMessage({ ask: 'seen' })").array?.filter { $0[0].string == name } ?? []
                if !seen.isEmpty { return seen }
                await pause(100)
            }
            return []
        }
        await expect("pages: the ID is the store's", await run("return chrome.runtime.id"), await run("return chrome.runtime.id") == .string(a.id))
        let background = await run("return chrome.runtime.sendMessage({ ask: 'inner' })")
        await expect("background: it runs with the scripts it imports", background, background == "loaded")
        let installed = await heard("installed")
        await expect("background: it hears that it was installed", .array(installed), installed.map { $0[1] } == [true])

        // MARK: Features

        let there = await run(
            "return ['notifications','history','bookmarks','downloads','sidePanel','identity','topSites','sessions','idle','search','tts','browsingData','management','tabGroups','proxy','privacy','userScripts','readingList','debugger'].filter(k => !chrome[k])"
        )
        await expect("features: everything it asked for is there", there, there == [])
        let notThere = await run("return ['power', 'gcm', 'fontSettings', 'tabCapture'].filter(k => chrome[k])")
        await expect("features: what it did not ask for is not", notThere, notThere == [])
        let sneaked = await run("return (await chrome.runtime.sendNativeMessage('tern', { call: 'power.requestKeepAwake', args: ['system'] })).error")
        await expect("features: nor by asking Tern behind the bridge’s back", sneaked, sneaked.string?.contains("permission") == true)
        let lastError = await run("return chrome.runtime.sendMessage({ ask: 'error' })")
        await expect("features: failures reach callbacks as in Chrome", lastError, lastError.string?.contains("required properties") == true)
        let same = await run("return new Promise(r => chrome.history.search({ text: 'nothing like it' }, r))")
        await expect("features: callbacks work as well as promises", same, same == [])
        let refusal = await run("await chrome.debugger.attach({ tabId: 1 }, '1.3')")
        await expect("features: what cannot work says so", refusal, refusal.string?.contains("not available") == true)

        // History
        w.open(URL(string: site + "/second.html")!, .background)
        let visits = await heard("history.onVisited")
        await expect("history: it hears of pages, asleep or not", .array(visits), visits.last?[1].url.string == site + "/second.html")
        let found = await run("return (await chrome.history.search({ text: 'second' })).map(v => v.url)")
        await expect("history: it searches", found, found == [.string(site + "/second.html")])
        _ = await run("await chrome.history.deleteUrl({ url: '\(site)/second.html' })")
        await check("history: it deletes", core.history.page(site + "/second.html") == nil)

        _ = await run("window.heard = []; chrome.history.onVisited.addListener(v => heard.push(v.url))")
        await pause(300)
        w.open(URL(string: site + "/second.html?hear")!, .background)
        var direct: JSON = .null
        for _ in 0..<30 where direct.array?.isEmpty != false {
            await pause(100)
            direct = await run("return heard")
        }
        await expect("history: a page that is open hears of it as well", direct, direct == [.string(site + "/second.html?hear")])

        // Bookmarks
        let mark = await run(
            "const f = await chrome.bookmarks.create({ title: 'Boats' }); const b = await chrome.bookmarks.create({ parentId: f.id, title: 'Ferry', url: 'http://localhost/ferry' }); return [f.id, b.id, b.parentId]"
        )
        await expect(
            "bookmarks: a folder and a pinned tab", mark,
            mark[0].string.map { core.state.items[$0]?.children == [mark[1].string ?? ""] && core.state.spaces[0].pinned.contains($0) } == true)
        let tree = await run(
            "const find = (n, t) => n.title === t ? n : (n.children ?? []).map(c => find(c, t)).find(Boolean); return find((await chrome.bookmarks.getTree())[0], 'Boats').children[0].url"
        )
        await expect("bookmarks: the tree holds them", tree, tree == "http://localhost/ferry")
        let made = await heard("bookmarks.onCreated")
        await expect("bookmarks: it hears of new ones", .array(made), made.contains { $0[1] == mark[1] })
        let searched = await run("return (await chrome.bookmarks.search('ferry')).length")
        await expect("bookmarks: it searches", searched, searched == 1)
        _ = await run("await chrome.bookmarks.removeTree('\(mark[0].string ?? "")')")
        await check(
            "bookmarks: what it removes goes to the archive", core.state.items[mark[0].string ?? ""] == nil && core.state.archive.first?.item.name == "Boats")

        // Tabs, groups and windows
        let grouped = await run(
            "const t = await chrome.tabs.create({ url: '\(site)/second.html?group', active: false }); const g = await chrome.tabs.group({ tabIds: t.id }); return [g, (await chrome.tabGroups.update(g, { title: 'Gulls' })).title, t.id, (await chrome.tabs.query({ groupId: g })).map(t => t.id)]"
        )
        let folder = core.state.items.values.first { $0.name == "Gulls" }
        await expect("tabs: a group becomes a folder", grouped, grouped[1] == "Gulls" && grouped[3] == [grouped[2]] && folder?.children.count == 1)
        let shut = await run(
            "await chrome.tabs.remove(\(grouped[2].int ?? 0)); return (await chrome.tabs.query({})).some(t => t.id === \(grouped[2].int ?? 0))")
        await expect("tabs: a tab in a folder is put away and stays", shut, folder.map { core.state.items[$0.id]?.children.count == 1 } == true)
        let query = await run(
            "const [t] = await chrome.tabs.query({ active: true, currentWindow: true }); return [t.title, t.url, t.active, t.status, t.groupId]")
        await expect("tabs: the tab in front is known", query, query[0] == "Workbench" && query[2] == true && query[3] == "complete" && query[4] == -1)
        let many = await run("return (await chrome.tabs.query({})).length")
        await expect("tabs: so are all others", many, many.int == core.state.pagesInOrder.count)
        let zoom = await run(
            "const [t] = await chrome.tabs.query({ active: true, currentWindow: true }); await chrome.tabs.setZoom(t.id, 1.5); return chrome.tabs.getZoom(t.id)"
        )
        await expect("tabs: zoom", zoom, zoom.double == 1.5 && bench?.web.pageZoom == 1.5)
        bench?.web.pageZoom = 1
        let background2 = await run("const t = await chrome.tabs.create({ url: '\(site)/second.html?rest', active: false }); return t.id")
        for _ in 0..<40 where core.pool.live.values.first(where: { $0.url?.query() == "rest" })?.loading != false { await pause(50) }
        let rested = await run(
            "await chrome.tabs.discard(\(background2.int ?? 0)); const t = await chrome.tabs.get(\(background2.int ?? 0)); return [t.id, t.url]")
        await expect(
            "tabs: a sleeping tab keeps its number", rested, rested[0] == background2 && core.pool.live.values.contains { $0.url?.query() == "rest" } == false)
        _ = await run("await chrome.tabs.update(\(background2.int ?? 0), { active: true })")
        await check("tabs: showing it wakes it", w.page?.url?.query() == "rest")
        let foreignTab = w.selectedID ?? ""
        let turned = await run("await chrome.tabs.update(\(background2.int ?? 0), { url: chrome.runtime.getURL('options.html') }); return 1")
        for _ in 0..<40 where w.page?.title != "Options" { await pause(50) }
        await expect(
            "tabs: a website’s tab can turn to an extension’s page", turned, w.selectedID == foreignTab && w.page?.title == "Options" && w.page?.guest == a.id)
        w.page?.load(URL(string: site + "/second.html?back")!)
        for _ in 0..<40 where w.page?.title.isEmpty != false || w.page?.guest != nil { await pause(50) }
        await check("tabs: and back again", w.selectedID == foreignTab && w.page?.guest == nil && w.page?.web.url?.query() == "back")
        let small = LittleTern.open.count
        let popped = await run("return (await chrome.windows.create({ url: 'options.html', type: 'popup', width: 420, height: 500 })).type")
        await expect("windows: a popup window opens with its page", popped, popped == "popup" && LittleTern.open.count == small + 1)
        await ready(LittleTern.open.last?.tab)
        await check("windows: which works as an extension’s page", LittleTern.open.last?.tab.title == "Options")
        LittleTern.open.last?.window.close()

        // Websites and the pages of an extension
        w.open(URL(string: site + "/second.html?web")!, .foreground)
        await pause(100)
        await ready(w.page)
        let marked = await ask(w.page, "return document.documentElement.dataset.ternExtension")
        await expect("sites: its script runs on the page", marked, marked == "ran")
        func ad() async -> JSON { await ask(w.page, "return fetch('/second.html?pretend-ad', { cache: 'no-store' }).then(() => 'loads', () => 'blocked')") }
        var advert = await ad()
        await expect("sites: its rules block", advert, advert == "blocked")
        _ = await ask(w.page, "history.pushState({}, '', '/second.html?moved')")
        var moved = await heard("webNavigation.onHistoryStateUpdated")
        await expect(
            "sites: it hears when an address changes without loading", .array(moved), moved.map { $0[1].url } == [.string(site + "/second.html?moved")])
        _ = await ask(w.page, "location.hash = 'part'")
        moved = await heard("webNavigation.onReferenceFragmentUpdated")
        await expect("sites: or only its last part", .array(moved), moved.map { $0[1].url } == [.string(site + "/second.html?moved#part")])
        _ = await ask(w.page, "setTimeout(() => location = '/moves.html', 0)")
        for _ in 0..<20 where moved.last?[1].url.string != site + "/moves.html?early" {
            await pause(100)
            moved = await heard("webNavigation.onHistoryStateUpdated")
        }
        await expect("sites: also while the page still loads", .array(moved), moved.count == 2 && moved[1][1].url.string == site + "/moves.html?early")
        let source = w.page
        _ = await ask(source, "window.open('/second.html?target')")
        let target = await heard("webNavigation.onCreatedNavigationTarget")
        await expect(
            "sites: and which tab opened another", .array(target),
            target.count == 1 && target[0][1].sourceTabId.int != nil && target[0][1].sourceTabId != target[0][1].tabId)
        if let id = core.state.pagesInOrder.first(where: { core.pool.existing($0) === source }) { w.select(id) }
        let outside = await ask(w.page, "return await chrome.runtime.sendMessage('\(a.id)', 'hello')")
        await expect("sites: a page it invited can talk to it", outside, outside == "outside: hello")
        _ = await ask(w.page, "location = 'chrome-extension://\(a.id)/options.html'")
        await pause(400)
        await check("sites: a page cannot go to what it does not show", w.page?.url?.host() == "localhost")
        _ = await ask(w.page, "setTimeout(() => location = 'chrome-extension://\(a.id)/shown/page.html', 0)")
        await check("sites: but to what it does", w.page?.title == "Shown")
        w.open(URL(string: site + "/second.html?web")!, .foreground)
        await ready(w.page)
        a.block(true, on: URL(string: site)!)
        w.page?.reload()
        await pause(300)
        await ready(w.page)
        let kept = await ask(w.page, "return document.documentElement.dataset.ternExtension ?? 'none'")
        await expect("sites: it can be kept off one", kept, kept == "none")
        advert = await ad()
        await expect("sites: with its rules as well", advert, advert == "loads")
        await check(
            "sites: and off everything below it",
            a.isBlocked(on: URL(string: "http://deep.localhost/")) && !a.isBlocked(on: URL(string: "http://notlocalhost/")))
        a.block(false, on: URL(string: site)!)
        w.page?.reload()
        await pause(300)
        await ready(w.page)
        let again = await ask(w.page, "return document.documentElement.dataset.ternExtension ?? 'none'")
        await expect("sites: and let back on", again, again == "ran")
        advert = await ad()
        await expect("sites: where its rules block again", advert, advert == "blocked")

        // Scripts of the user's own
        let script = await run(
            """
            await chrome.userScripts.register([{ id: 'mine', matches: ['http://localhost/*'], js: [{ code: "document.documentElement.dataset.mine = 'yes'" }] }]);
            return (await chrome.userScripts.getScripts()).map(s => s.id)
            """)
        w.page?.reload()
        await pause(300)
        await ready(w.page)
        let mine = await ask(w.page, "return document.documentElement.dataset.mine ?? 'none'")
        await expect("user scripts: one runs", [script, mine], script == ["mine"] && mine == "yes")
        _ = await run("await chrome.userScripts.unregister()")
        w.page?.reload()
        await pause(300)
        await ready(w.page)
        let none = await ask(w.page, "return document.documentElement.dataset.mine ?? 'none'")
        await expect("user scripts: until it is taken back", none, none == "none")

        // Downloads
        let number = await run("return chrome.downloads.download({ url: '\(site)/report.txt', filename: 'boats/tides.txt' })")
        for _ in 0..<40 where Downloads.shared.entries.first?.done != true { await pause(50) }
        let file = Downloads.shared.folder.appending(path: "boats/tides.txt")
        await expect(
            "downloads: a file arrives where it should", number,
            (try? String(contentsOf: file, encoding: .utf8)) == "tide table\n" && Downloads.shared.entries.first?.number == number.int)
        let blob = await run("return chrome.downloads.download({ url: URL.createObjectURL(new Blob(['from memory'])), filename: '../../out.txt' })")
        await expect(
            "downloads: so does one from memory, and never outside the folder", blob,
            (try? String(contentsOf: Downloads.shared.folder.appending(path: "out.txt"), encoding: .utf8)) == "from memory")
        let state = await run("return (await chrome.downloads.search({ id: \(number.int ?? 0) }))[0].state")
        await expect("downloads: it can look them up", state, state == "complete")
        let changes = await heard("downloads.onChanged")
        await expect("downloads: it hears when one is done", .array(changes), changes.contains { $0[1].state.current == "complete" })
        let slow = await run(
            "const id = await chrome.downloads.download({ url: '\(site)/slow.zip' }); await new Promise(r => setTimeout(r, 300)); await chrome.downloads.pause(id); return (await chrome.downloads.search({ id }))[0].paused"
        )
        await expect("downloads: one can be paused", slow, slow == true)
        if let e = Downloads.shared.entries.first { Downloads.shared.cancel(e) }

        // Notifications
        var notes: [UNNotificationRequest] = []
        Notices.shared.standIn = { notes.append($0) }
        let note = await run(
            "return chrome.notifications.create('tide', { type: 'basic', iconUrl: 'none.png', title: 'High tide', message: 'At noon', buttons: [{ title: 'Later' }] })"
        )
        await expect("notifications: one is shown", note, note == "tide" && notes.first?.content.title == "High tide")
        Notices.shared.answered("tide", of: a.id, "0")
        let clicked = await heard("notifications.onButtonClicked")
        await expect("notifications: it hears of a click", .array(clicked), clicked.last?[1] == "tide" && clicked.last?[2] == 0)

        // Signing in
        let signedIn = await run(
            "return chrome.identity.launchWebAuthFlow({ url: '\(site)/oauth?' + encodeURIComponent(chrome.identity.getRedirectURL('cb')), interactive: true })")
        await expect("identity: signing in brings back the answer", signedIn, signedIn == .string("https://\(a.id).chromiumapp.org/cb?code=42"))
        await check("identity: and the window closes", !LittleTern.open.contains { $0.window.isVisible })
        let silent = await run("return chrome.identity.launchWebAuthFlow({ url: '\(site)/oauth?' + encodeURIComponent(chrome.identity.getRedirectURL()) })")
        await expect("identity: without a window if none is needed", silent, silent.string?.hasSuffix("?code=42") == true)

        // The side panel
        if let id = core.state.pagesInOrder.first(where: { core.pool.existing($0) === bench }) { w.select(id) }
        _ = await run("await chrome.sidePanel.open({})")
        await check("side panel: it opens", w.panel?.id == a.id && w.panel?.path == "panel.html")
        let opened = await heard("sidePanel.onOpened")
        await expect("side panel: it hears that it did", .array(opened), !opened.isEmpty)
        _ = await run("await chrome.sidePanel.setOptions({ path: 'options.html' })")
        await check("side panel: it can show something else", w.panel?.path == "options.html")
        await pause(300)
        func panelPage() -> WKWebView? {
            func look(_ v: NSView) -> WKWebView? { (v as? WKWebView).flatMap { $0 is PageView ? nil : $0 } ?? v.subviews.lazy.compactMap(look).first }
            return w.window?.contentView.flatMap(look)
        }
        await check("side panel: its page runs beside the tab", panelPage()?.title == "Options" && (panelPage()?.bounds.width ?? 0) > 250)
        w.toggle(panelOf: a)
        await check("side panel: the button closes it", w.panel == nil)

        // The search bar
        var rows = Keywords.shared.rows("zz high", isNews: true) ?? []
        await check("search bar: its word brings its own row", rows.first?.title == "high" && rows.first?.detail == a.name)
        for _ in 0..<40 where rows.count < 2 {
            await pause(50)
            rows = Keywords.shared.rows("zz high", isNews: false) ?? []
        }
        await check("search bar: with what it suggests", rows.count == 2 && rows.last?.title == "high tides")
        if let last = rows.last { w.run(last) }
        let entered = await heard("omnibox.onInputEntered")
        await expect("search bar: choosing one tells it", .array(entered), entered.last?[1] == "high tides")

        // Settings of the browser
        let secret = await run(
            "await chrome.privacy.services.passwordSavingEnabled.set({ value: false }); return (await chrome.privacy.services.passwordSavingEnabled.get({})).levelOfControl"
        )
        await expect("passwords: it can be the only one that saves them", secret, secret == "controlled_by_this_extension" && all.keepsPasswords)
        _ = await run("await chrome.privacy.services.passwordSavingEnabled.clear({})")
        await check("passwords: and give that back", !all.keepsPasswords)
        let wiped = await run("await chrome.browsingData.removePasswords({})")
        await expect("passwords: it can never delete them", wiped, wiped.string?.contains("not available") == true)
        let proxy = await run(
            "await chrome.proxy.settings.set({ value: { mode: 'fixed_servers', rules: { singleProxy: { scheme: 'socks5', host: '127.0.0.1', port: 9 } } } }); return (await chrome.proxy.settings.get({})).levelOfControl"
        )
        await expect(
            "proxy: traffic goes through the one it names", proxy,
            proxy == "controlled_by_this_extension" && Engine.store(core: core, profile: "default").proxyConfigurations.count == 1)
        _ = await run("await chrome.proxy.settings.clear({})")
        await check("proxy: until it is taken back", Engine.store(core: core, profile: "default").proxyConfigurations.isEmpty)
        let idle = await run("return chrome.idle.queryState(15)")
        await expect("idle: it knows whether anyone is there", idle, ["active", "idle", "locked"].contains(idle.string))
        Watch.shared.idle = { 1000 }
        Watch.shared.look()
        let idled = await heard("idle.onStateChanged")
        await expect("idle: and hears when that changes", .array(idled), idled.last?[1] == "idle")

        // Permissions
        questions = []
        let more = await run(
            "const before = await chrome.permissions.contains({ permissions: ['power'] }); const yes = await chrome.permissions.request({ permissions: ['power'] }); return [before, yes, await chrome.permissions.contains({ permissions: ['power'] }), typeof chrome.power?.requestKeepAwake]"
        )
        await expect(
            "permissions: more can be asked for", more, more == [false, true, true, "function"] && questions.count == 1 && a.record.granted == ["power"])
        let greedy = await run("return chrome.permissions.request({ permissions: ['geolocation'] })")
        await expect("permissions: but only what the manifest names", greedy, greedy.string?.contains("manifest") == true)
        let hidden = await run("return [(await chrome.commands.getAll()).map(c => c.name), (await chrome.permissions.getAll()).permissions.includes('power')]")
        await expect(
            "permissions: Tern’s own command stays out of sight", hidden,
            hidden[0].array?.contains(.string(ExtensionPackage.wake)) == false && hidden[1] == true)

        // Apps on this Mac
        let hosts = Core.folder.appending(path: "NativeMessagingHosts")
        try? FileManager.default.createDirectory(at: hosts, withIntermediateDirectories: true)
        let about: JSON = ["name": "com.example.echo", "type": "stdio", "path": "/usr/bin/tee", "allowed_origins": [.string("chrome-extension://\(a.id)/")]]
        try? about.encoded.write(to: hosts.appending(path: "com.example.echo.json"))
        let echo = await run("return chrome.runtime.sendNativeMessage('com.example.echo', { say: 'moin' })")
        await expect("apps: an extension talks to one that invited it", echo, echo == ["say": "moin"])
        let port = await run(
            "const p = chrome.runtime.connectNative('com.example.echo'); return new Promise(r => { const all = []; p.onMessage.addListener(m => { all.push(m.n); if (all.length === 3) { p.disconnect(); r(all); } }); for (const n of [1, 2, 3]) p.postMessage({ n }); })"
        )
        await expect("apps: back and forth", port, port == [1, 2, 3])
        let stranger = await run("return chrome.runtime.sendNativeMessage('com.example.stranger', {})")
        await expect("apps: others stay out of reach", stranger, stranger.string?.contains("not found") == true)

        // MARK: Buttons and menus

        w.open(URL(string: site + "/second.html?button")!, .foreground)
        await pause(200)
        await ready(w.page)
        a.press(in: w)
        await check("button: it opens the popup", a.action(on: w)?.popupPopover?.isShown == true)
        a.action(on: w)?.closePopup()
        _ = await run("await chrome.action.setBadgeText({ text: '12' })")
        await check("button: it carries a number", a.action(on: w)?.badgeText == "12" && a.look > 0)

        // MARK: Asleep

        // Without anything to do the background goes to sleep after half a minute. Too long for a test, so it starts anew.
        await all.set(a, on: false)
        await check("off: nothing of it runs", !a.isRunning && all.running.isEmpty)
        await all.set(a, on: true)
        await check("on: it is back, with what it was allowed", a.isRunning && a.may("power"))
        await check("on: which is no new installation", a.record.isNew == nil)
        core.history.visit(site + "/ferry.html", title: "Ferry")
        all.visited(URL(string: site + "/ferry.html")!, title: "Ferry")
        w.open(URL(string: "chrome-extension://\(a.id)/bench.html")!, .foreground)
        await pause(200)
        await ready(w.page)
        var late: JSON = .null
        for _ in 0..<40 where late.array?.contains(where: { $0[0] == "history.onVisited" && $0[1].title == "Ferry" }) != true {
            late = await ask(w.page, "return chrome.runtime.sendMessage({ ask: 'seen' })")
            await pause(100)
        }
        await expect(
            "asleep: it is woken for what it listens to", late, late.array?.contains { $0[0] == "history.onVisited" && $0[1].title == "Ferry" } == true)

        // MARK: Updates

        a.record.version = "0.9"
        try? FileManager.default.moveItem(at: Extensions.folder.appending(path: "\(a.id)/1.0"), to: Extensions.folder.appending(path: "\(a.id)/0.9"))
        a.record.blocked = ["example.com"]
        let updated = (try? await all.update()) ?? -1
        await check("updates: a newer version takes over", updated == 1 && all[a.id]?.record.version == "1.0" && all[a.id]?.isRunning == true)
        await check("updates: and keeps what the user set", all[a.id]?.record.blocked == ["example.com"] && all[a.id]?.record.granted.contains("power") == true)
        if let b = all[a.id] {
            // As if the version before had been content with less.
            let less = b.folder.appending(path: "tern/original.json")
            if var json = try? ExtensionManifest.read(less) {
                json.permissions = ["storage"]
                json.host_permissions = []
                json.content_scripts = .null
                try? json.encoded.write(to: less)
            }
            try? FileManager.default.moveItem(at: b.folder, to: Extensions.folder.appending(path: "\(b.id)/0.8"))
            b.record.version = "0.8"
            await all.set(b, on: false)
            b.record.granted = []
            await b.start()
            let n = (try? await all.update()) ?? -1
            await check("updates: one that wants more waits for a yes", n == 0 && all[b.id]?.record.waiting == "1.0" && all[b.id]?.record.version == "0.8")
            all.remove(b)
        }
        await check("removed: nothing of it stays", all.all.isEmpty && !FileManager.default.fileExists(atPath: Extensions.folder.appending(path: a.id).path))

        // MARK: Other kinds

        do {
            let m = try await all.add(samples.appending(path: "module"))
            await check("files: a folder with a module worker", m?.isRunning == true && m?.context?.errors.isEmpty == true)
            for e in m?.context?.errors ?? [] { print("       ", e) }
            w.open(URL(string: "chrome-extension://\(m?.id ?? "")/page.html")!, .foreground)
            await pause(300)
            await ready(w.page)
            var stored: JSON = .null
            for _ in 0..<30 where stored.word.isNull {
                stored = await ask(w.page, "return chrome.storage.local.get()")
                await pause(100)
            }
            await expect("files: the bridge comes before the module", stored, stored == ["word": "tide", "history": "function", "notifications": "undefined"])
            // Chrome keeps extensions away from files as well, however much they ask for.
            let page = w.page, secret = Core.folder.appending(path: "secret.txt")
            try Data("tide table".utf8).write(to: secret)
            w.open(secret, .foreground)
            await pause(300)
            await ready(w.page)
            let read =
                "const [t] = await chrome.tabs.query({ active: true, currentWindow: true }); return [t.url ?? '', (await chrome.scripting.executeScript({ target: { tabId: t.id }, func: () => document.body.innerText }))[0].result]"
            let mine = await ask(page, read)
            await expect("files: no extension reads a file the user has open", mine, !mine.description.contains("tide table"))
            let opened = await ask(
                page,
                "const t = await chrome.tabs.create({ url: '\(secret.absoluteString)' }); await new Promise(r => setTimeout(r, 700)); return (await chrome.scripting.executeScript({ target: { tabId: t.id }, func: () => document.body.innerText }))[0].result"
            )
            await expect("files: or opens one to read it", opened, !opened.description.contains("tide table"))
            if let m { all.remove(m) }

            let f = try await all.add(.init(.firefox, "from-firefox"))
            await check(
                "Firefox: an add-on from its store",
                f?.isRunning == true && f?.context?.baseURL.scheme == "moz-extension" && f?.record.listing?.shop == .firefox)
            for e in f?.context?.errors ?? [] { print("       ", e) }
            w.open(URL(string: "moz-extension://\(f?.id ?? "")/side.html")!, .foreground)
            await pause(300)
            await ready(w.page)
            var had: JSON = .null
            for _ in 0..<30 where had.history.isNull {
                had = await ask(w.page, "return browser.storage.local.get()")
                await pause(100)
            }
            await expect("Firefox: its background has the features too", had, had.history == "function")
            if let f {
                f.press(in: w)
                await check("Firefox: its button tells the background", f.action(on: w)?.badgeText == "7")
                w.toggle(panelOf: f)
                await check("Firefox: its sidebar opens as a panel", w.panel?.path == "side.html")
                all.remove(f)
                await check("removed: its panel closes", w.panel == nil)
            }
        } catch { await check("files and Firefox: \(error.localizedDescription)", false) }

        // Safari
        let app = Core.folder.appending(path: "Apps/Harbour.app/Contents/PlugIns/Harbour Extension.appex"), files = FileManager.default
        try? files.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        try? files.copyItem(at: samples.appending(path: "module"), to: app.appending(path: "Contents/Resources"))
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.example.Harbour.Extension", "CFBundleDisplayName": "Harbour", "CFBundlePackageType": "XPC!", "CFBundleVersion": "1",
            "NSExtension": ["NSExtensionPointIdentifier": "com.apple.Safari.web-extension", "NSExtensionPrincipalClass": "Handler"],
        ]
        try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appending(path: "Contents/Info.plist"))
        // WebKit only takes those whose files are as their maker signed them.
        _ = try? await Child.run(URL(filePath: "/usr/bin/codesign"), ["--force", "--sign", "-", app.path])
        let safari = await SafariExtensions.all(in: [Core.folder.appending(path: "Apps")])
        await check("Safari: extensions inside apps are found", safari.map(\.name) == ["Module worker"] && safari.first?.app == "Harbour")
        if let one = safari.first {
            do {
                let s = try await all.add(one)
                await check("Safari: one runs from its app", s?.isRunning == true && s?.context?.baseURL.scheme == "safari-web-extension")
                if let s { all.remove(s) }
                await check("Safari: removing it leaves the app alone", files.fileExists(atPath: app.path) && all.all.isEmpty)
            } catch { await check("Safari: \(error)", false) }
        }

        // Other browsers
        let other = Core.folder.appending(path: "Other"), id = String(repeating: "d", count: 32)
        try? files.createDirectory(at: other.appending(path: "Default/Extensions/\(id)"), withIntermediateDirectories: true)
        try? files.copyItem(at: samples.appending(path: "everything"), to: other.appending(path: "Default/Extensions/\(id)/1.0_0"))
        let before = await OtherBrowsers.extensions(in: [("Arc", other)])
        if var json = try? ExtensionManifest.read(other.appending(path: "Default/Extensions/\(id)/1.0_0/manifest.json")) {
            json.update_url = "https://clients2.google.com/service/update2/crx"
            try? json.encoded.write(to: other.appending(path: "Default/Extensions/\(id)/1.0_0/manifest.json"))
        }
        let after = await OtherBrowsers.extensions(in: [("Arc", other)])
        await check(
            "other browsers: their extensions are found",
            before.isEmpty && after.map(\.listing) == [.init(.chrome, id)] && after.first?.name == "Tern test extension")

        // MARK: Real ones

        // For trying extensions that are on this Mac: TERN_MORE_EXTENSIONS names a folder full of them.
        if let folder = ProcessInfo.processInfo.environment["TERN_MORE_EXTENSIONS"] {
            for file in (try? files.contentsOfDirectory(at: URL(filePath: folder), includingPropertiesForKeys: nil)) ?? []
            where !file.lastPathComponent.hasPrefix(".") {
                do {
                    guard let r = try await all.add(file) else { continue }
                    w.open(URL(string: site + "/second.html?" + r.id)!, .foreground)
                    await pause(2500)
                    let pages = [r.manifest?.json.action.default_popup.string, r.context?.optionsPageURL?.path(), r.manifest?.panel].compactMap(\.self)
                    print("==", r.name, r.record.version, "listens to", r.record.listens.joined(separator: " "))
                    for e in r.context?.errors ?? [] { print("   WebKit:", e.localizedDescription) }
                    for page in pages {
                        w.open(URL(string: "\(r.context!.baseURL.scheme!)://\(r.id)/\(page.drop { $0 == "/" })")!, .foreground)
                        await pause(2500)
                        let text = await ask(
                            w.page, "return [document.title, document.body.innerText.slice(0, 200), document.querySelectorAll('*').length, typeof ternBridge]")
                        print("  ", page, text)
                        if let shots = ProcessInfo.processInfo.environment["TERN_PICTURES"],
                            let image = try? await w.page?.web.takeSnapshot(configuration: nil),
                            let png = image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
                        {
                            try? png.write(to: URL(filePath: shots).appending(path: "\(r.name) \(page.replacing("/", with: "-")).png"))
                        }
                    }
                    for f in r.faults { print("   fault:", f) }
                    print("   tabs:", core.state.pagesInOrder.prefix(5).compactMap { core.state.items[$0]?.url })
                    all.remove(r)
                } catch { print("==", file.lastPathComponent, error.localizedDescription) }
            }
        }

        // MARK: Private windows

        _ = try? await all.add(samples.appending(path: "everything"))
        let hiddenWindow = AppDelegate.shared.browserWindow(for: Core()).model
        hiddenWindow.open(URL(string: site + "/second.html?private")!, .foreground)
        await pause(200)
        await ready(hiddenWindow.page)
        let clean = await ask(hiddenWindow.page, "return document.documentElement.dataset.ternExtension ?? 'none'")
        await expect("private windows stay free of extensions", clean, clean == "none")
        for a in all.all { all.remove(a) }
        finish()
    }
}

/// The ID of the extension in the stand-in store, which is made from its key.
private enum ExtensionMakerID { static let chrome = ProcessInfo.processInfo.environment["TERN_SHOP_ID"] ?? "" }
