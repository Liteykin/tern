import AppKit
import TernCore
import WebKit

extension SelfTest {
    /// Downloads, sound and tracker blocking.
    func web() async {
        let (core, _, w, _, page, first) = await stage()
        let got = Downloads.shared, folder = ProcessInfo.processInfo.environment["TERN_DOWNLOADS"] ?? ""

        let play = "return await document.getElementById('sound').play().then(() => 'ok', e => e.name + ': ' + e.message)"
        let fresh = await ask(w.page, play)
        await check("sound: a page can play (\(fresh))", fresh == "ok")
        _ = await ask(w.page, "document.getElementById('sound').pause(); return ''")

        // Downloads
        await click(w, "file")
        await check(
            "download: a file arrives whole",
            got.entries.first?.done == true && (try? String(contentsOfFile: folder + "/report.txt", encoding: .utf8)) == "tide table\n")
        await check("download: the page stays put", w.page?.url == page && w.page?.failure == nil)
        await click(w, "binary")
        await check(
            "download: files the browser cannot show are saved", got.entries.first?.file?.lastPathComponent == "data.bin" && got.entries.first?.done == true)
        await click(w, "fileblank")
        await check("download: a repeat gets its own name", got.entries.first?.file?.lastPathComponent == "report 2.txt" && got.entries.first?.done == true)
        await check("download: no empty tab is left behind", w.space.today == [first] && w.selectedID == first)
        await click(w, "slow")
        await check("download: progress is reported", got.entries.first?.file?.lastPathComponent == "slow.zip" && (got.entries.first?.fraction ?? 0) > 0.01)
        if let d = got.entries.first { got.cancel(d) }
        await check("download: cancelling ends it", got.entries.first?.done == true && got.entries.first?.status == "Cancelled")
        await check("download: a cancelled file is removed", !FileManager.default.fileExists(atPath: folder + "/slow.zip"))

        // Sound
        func muted() -> Bool {
            let call = Selector(("_mediaMutedState"))
            typealias Call = @convention(c) (AnyObject, Selector) -> UInt
            guard let web = w.page?.web, web.responds(to: call) else { return false }
            return unsafeBitCast(web.method(for: call), to: Call.self)(web, call) & 1 == 1
        }
        /// Asks the embedded page, which is the only way in for a script outside it.
        func inner(_ what: String) async {
            _ = await ask(w.page, "document.getElementById('inner').contentWindow.postMessage('\(what)', '*'); return ''")
        }
        await check("sound: a quiet page has no mark", !core.pool.playing.contains(first))
        let after = await ask(w.page, play)
        await check("sound: a page can still play after downloads (\(after))", after == "ok")
        let new = await ask(
            w.page,
            "const a = new Audio('/silence.wav?new'); return await Promise.race([a.play().then(() => { a.pause(); return 'ok' }, e => e.name + ': ' + e.message), new Promise(r => setTimeout(() => r('no answer'), 3000))])"
        )
        await check("sound: new sound loads after downloads (\(new))", new == "ok")
        await check("sound: a playing page is marked", core.pool.playing.contains(first))
        _ = await ask(w.page, "document.getElementById('sound').pause(); return ''")
        await check("sound: the mark goes when it stops", !core.pool.playing.contains(first))
        await inner("play")
        await check("sound: an embedded player is marked too", core.pool.playing.contains(first))
        await check("sound: nothing is muted yet", !muted())
        core.pool.toggleMute(first)
        await check("sound: mute silences the whole page", muted())
        w.page?.reload()
        await pause(200)
        await ready(w.page)
        await check("sound: mute lasts through a reload", muted())
        core.pool.toggleMute(first)
        await check("sound: unmute works", !muted())

        // Passkeys, which only work with Apple's permission
        if !Passkeys.isAllowed {
            let seen = await ask(w.page, "return typeof window.PublicKeyCredential + ' ' + ('PublicKeyCredential' in window)")
            await check("passkeys: sites see that there are none", seen == "undefined false")
            w.toast = nil
            _ = await ask(
                w.page, "await navigator.credentials.get({ mediation: 'conditional', publicKey: { challenge: new Uint8Array(16) } }).catch(() => 0); return ''")
            await pause(200)
            await check("passkeys: a site that only looks quietly is not mentioned", w.toast == nil)
            let answer = await ask(
                w.page,
                "return await navigator.credentials.get({ publicKey: { challenge: new Uint8Array(16) } }).then(() => 'yes', e => e.name + ' ' + (e instanceof DOMException))"
            )
            await check("passkeys: a site that insists gets a no it understands", answer == "NotAllowedError true")
            await check("passkeys: and the user is told", w.toast?.contains("Passkeys") == true)
        }

        // Tracker blocking
        let tried = "return await fetch(url, { mode: 'no-cors' }).then(() => 'reached', () => 'blocked')"
        let tracker = await ask(w.page, tried.replacingOccurrences(of: "url", with: "'https://www.google-analytics.com/analytics.js'"))
        let plain = await ask(w.page, tried.replacingOccurrences(of: "url", with: "'https://example.com/'"))
        await check("blocking: a tracker is stopped", tracker == "blocked")
        await check("blocking: other sites still load", plain == "reached")
        leave()
    }
}
