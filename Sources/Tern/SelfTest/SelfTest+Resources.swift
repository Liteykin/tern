import AppKit
import TernCore
import WebKit

/// Measures what browsing costs: `swift run dev measure`. Not among the usual suites, because these judge nothing.
extension SelfTest {
    func resources(_ part: String) async {
        let core = Core.shared, win = AppDelegate.shared.browserWindow(for: core), w = win.model
        win.setFrame(NSRect(x: 80, y: 80, width: 1280, height: 820), display: true)
        win.orderFrontRegardless()
        let tool = ProcessInfo.processInfo.environment["TERN_TEST_TOOL"] ?? "", full = ProcessInfo.processInfo.environment["TERN_DETAILS"] != nil
        func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func report(_ what: String) async {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = ["usage", "\(ProcessInfo.processInfo.processIdentifier)", "3"]
            p.standardOutput = out
            await withCheckedContinuation { c in
                p.terminationHandler = { _ in c.resume() }
                try? p.run()
            }
            let lines = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
            print(what.padding(toLength: 30, withPad: " ", startingAt: 0), "\(core.pool.live.count) awake |", lines.first ?? "", "|", lines.last ?? "")
            if full { for line in lines.dropFirst().dropLast() { print("     ", line) } }
        }
        func ready() async {
            for _ in 0..<100 where w.page?.title != "Heavy page ready" || w.page?.loading == true { await pause(0.05) }
            await pause(0.15)
        }
        func address(_ n: Int, _ host: String) -> URL { URL(string: "http://\(host):\(base)/heavy.html?\(n)")! }
        let hosts = "abcdefgh".map { "\($0).localhost" }
        switch part {
        case "one-site", "many-sites":
            await report("no page")
            for n in 0..<8 {
                w.open(address(n, part == "one-site" ? "localhost" : hosts[n]), .foreground)
                await ready()
            }
            await report("8 pages")
            await pause(34)
            await report("half a minute later")
            for t in core.pool.live.values where t !== w.page { t.lastShown = Date(timeIntervalSinceNow: -3601) }
            core.pool.trim()
            await pause(3)
            await report("an hour later")
        case "going-back":
            for n in 0..<6 {
                if n == 0 {
                    w.open(address(n, hosts[n]), .foreground)
                } else {
                    w.page?.title = ""
                    w.page?.load(address(n, hosts[n]))
                }
                await ready()
            }
            await report("6 sites in one tab")
            w.open(address(9, "localhost"), .foreground)
            await ready()
            await report("another tab in front")
            for t in core.pool.live.values where t !== w.page { t.lastShown = Date(timeIntervalSinceNow: -301) }
            core.pool.trim()
            await pause(2)
            await report("five minutes later")
            for id in w.space.today { w.close(id) }
            await pause(2)
            await report("every tab closed")
        default:
            func own(_ what: String) {
                print(what.padding(toLength: 34, withPad: " ", startingAt: 0), String(format: "%6.1f MB", WebTab.footprint(of: getpid())))
            }
            own("a window")
            w.open(URL(string: "http://localhost:\(base)/index.html")!, .foreground)
            await pause(1.5)
            own("one page")
            for n in 0..<40 { _ = core.change { $0.openTab("http://localhost:\(base)/second.html?\(n)", in: w.spaceID) } }
            await pause(1)
            own("40 more tabs, asleep")
            for n in 0..<6 {
                w.open(URL(string: "http://localhost:\(base)/second.html?a\(n)")!, .foreground)
                await pause(0.4)
            }
            own("6 more pages, awake")
            for _ in 0..<3 {
                w.overlay = .command(editing: false)
                await pause(0.4)
                w.dismiss()
                await pause(0.4)
            }
            own("command bar, three times")
            for id in w.space.today.prefix(4) {
                w.point(at: id)
                await pause(0.9)
                w.point(at: nil)
            }
            await pause(0.5)
            own("hover cards")
            w.library = .history
            await pause(0.8)
            own("library open")
            w.library = nil
            await pause(0.6)
            own("library closed")
            AppDelegate.shared.showSettings(nil)
            await pause(1)
            let tabs = NSApp.windows.compactMap { $0.contentViewController as? NSTabViewController }.first
            for n in 0..<(tabs?.tabViewItems.count ?? 0) {
                tabs?.selectedTabViewItemIndex = n
                await pause(0.4)
                own("  " + (tabs?.tabViewItems[n].label ?? ""))
            }
            own("settings open, every tab")
            tabs?.view.window?.close()
            await pause(1.5)
            own("settings closed")
            for _ in 0..<3 {
                w.toggleSidebar()
                await pause(0.5)
                w.toggleSidebar()
                await pause(0.5)
            }
            own("sidebar, three times")
            core.pool.trim(short: true)
            await pause(2)
            own("pages asleep")
        }
        if ProcessInfo.processInfo.environment["TERN_WAIT"] != nil {
            print("waiting")
            await pause(600)
        }
        for t in core.pool.live.keys { core.pool.unload(t) }
        finish()
    }
}
