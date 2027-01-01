import AppKit
import TernCore
import WebKit

extension SelfTest {
    /// Music, the calendar, self-filling folders and settings.
    func services() async {
        let (core, _, w, site, page, first) = await stage()
        w.togglePin()

        // Music
        let media = Media.shared
        _ = await ask(w.page, "await document.getElementById('sound').play(); return ''")
        await check("media: a playing tab is known, with its title", media.source == .tab(first) && media.isPlaying && media.track.title == "Details page")
        w.open(URL(string: site + "/second.html")!, .foreground)
        await ready(w.page)
        media.press(.toggle)
        await check("media: pause works from another tab", !media.isPlaying && media.source == .tab(first))
        media.press(.toggle)
        await check("media: play works again", media.isPlaying)
        media.app("com.apple.Music", ["Player State": "Paused", "Name": "Swell"])
        await check("media: a paused app does not take over", media.source == .tab(first))
        media.press(.toggle)
        await check("media: paused again", !media.isPlaying)
        media.app("com.apple.Music", ["Player State": "Playing", "Name": "Swell", "Artist": "The Tides"])
        await check("media: the Music app is shown when it plays", media.source == .app("com.apple.Music") && media.track.title == "Swell" && media.isPlaying)
        media.app("com.apple.Music", ["Player State": "Stopped"])
        await check("media: it leaves when it stops", media.source == nil)
        w.select(first)
        await ready(w.page)
        w.page?.load(URL(string: site + "/login.html")!)
        await pause(300)
        await ready(w.page)
        let floats = await ask(
            w.page,
            "const v = document.getElementById('clip'); v.muted = true; await v.play(); return String(v.webkitSupportsPresentationMode('picture-in-picture'))")
        await check("media: video can float (\(floats))", floats == "true")

        // Calendar
        let now = Date(), mins = { (n: Double) in now.addingTimeInterval(n * 60) }
        let soon = Meeting(id: "a", title: "Crew", start: mins(8), end: mins(38)), later = Meeting(id: "b", title: "Dock", start: mins(90), end: mins(120))
        await check("calendar: a meeting shows ten minutes ahead", Agenda.pick([later, soon], at: now).0 == soon && Agenda.pick([later], at: now).0 == nil)
        await check("calendar: it knows when to look again", Agenda.pick([later], at: now).1 == mins(80) && Agenda.pick([], at: now).1 == nil)
        await check("calendar: it goes half an hour in", Agenda.pick([soon], at: mins(37)).0 == soon && Agenda.pick([soon], at: mins(39)).0 == nil)
        await check(
            "calendar: the call link is found",
            Agenda.link(in: [nil, "Room 4", "Join: https://us02web.zoom.us/j/123?pwd=a. Bye"])?.host == "us02web.zoom.us"
                && Agenda.link(in: ["<https://meet.google.com/abc-defg-hij>"])?.absoluteString == "https://meet.google.com/abc-defg-hij"
                && Agenda.link(in: ["https://example.com/zoom.us/j/1"]) == nil && Agenda.link(in: ["https://evil.example/?u=meet.google.com/x"]) == nil)

        // Folders that fill themselves
        func titles(_ id: String) -> [String] { core.state.items[id]?.children.compactMap { core.state.items[$0]?.label } ?? [] }
        let feeds = Feeds.shared
        let news = core.change { $0.newFolder("News", in: w.spaceID, feed: site + "/feed.xml?2") } ?? ""
        await feeds.refresh(news, in: core)
        await check("feeds: a news feed fills its folder", titles(news) == ["Tides & time 2", "Tides & time 1"])
        await check("feeds: links are complete", core.state.items[core.state.items[news]?.children.first ?? ""]?.tab?.url == site + "/story/2")
        let atom = core.change { $0.newFolder("Log", in: w.spaceID, feed: site + "/atom.xml") } ?? ""
        await feeds.refresh(atom, in: core)
        await check("feeds: Atom works too", titles(atom) == ["Fog lifts"])
        let wrong = core.change { $0.newFolder("Wrong", in: w.spaceID, feed: site + "/index.html") } ?? ""
        await feeds.refresh(wrong, in: core)
        await check("feeds: a page that is no feed says so", titles(wrong).isEmpty && feeds.trouble[wrong] != nil)
        feeds.githubSite = URL(string: site)!
        let pulls = core.change { $0.newFolder("Mine", in: w.spaceID, feed: "github:" + Feeds.github[0].0) } ?? ""
        await feeds.refresh(pulls, in: core)
        await check("github: signed out, it asks for a login", titles(pulls).isEmpty && feeds.trouble[pulls]?.contains("Sign in") == true)
        w.page?.load(URL(string: site + "/login?me")!)
        await pause(300)
        await ready(w.page)
        await feeds.refresh(pulls, in: core)
        await check("github: signed in, it lists pull requests", titles(pulls) == ["Fix the lamp & lens", "Paint"] && feeds.trouble[pulls] == nil)
        await check(
            "github: they lead to the right page", core.state.items[core.state.items[pulls]?.children.first ?? ""]?.tab?.url == site + "/harbour/lights/pull/7")
        let issues = core.change { $0.newFolder("Issues", in: w.spaceID, feed: "github:" + Feeds.github[2].0) } ?? ""
        await feeds.refresh(issues, in: core)
        await check("github: issues too", core.state.items[core.state.items[issues]?.children.first ?? ""]?.tab?.url == site + "/harbour/lights/issues/7")

        // Logins, with a vault in memory and nobody asked for a fingerprint
        final class Memory: Vault {
            var kept: [Login: String] = [:]
            func all() -> [Login] { kept.keys.sorted { $0.id < $1.id } }
            func password(_ l: Login) -> String? { kept[l] }
            func save(_ l: Login, _ p: String) -> Bool {
                kept[l] = p
                return true
            }
            func remove(_ l: Login) { kept[l] = nil }
        }
        let vault = Memory(), logins = Passwords.shared, mira = Login(site: "localhost:\(base)", user: "mira@example.com")
        logins.vault = vault
        func signIn(_ password: String) async {
            w.page?.load(URL(string: site + "/login.html")!)
            await pause(200)
            await ready(w.page)
            _ = await ask(
                w.page,
                "document.getElementById('user').value = 'mira@example.com'; document.getElementById('pass').value = '\(password)'; document.getElementById('go').click(); return ''"
            )
        }
        func focus() async {
            _ = await ask(w.page, "document.getElementById('pass').dispatchEvent(new FocusEvent('focusin', { bubbles: true })); return ''")
            await pause(200)
        }
        await signIn("test-only-1")
        await check("logins: a new one is offered for saving", w.login?.kind == .save(mira, isNew: true))
        logins.answer(w, save: true)
        await check("logins: it is kept", vault.kept == [mira: "test-only-1"] && w.login == nil)
        await signIn("test-only-1")
        await check("logins: signing in again works", w.page?.title == "Signed in")
        await pause(300)
        await check("logins: one already kept is not offered again", w.login == nil)
        await signIn("test-only-2")
        await check("logins: a changed password is offered as an update", w.login?.kind == .save(mira, isNew: false))
        logins.answer(w, save: false)
        w.page?.load(URL(string: site + "/login.html")!)
        await pause(200)
        await ready(w.page)
        let seen = await ask(w.page, "return typeof window.webkit?.messageHandlers?.ternLogin")
        await check("logins: pages cannot reach this", seen == "undefined")
        await focus()
        await check("logins: the field lists what is kept", w.login?.kind == .choose([mira], canSuggest: false) && w.login?.at != nil)
        logins.unlock = { _ in false }
        await logins.fill(mira, w)
        let empty = await ask(w.page, "return document.getElementById('pass').value")
        await check("logins: nothing is filled without Touch ID", empty == "")
        logins.unlock = { _ in true }
        await focus()
        await logins.fill(mira, w)
        let filled = await ask(w.page, "return document.getElementById('user').value + ' ' + document.getElementById('pass').value")
        await check("logins: filled after Touch ID", filled == "mira@example.com test-only-1")
        w.page?.load(URL(string: "http://127.0.0.1:\(base)/login.html")!)
        await pause(300)
        await ready(w.page)
        await focus()
        await check("logins: another site is offered nothing", w.login == nil)
        let made = Passwords.make()
        await check("logins: made passwords are long and mixed", made.count == 20 && made != Passwords.make())
        let n = logins.bring(
            "Title,URL,Username,Password,Notes\n\"Shop, the\",https://www.shop.example/in,ann,\"a\"\"b,c\",\"two\nlines\"\nNone,https://x.example,bo,,\n")
        await check("logins: an exported file can be brought in", n == 1 && vault.kept[Login(site: "shop.example", user: "ann")] == "a\"b,c")
        let chromeN = logins.bring("\u{FEFF}name,url,username,password,note\nDev,https://www.chrome-import.example/login,mark,ch-pass,ok\n")
        await check(
            "logins: Chrome and BOM CSV files can be brought in",
            chromeN == 1 && vault.kept[Login(site: "chrome-import.example", user: "mark")] == "ch-pass")
        let exported = logins.exportCSV()
        await check("logins: saved logins can be exported back to CSV", exported.contains("shop.example") && exported.contains("\"a\"\"b,c\""))

        // Sites searched from the bar show their own icon, found without opening them
        let named = Icons.link(
            in:
                "<link rel='stylesheet' href=a.css><LINK href=\"/small.png\" rel=\"shortcut icon\"><link rel=\"apple-touch-icon\" sizes=\"180x180\" href=\"/big.png?a=1&amp;b=2\">",
            of: URL(string: "https://example.com/")!)
        await check("icons: the sharpest one a page names is taken", named?.absoluteString == "https://example.com/big.png?a=1&b=2")
        let lamp = URL(string: "http://127.0.0.1:\(base)/search?q=")!
        await Icons.shared.fetch(lamp)
        await check(
            "icons: a site that was never opened gets its own",
            Icons.shared.image(lamp) != nil && Icons.shared.image(URL(string: "http://www.127.0.0.1/")) != nil)
        await Icons.shared.fetch(URL(string: "http://dark.localhost:\(base)/"))
        await check("icons: one without any keeps the letter", Icons.shared.image(URL(string: "http://dark.localhost/")) == nil)

        // The Passwords tab shows nothing until it is unlocked, and then scrolls to the last login
        for n in 0..<40 { _ = vault.save(Login(site: String(format: "site%02d.example", n), user: "ann"), "test-only") }
        AppDelegate.shared.showSettings(nil)
        let settings = NSApp.windows.compactMap { $0.contentViewController as? SettingsTabs }.first
        settings?.selectedTabViewItemIndex = settings?.tabViewItems.firstIndex { $0.label == "Passwords" } ?? 0
        await pause(400)
        logins.unlock = { _ in false }
        await logins.open()
        await check("passwords: locked until Touch ID or the Mac’s password", logins.list == nil)
        logins.unlock = { _ in true }
        await logins.open()
        await pause(400)
        await check("passwords: then they are listed", logins.list == vault.all() && logins.list?.count ?? 0 > 40)
        func scrollers(_ v: NSView?) -> [NSScrollView] {
            (v.map { [$0] } ?? []).flatMap { v in (v as? NSScrollView).map { [$0] } ?? [] } + (v?.subviews.flatMap { scrollers($0) } ?? [])
        }
        let long = scrollers(settings?.view).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
        await check("passwords: a long list can be scrolled", (long?.documentView?.frame.height ?? 0) > (long?.contentSize.height ?? .infinity) + 400)
        settings?.selectedTabViewItemIndex = 0
        await pause(200)
        settings?.selectedTabViewItemIndex = settings?.tabViewItems.firstIndex { $0.label == "Passwords" } ?? 0
        await pause(300)
        await check("passwords: leaving the tab locks them again", logins.list == nil)
        settings?.view.window?.close()

        // Other devices and apps
        let away = WebTab(id: "away", core: core, profile: "default", listed: false),
            secret = WebTab(id: "secret", core: Core(), profile: "default", listed: false)
        (away.url, secret.url) = (URL(string: "https://example.com/tides"), URL(string: "https://example.com/private"))
        Apple.shared.showing(away)
        await check("handoff: the page is offered to other devices", Apple.shared.offered?.path == "/tides")
        Apple.shared.showing(secret)
        await check("handoff: private pages are not", Apple.shared.offered == nil)
        WindowModel.clipboard.clearContents()
        WindowModel.clipboard.setString(site + "/second.html?service", forType: .string)
        var fault: NSString = ""
        Apple.shared.openText(WindowModel.clipboard, userData: "", error: &fault)
        await check("services: text from another app opens", LittleTern.open.first?.tab.url?.query == "service")
        LittleTern.open.first?.window.close()

        // Settings
        var s = core.state.settings
        (s.memory, s.outsideLinks, s.appearance) = ("least", "tab", "dark")
        s.shortcuts = ["new_tab": "⇧⌘E"]
        core.save(s)
        await check("settings: changes are kept", core.state.settings == s)
        await check("settings: the appearance changes", NSApp.appearance?.name == .darkAqua)
        AppDelegate.shared.openFromOutside(page)
        await check("settings: outside links can open as tabs", LittleTern.open.isEmpty && w.selectedID != first && w.selected?.url == page)
        for n in 1...5 {
            w.open(URL(string: site + "/second.html?s\(n)")!, .foreground)
            await ready(w.page)
        }
        w.select(first)
        await pause(200)
        for t in core.pool.live.values { t.lastShown = Date(timeIntervalSinceNow: -130) }
        core.pool.trim()
        await check("settings: with the least memory pages sleep after two minutes", core.pool.live.count == 1)
        w.page?.load(URL(string: site + "/login.html")!)
        await pause(200)
        await ready(w.page)
        _ = await ask(w.page, "document.getElementById('user').value = 'half a sentence'; return ''")
        for n in 1...4 {
            w.open(URL(string: site + "/second.html?t\(n)")!, .foreground)
            await ready(w.page)
        }
        await pause(600)
        core.pool.trim(short: true)
        await pause(600)
        await check("memory: under pressure only the page on screen stays, and one with unsent text", Set(core.pool.live.keys) == [first, w.selectedID ?? ""])
        core.save(BrowserSettings())
        AppDelegate.shared.showSettings(nil)
        let tabs = NSApp.windows.compactMap { $0.contentViewController as? SettingsTabs }.first
        for (n, t) in (tabs?.tabViewItems ?? []).enumerated() {
            tabs?.selectedTabViewItemIndex = n
            await pause(120)
            await check("settings: \(t.label) opens", (t.viewController?.view.frame.height ?? 0) > 60)
        }
        tabs?.view.window?.close()
        w.page?.load(URL(string: site + "/login?")!)
        await ready(w.page)
        leave()
    }
}
