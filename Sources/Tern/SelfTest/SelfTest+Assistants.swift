import AppKit
import TernCore
import WebKit

/// Drives Tern the way an LLM does: through `Tern mcp`.
extension SelfTest {
    @MainActor private final class Client {
        private let program = Process(), to = Pipe(), from = Pipe()
        private var n = 0
        let name: String
        init(_ name: String) throws {
            self.name = name
            program.executableURL = URL(fileURLWithPath: Agent.program)
            program.arguments = ["mcp"]
            program.environment = ["TERN_SOCKET": Assistant.socket.path, "HOME": NSHomeDirectory()]
            program.standardInput = to
            program.standardOutput = from
            try program.run()
        }
        /// Runs a script and returns what it said, with "✗ " in front if it failed.
        func run(_ code: String) async -> String { await result(code).text }
        func result(_ code: String) async -> (text: String, picture: Data?) {
            n += 1
            let meta: [String: Any] = [
                "io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientInfo": ["name": name],
                "io.modelcontextprotocol/clientCapabilities": [:] as [String: Any],
            ]
            let m: [String: Any] = [
                "jsonrpc": "2.0", "id": n, "method": "tools/call", "params": ["_meta": meta, "name": "execute", "arguments": ["code": code]] as [String: Any],
            ]
            to.fileHandleForWriting.write((try! JSONSerialization.data(withJSONObject: m)) + Data("\n".utf8))
            let file = from.fileHandleForReading
            let l = await Task.detached {
                var all = Data()
                while !all.contains(10) {
                    let d = file.availableData
                    if d.isEmpty { break }
                    all += d
                }
                return all
            }.value
            guard let r = (try? JSONSerialization.jsonObject(with: l) as? [String: Any])?["result"] as? [String: Any], let c = r["content"] as? [[String: Any]]
            else { return ("no answer", nil) }
            return (
                (r["isError"] as? Bool == true ? "✗ " : "") + (c.first?["text"] as? String ?? ""),
                c.first { $0["type"] as? String == "image" }.flatMap { Data(base64Encoded: $0["data"] as? String ?? "") }
            )
        }
        func end() { program.terminate() }
    }

    func assistants() async {
        let (core, _, w, site, _, first) = await stage()
        let me = Assistant.shared
        func allow(_ level: String) {
            var s = core.state.settings
            s.assistants = level
            core.save(s)
        }
        final class Person { var reply = Assistant.Answer.no, questions: [String] = [] }
        let person = Person()
        me.confirm = { title, _, _, _ in
            person.questions.append(title)
            return person.reply
        }
        guard let c = try? Client("Test app") else { return await check("assistants: Tern mcp starts", false) }
        defer { c.end() }
        func gives(_ what: String, _ code: String, _ want: String...) async {
            let got = await c.run(code)
            await check("assistants: \(what)" + (want.allSatisfy(got.contains) ? "" : " (\(got.prefix(300)))"), want.allSatisfy(got.contains))
        }

        // Who gets in
        await gives("shut out until the user allows it", "return tern.overview()", "✗", "turn on access in Settings")
        allow("read")
        await gives("the first visit asks, and no means no", "return tern.overview()", "✗", "did not allow")
        person.reply = .yes
        await gives("two calls at once ask one question", "const [a] = await Promise.all([tern.overview(), tern.getSettings()]); return a.spaces.length", "1")
        await check("assistants: asked twice in all, by name", person.questions == ["Let “Test app” use Tern?", "Let “Test app” use Tern?"])
        await gives("reading only means reading only", "return tern.open({ address: '\(site)/second.html' })", "✗", "not change anything")
        allow("full")

        // Reading
        await gives(
            "opens a page and waits for it", "globalThis.p = await tern.open({ address: '\(site)/assistant.html' }); return p", "\"title\":\"Assistant page\"",
            "/assistant.html")
        await gives(
            "reads a page as Markdown", "return (await tern.readPage()).text", "# Orders", "- Tea\n- Coffee", "| Tea | 4 |",
            "[the second page](\(site)/second.html?from)", "The end")
        let words = await c.run("return (await tern.readPage()).text")
        await check("assistants: hidden text stays hidden", !words.contains("secret words"))
        await gives(
            "finds things to use", "return (await tern.findElements()).map(e => [e.kind, e.name, e.value, e.options, e.disabled].join('/')).join('\\n')",
            "field/Name/old", "list/Size/Small/Small,Large", "button/Pay///true", "field/Message/hello", "button/Inside", "button/Shadowed",
            "field/Find an order")
        let shot = await c.result("return tern.screenshot()")
        let size = shot.picture.flatMap { NSBitmapImageRep(data: $0) }.map { ($0.pixelsWide, $0.pixelsHigh) } ?? (0, 0)
        await check("assistants: takes pictures (\(size), \((shot.picture?.count ?? 0) / 1024) KB)", size.0 > 300 && size.1 > 300)

        // Using a page
        let press = { (name: String) in
            "const [b] = await tern.findElements({ query: '\(name)' }); await tern.click({ ref: b.ref }); return (await tern.readPage()).text"
        }
        await gives("clicks like a person", press("Add order"), "trusted click 1")
        await gives("clicks inside frames", press("Inside"), "from the frame")
        await gives("clicks inside shadow trees", press("Shadowed"), "from the shadow")
        await gives("says what is in the way", press("Hidden behind"), "✗", "in front of it", "Banner")
        let fill = { (name: String, text: String, more: String) in
            "const [f] = await tern.findElements({ query: '\(name)' }); return tern.type({ ref: f.ref, text: '\(text)'\(more) })"
        }
        await gives("types into a field", fill("Name", "new “name”", ""), "\"value\":\"new “name”\"")
        await gives("adds to a field", fill("Name", " more", ", add: true"), "\"value\":\"new “name” more\"")
        await gives("picks from a list", fill("Size", "large", ""), "\"value\":\"Large\"")
        await gives("types into rich text", fill("Message", "bye", ""), "\"value\":\"bye\"")
        await gives("types and sends", fill("Find an order", "tea", ", submit: true"), "\"title\":\"Sent tea\"")
        await gives(
            "presses keys",
            "await tern.runScript({ code: 'document.activeElement.blur()' }); await tern.pressKey({ key: 'ArrowDown' }); return (await tern.readPage()).text",
            "arrow true")
        await gives("scrolls", "return [(await tern.scroll({ to: 'bottom' })).percent, (await tern.scroll({ to: 'top' })).percent]", "[100,0]")
        await gives(
            "runs scripts in pages", "return tern.runScript({ code: 'return { sum: a + 1, title: document.title }', args: { a: 2 } })",
            "{\"sum\":3,\"title\":\"Sent tea\"}")
        await gives("passes on a page’s errors", "return tern.runScript({ code: 'throw new Error(\"oops\")' })", "✗", "oops")
        await gives(
            "waits for something", "await tern.runScript({ code: 'setTimeout(() => said.textContent = \"late\", 300)' }); return tern.wait({ text: 'late' })",
            "Sent tea")
        await gives("stops waiting", "return tern.wait({ text: 'never', seconds: 0.4 })", "✗", "did not happen in time")
        await gives(
            "old refs are explained",
            "const [a] = await tern.findElements({ query: 'second page' }); await tern.click({ ref: a.ref }); return tern.click({ ref: a.ref })", "✗",
            "Use findElements again")

        // Tabs, Spaces and the rest
        await gives(
            "opens tabs together",
            "const all = await Promise.all([1, 2, 3].map(n => tern.open({ address: '\(site)/second.html?' + n, where: 'background' }))); return all.map(p => p.url.slice(-2)).join()",
            "?1,?2,?3")
        let ids = Array((core.state.space(w.spaceID)?.today ?? []).prefix(3)), list = "['" + ids.joined(separator: "','") + "']"
        await gives(
            "shows a split", "await tern.split({ ids: \(list) }); return (await tern.overview()).spaces[0].tabs.find(t => t.kind === 'split').items.length", "3"
        )
        await gives(
            "separates it", "await tern.split({ ids: \(list), separate: true }); return (await tern.overview()).spaces[0].tabs.some(t => t.kind === 'split')",
            "false")
        await gives(
            "renames and pins",
            "await tern.changeTabs({ action: 'rename', ids: ['\(first)'], value: 'Mine' }); await tern.changeTabs({ action: 'pin', ids: ['\(first)'] }); return (await tern.overview()).spaces[0].pinned.map(t => t.title)",
            "Mine")
        await gives(
            "makes folders and fills them",
            "const f = await tern.changeFolder({ action: 'add', name: 'Kept' }); await tern.moveTabs({ ids: \(list), to: 'folder', folder: f.id }); return (await tern.overview()).spaces[0].pinned.find(t => t.id === f.id).items.map(t => t.id)",
            ids.joined(separator: "\",\""))
        await gives(
            "closes and restores",
            "const p = await tern.open({ address: '\(site)/second.html?gone' }); await tern.changeTabs({ action: 'close' }); const [a] = await tern.search({ in: 'archive', query: 'gone' }); await tern.changeTabs({ action: 'restore', ids: [a.id] }); return (await tern.search({ in: 'tabs', query: 'gone' })).length",
            "1")
        await gives(
            "adds and edits a Space",
            "const s = await tern.changeSpace({ action: 'add', title: 'Trip', icon: '🧳', colors: ['#335566', '#223344'] }); await tern.changeSpace({ action: 'edit', space: 'trip', title: 'Journey' }); const o = await tern.overview(); return o.spaces.find(x => x.id === s.id)",
            "\"title\":\"Journey\"", "🧳", "\"onScreen\":true")
        await gives(
            "uses pages in Spaces out of sight",
            "const tab = (await tern.search({ in: 'tabs', query: 'second.html?2' }))[0].id; const p = await tern.readPage({ tab }); return [p.url, (await tern.overview()).spaces[1].onScreen]",
            "second.html?2", "true")
        await gives(
            "writes and reads notes",
            "const n = await tern.writeNote({ text: 'Plan <b> & more\\n\\nLine two' }); await tern.writeNote({ id: n.id, text: '<h2>Added</h2>', add: true }); return [await tern.readNote(n), (await tern.search({ in: 'tabs', query: 'Plan' }))[0].title]",
            "<p>Plan &lt;b> &amp; more</p><p><br></p><p>Line two</p><h2>Added</h2>", "Plan <b> & more")
        await gives("searches history", "return (await tern.search({ in: 'history', query: 'Assistant' }))[0].url", "/assistant.html")
        let before = w.sidebarShown
        await gives(
            "runs menu commands", "const [c] = await tern.search({ in: 'commands', query: 'sidebar' }); await tern.command({ name: c.name }); return c",
            "\"name\"", "idebar")
        await check("assistants: and the command took effect", w.sidebarShown != before)
        w.command("toggle_sidebar")
        await gives("says what is playing", "return typeof await tern.media({ action: 'status' })", "undefined")

        // Settings
        await gives(
            "changes settings",
            "const { settings } = await tern.getSettings(); await tern.changeSettings({ settings: { toolbar: !settings.toolbar } }); return (await tern.getSettings()).settings.toolbar !== settings.toolbar",
            "true")
        await gives("cannot raise its own access", "return tern.changeSettings({ settings: { assistants: 'full' } })", "✗", "Only the user")
        await gives("rejects settings that make no sense", "return tern.changeSettings({ settings: { toolbar: 'maybe' } })", "✗")

        // Deleting asks every time
        person.questions = []
        person.reply = .no
        await gives("deletes nothing without a yes", "await tern.remove({ what: 'space', id: 'Journey' })", "✗", "did not allow")
        person.reply = .yes
        await gives("deletes with a yes", "await tern.remove({ what: 'space', id: 'Journey' }); return (await tern.overview()).spaces.length", "1")
        await check(
            "assistants: deleting says what goes", person.questions.count == 2 && person.questions.allSatisfy { $0.contains("delete the Space “Journey”") })

        // Passwords
        await gives(
            "cannot type passwords",
            "const p = await tern.open({ address: '\(site)/login.html' }); const f = (await tern.findElements()).find(e => e.kind === 'password field'); return tern.type({ ref: f.ref, text: 'x' })",
            "✗", "Touch ID")
        if let t = w.page {
            _ = try? await t.web.callAsyncJavaScript(
                "document.querySelector('input[type=password]').value = 'hunter2'", arguments: [:], in: nil, contentWorld: .page)
            await gives(
                "runs nothing while a password is on the page",
                "return tern.runScript({ code: 'return document.querySelector(\"input[type=password]\").value' })", "✗", "holds a password")
            await gives("takes no pictures of it either", "return tern.screenshot()", "✗", "holds a password")
            let all = await c.run("return [await tern.findElements(), await tern.readPage({ format: 'html' }), await tern.readPage()]")
            await check("assistants: and reading does not give it away", all.contains("password field") && !all.contains("hunter2"))
            // Another page of the same site could reach into this one.
            w.open(URL(string: site + "/second.html?spy")!, .foreground)
            t.filledIn = await frame(t)
            await gives("nor through a second page of that site", "return tern.runScript({ code: 'return 1' })", "✗", "holds a password")
            t.reload()
            try? await Task.sleep(for: .milliseconds(400))
            await gives("scripts work again once it is gone", "return tern.runScript({ code: 'return 1' })", "1")
            await check("assistants: a page a script ran in is marked", w.page?.isScripted == true)
            w.page?.reload()
            try? await Task.sleep(for: .milliseconds(400))
            await check("assistants: until it loads again", w.page?.isScripted == false)
        }

        // Private windows
        AppDelegate.shared.newPrivateWindow(nil)
        try? await Task.sleep(for: .milliseconds(300))
        await gives("private windows stay out of sight", "const o = await tern.overview(); return o.spaces.length + ' ' + o.page.url", "1 \(site)")
        for win in NSApp.windows.compactMap({ $0 as? BrowserWindow }) where win.model.core.isPrivate { win.close() }

        // Stop
        await check("assistants: the sidebar says who is at work", me.busy?.who == "Test app")
        allow("off")
        await gives("Stop shuts the door", "return tern.overview()", "✗", "turn on access in Settings")
        await check("assistants: and leaves nothing behind", me.busy == nil && !FileManager.default.fileExists(atPath: Assistant.socket.path))
        await servers(core, w, site)
        leave()
    }

    /// The other way round: Tern using tools of other MCP servers.
    private func servers(_ core: Core, _ w: WindowModel, _ site: String) async {
        Servers.shared.all.forEach(Servers.shared.remove)
        let all = Servers.shared, tool = ProcessInfo.processInfo.environment["TERN_TEST_TOOL"] ?? ""
        func add(_ name: String, _ place: String, _ token: String = "") async -> String {
            do {
                try await all.add(name: name, place: place, token: token)
                return ""
            } catch { return error.localizedDescription }
        }
        func run(_ s: String, _ tool: String, _ arguments: JSON = [:]) async -> MCPClient.Outcome {
            guard let server = all.all.first(where: { $0.name == s }), let t = server.tools.first(where: { $0.name == tool }) else {
                return .init(text: "no \(tool)")
            }
            do { return try await all.run(t, of: server, arguments) } catch { return .init(text: "threw " + error.localizedDescription) }
        }
        async let a = add("New program", "'\(tool)' server new"), b = add("Old program", "'\(tool)' server old")
        async let c = add("New address", site + "/mcp/new", "open-sesame"), d = add("Old address", site + "/mcp/old"),
            e = add("Tern itself", "'\(Agent.program)' mcp")
        let said = await [a, b, c, d, e]
        await check("servers: programs and addresses of both ages connect \(said.filter { !$0.isEmpty })", said.allSatisfy(\.isEmpty))
        await check(
            "servers: every page of tools is read",
            all.all.filter { $0.name != "Tern itself" }.allSatisfy { $0.tools.map(\.name) == ["add_task", "list_tasks", "fail"] })
        for s in ["New program", "Old program", "New address", "Old address"] {
            let o = await run(s, "add_task", ["title": "Täsk", "hours": 3])
            await check("servers: \(s) runs a tool (\(o.text))", o.text.hasPrefix("Added {\"hours\":3,") && o.pictures.count == 1 && !o.failed)
        }
        let listed = await run("New program", "list_tasks"), failed = await run("Old address", "fail"),
            own = await run("Tern itself", "search", ["query": "click"])
        await check("servers: data without text is shown", listed.text.contains("Paint"))
        await check("servers: a tool’s failure is shown as one", failed.failed && failed.text == "The list is full.")
        await check("servers: Tern can use its own server", own.text.contains("tern.click("))
        let refused = await add("x", site + "/mcp/new", "wrong"), missing = await add("x", "no-such-program-here"),
            open = await add("x", "http://example.com/mcp"), count = all.all.count
        await check("servers: a wrong token is explained", refused.contains("access token"))
        await check("servers: a missing program is explained (\(missing))", missing.contains("not found"))
        await check("servers: plain http is refused", open.contains("https"))
        await check("servers: none of those were kept (\(all.all.map(\.name)))", count == 5)

        let rows = all.suggest("add ta"), program = all.all.first { $0.name == "New program" }, fields = program?.tools[0].fields ?? []
        await check("servers: tools show up in the command bar", rows.count == 4 && rows.allSatisfy { $0.title == "Add Task" })
        await check("servers: other words do not bring them up", all.suggest("weather").isEmpty)
        await check(
            "servers: a form knows its fields",
            fields.map(\.name) == ["title", "hours", "size", "tags", "urgent", "url"] && fields[0].isNeeded && fields[1].start == "2"
                && fields[2].kind == .choice(["small", "large"]) && fields[3].kind == .json)
        await check(
            "servers: and checks what is typed",
            (try? fields[0].value("")) == nil && (try? fields[1].value("x")) == nil && (try? fields[1].value("4")) == 4 && (try? fields[3].value("[1]")) == [1])
        if let r = rows.first { w.run(r) }
        await check(
            "servers: choosing one opens its form",
            {
                if case .tool(_, "add_task") = w.overlay { return true }
                return false
            }())
        w.overlay = nil
        let key = all.all.first { $0.name == "New address" }
        all.quit()
        let again = await run("New address", "list_tasks")
        await check("servers: the token is remembered", key != nil && again.text.contains("Paint"))
        all.all.forEach(all.remove)
        await check("servers: removing leaves nothing", all.all.isEmpty)
    }
    private func frame(_ t: WebTab) async -> WKFrameInfo? {
        final class Catch: NSObject, WKScriptMessageHandler {
            var got: WKFrameInfo?
            func userContentController(_: WKUserContentController, didReceive m: WKScriptMessage) { got = m.frameInfo }
        }
        let c = Catch(), u = t.web.configuration.userContentController
        u.add(c, contentWorld: .defaultClient, name: "ternTest")
        _ = try? await t.web.callAsyncJavaScript("webkit.messageHandlers.ternTest.postMessage(1)", arguments: [:], in: nil, contentWorld: .defaultClient)
        try? await Task.sleep(for: .milliseconds(50))
        u.removeScriptMessageHandler(forName: "ternTest", contentWorld: .defaultClient)
        return c.got
    }
}
