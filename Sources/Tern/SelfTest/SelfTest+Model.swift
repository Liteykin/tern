import AppIntents
import AppKit
import TernCore
import Translation
import WebKit

/// What the Mac's own models do: finding pages by meaning, sorting tabs, summing up, translating and answering Siri.
/// A Mac without Apple Intelligence runs only the parts that do not need it.
extension SelfTest {
    func model() async {
        let (core, _, w, site, page, _) = await stage()
        func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func ready() async { for _ in 0..<80 where w.page?.loading != false || w.page?.web.url == nil { await pause(50) } }
        func go(_ path: String) async {
            w.open(URL(string: site + path)!, .here)
            await pause(60)
            await ready()
        }
        func inPage(_ js: String) async -> String {
            (try? await w.page?.web.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page)) as? String ?? ""
        }

        // Finding pages by meaning
        let read = [
            ("Clinker dinghy, part three", "Building a small boat from oak and larch. The planks are steamed until they bend, then riveted along the overlap."),
            ("Casa do Rio", "Seven nights in Lisbon: a small guesthouse above the river, breakfast on the roof, the tram at the door."),
            ("Parmigiana", "Slice the eggplant, salt it for an hour, fry it, then layer with tomato and cheese."),
            ("Nine models tested", "Office chairs compared: gas lift, casters and support for the back."),
            ("Quarterly report", "Revenue rose four percent while margins narrowed on higher shipping costs."),
            ("Repotting a fern", "Ferns like damp soil and shade. Give the plant a pot one size up."),
        ]
        for (n, (title, text)) in read.enumerated() {
            let url = "https://page\(n).example/"
            core.history.visit(url, title: title)
            if let m = await MeaningModel.shared.meaning(ofPage: title, text: text) { core.history.learn(url, m) }
        }
        let canRead = await MeaningModel.shared.meaning(of: "a boat made of wood") != nil
        if canRead {
            for (ask, want) in [
                ("building a wooden boat", "Clinker dinghy, part three"), ("place to stay in Portugal", "Casa do Rio"), ("aubergine recipe", "Parmigiana"),
                ("how do I look after my houseplant", "Repotting a fern"),
            ] {
                let found = await core.recall(ask).map(\.title)
                await check("memory: “\(ask)” finds the page", found.prefix(2).contains(want))
                if !found.prefix(2).contains(want) { print("      ", found) }
            }
            let some = await MeaningModel.shared.meaning(of: "a boat made of wood")?.vector ?? []
            await check("memory: a page takes one byte a number", some.count == 512 && some.contains { abs(Int($0)) > 40 })
            await go("/ferry.html")
            PageMemory.priority = .userInitiated
            PageMemory.shown(w.page!, after: .milliseconds(100))
            let asked = await MeaningModel.shared.meaning(of: "when does the boat to the island sail")
            func isLearned() -> Bool { core.history.recall([], asked, limit: 3).first?.title == "Getting to Skerry Island" }
            for _ in 0..<300 where !isLearned() { await pause(100) }
            await check("memory: a page is learned once it was read", isLearned())
            core.history.clear()
            let gone = await core.recall("building a wooden boat")
            await check("memory: clearing the history clears it too", gone.isEmpty)
            for (n, (title, _)) in read.enumerated() { core.history.visit("https://page\(n).example/", title: title) }
            let left = { core.history.unlearned(limit: 99).count }, all = left()
            PageMemory.isQuiet = { false }
            PageMemory.catchUp(core)
            await pause(700)
            await check("memory: older pages wait while the Mac is in use", left() == all)
            PageMemory.isQuiet = { true }
            // One is enough to see that it goes on. The pauses in between grow with how busy the Mac is.
            for _ in 0..<600 where left() == all { await pause(100) }
            await check("memory: they are learned once it is quiet", left() < all)
            core.history.clear()
        }
        let hidden = Core()
        await check("memory: private windows are left out", !PageMemory.isOn(hidden))

        // Times people mention
        let now = Date(timeIntervalSince1970: 1_798_300_000), day = 86_400.0
        await check(
            "memory: times are read generously",
            Intelligence.span("yesterday", now).1 == Calendar.current.startOfDay(for: now) && Intelligence.span("last week", now).0 < now - 13 * day
                && Intelligence.span("nothing", now).0 == .distantPast)

        // Siri and Shortcuts, as macOS would call them
        core.history.visit("https://boats.example/", title: "Wooden boats")
        let find = FindPages()
        find.text = "wooden boats"
        let found = try? await find.perform().value
        await check("siri: finds a page in the history", found?.first?.title == "Wooden boats")
        let spaces = (try? await SpaceQuery().entities(matching: core.state.spaces[0].title)) ?? []
        await check("siri: knows the Spaces by name", spaces.first?.id == core.state.spaces[0].id)
        let current = (try? await CurrentPage().perform().value) ?? nil
        await check("siri: knows the page on screen", current?.id == w.page?.id && current?.url == w.page?.url)

        // Translating in place
        if #available(macOS 26, *) {
            let from = Locale.Language(identifier: "fr"), to = Locale.Language(identifier: "en")
            await go("/bac.html")
            if await LanguageAvailability().status(from: from, to: to) == .installed, let web = w.page?.web {
                let done = try? await Translator.translate(web, with: TranslationSession(installedSource: from, target: to))
                let text = await inPage("return document.body.innerText")
                await check(
                    "translate: the words change, the page stays",
                    done == true && text.lowercased().contains("harbour") || text.lowercased().contains("port") && !text.contains("vieux"))
                let kept = await inPage("return code.innerText + ' ' + link.getAttribute('href') + ' ' + (two.tagName)")
                await check("translate: code and links are left as they were", kept == "bonjour /second.html B")
                let back = await Translator.restore(web), first = await inPage("return one.innerText")
                await check("translate: and back again", back && first == "Le bac part du vieux port chaque matin.")
            } else {
                print("      French is not on this Mac, so translating was not checked")
            }
        }

        guard Intelligence.isReady else { return leave() }

        // Sorting tabs
        for t in core.state.space(w.spaceID)?.today ?? [] { core.change { $0.discard(t) } }
        let tabs = [
            ("Cheap flights to Lisbon", "flights.example"), ("Lisbon hotels, best prices", "hotels.example"), ("Things to do in Lisbon", "travel.example"),
            ("Aubergine parmigiana recipe", "cooking.example"),
            ("How to salt aubergines", "cooking.example"), ("Pull request 482: fix the parser", "github.com"), ("Rust: cargo workspaces", "doc.rust-lang.org"),
        ]
        for (title, host) in tabs { core.change { $0.openTab("https://\(host)/\(title.count)", title: title, in: w.spaceID) } }
        let before = core.state.space(w.spaceID)?.today ?? []
        w.tidyTabs()
        for _ in 0..<150 where w.isTidying { await pause(100) }
        let folders = (w.untidy?.folders ?? []).compactMap { core.state.items[$0] }
        func together(_ part: String) -> Bool {
            folders.contains { f in f.children.filter { core.state.items[$0]?.label.contains(part) == true }.count == tabs.filter { $0.0.contains(part) }.count
            }
        }
        await check(
            "sort: tabs about one thing share a folder (\(folders.map { "\($0.label): \($0.children.count)" }.joined(separator: ", ")))",
            folders.count > 1 && together("Lisbon") && together("ubergine"))
        w.untidyTabs()
        await check(
            "sort: undo puts every tab back in its place",
            core.state.space(w.spaceID)?.today == before && core.state.space(w.spaceID)?.pinned.contains { folders.map(\.id).contains($0) } == false)

        // Remembering in one's own words
        let r = await Intelligence.recollect("that article about wooden boats I read last week")
        await check(
            "memory: words and time are told apart (\(r?.words ?? []))",
            r?.words.map { $0.lowercased() }.contains("wooden") == true && r?.words.map { $0.lowercased() }.contains("week") == false
                && (r?.since ?? .distantPast) > .now - 20 * day)
        let plain = await Intelligence.recollect("the hotel in Lisbon")
        await check("memory: no time is made up", plain?.since == .distantPast)

        // A link, read without opening it
        w.open(page, .foreground)
        await ready()
        LinkSummary.shared.show(URL(string: "http://127.0.0.1:\(base)/ferry.html")!, named: "Ferry", at: CGPoint(x: 300, y: 200), in: w)
        for _ in 0..<150 where w.linkCard?.busy != false { await pause(100) }
        await check(
            "links: summed up without opening (\(w.linkCard?.text.prefix(90) ?? "nothing"))",
            w.linkCard?.title == "Getting to Skerry Island" && w.linkCard?.text.contains("•") == true)
        LinkSummary.shared.stop(in: w)
        await check("links: the card goes when Shift is let go", w.linkCard == nil)
        LinkSummary.shared.show(URL(string: "http://127.0.0.1:\(base)/missing.html")!, named: "Nothing", at: .zero, in: w)
        for _ in 0..<60 where w.linkCard?.busy != false { await pause(50) }
        await check("links: says so when a page cannot be read", w.linkCard?.text.contains("opening it") == true)
        LinkSummary.shared.stop(in: w)

        // Siri again, with the model
        await go("/ferry.html")
        let ask = AskPage()
        ask.question = "What does a ticket cost?"
        let cost = try? await ask.perform().value
        await check("siri: answers about the page on screen (\(cost ?? "nothing"))", cost?.contains("12") == true)

        // Pictures
        if Intelligence.seesPictures {
            await go("/second.html")
            _ = await inPage(
                "document.body.innerHTML = '<canvas id=c width=400 height=300 style=\"display:block\"></canvas>'; const g = c.getContext('2d'); g.fillStyle = '#fff'; g.fillRect(0,0,400,300); g.fillStyle = '#d00000'; g.beginPath(); g.arc(200,150,90,0,7); g.fill(); return ''"
            )
            await pause(300)
            w.describePicture(at: NSPoint(x: 120, y: 120))
            for _ in 0..<200 where w.answer?.busy != false { await pause(100) }
            await check("pictures: says what one shows (\(w.answer?.text.prefix(120) ?? "nothing"))", w.answer?.text.lowercased().contains("red") == true)
            w.finding = false
        }
        leave()
    }
}
