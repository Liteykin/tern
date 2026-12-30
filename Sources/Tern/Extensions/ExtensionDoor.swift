import AppKit
import SwiftUI
import TernCore
import WebKit

/// What WebKit asks of the browser when an extension does something.
@available(macOS 15.4, *)
extension Extensions: WKWebExtensionControllerDelegate {
    private var windows: [WindowModel] { NSApp.orderedWindows.compactMap { ($0 as? BareWindow)?.model }.filter { !$0.core.isPrivate } }
    /// The window to do things in.
    var front: WindowModel? { windows.first { $0.window?.isKeyWindow == true } ?? windows.first }

    func webExtensionController(_ c: WKWebExtensionController, openWindowsFor x: WKWebExtensionContext) -> [any WKWebExtensionWindow] { windows }
    func webExtensionController(_ c: WKWebExtensionController, focusedWindowFor x: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { front }

    // MARK: Tabs, windows and pages

    func webExtensionController(_ c: WKWebExtensionController, openNewTabUsing t: WKWebExtension.TabConfiguration, for x: WKWebExtensionContext) async throws
        -> (any WKWebExtensionTab)?
    {
        let asked = (t.window as? WindowModel).flatMap { $0.lone == nil ? $0 : nil }
        let w = asked ?? AppDelegate.shared.browserWindow(for: .shared).model
        guard let face = w.add(t.url ?? URL(string: "about:blank")!, isActive: t.shouldBeActive) else { return nil }
        if t.shouldBePinned { Core.shared.change { $0.togglePin(face.id) } }
        if t.shouldBeMuted { Core.shared.pool.toggleMute(face.id) }
        return face
    }

    func webExtensionController(_ c: WKWebExtensionController, openNewWindowUsing w: WKWebExtension.WindowConfiguration, for x: WKWebExtensionContext)
        async throws
        -> (any WKWebExtensionWindow)?
    {
        guard !w.shouldBePrivate else { throw Oops("Extensions do not work in private windows.") }
        let urls = w.tabURLs, frame = w.frame
        func place(_ window: NSWindow?) {
            guard let window else { return }
            if frame.minX.isFinite, frame.minY.isFinite { window.setFrameOrigin(frame.origin) }
            if frame.width.isFinite, frame.height.isFinite { window.setContentSize(frame.size) }
        }
        if w.windowType == .popup, let url = urls.first {
            let size = NSSize(width: frame.width.isFinite ? frame.width : 420, height: frame.height.isFinite ? frame.height : 620)
            let t = WebTab(id: UUID().uuidString, core: .shared, profile: Core.shared.state.spaces[0].profile, listed: false, for: url)
            t.load(url)
            let l = LittleTern.show(t, popup: size)
            if frame.minX.isFinite, frame.minY.isFinite { l.window.setFrameOrigin(frame.origin) }
            return l.model
        }
        let new = AppDelegate.shared.openWindow()
        place(new.window)
        for (n, url) in urls.enumerated() { new.add(url, isActive: n == 0) }
        return new
    }

    func webExtensionController(_ c: WKWebExtensionController, openOptionsPageFor x: WKWebExtensionContext) async throws { self[x]?.openOptions() }

    // MARK: Permissions

    func webExtensionController(
        _ c: WKWebExtensionController, promptForPermissions p: Set<WKWebExtension.Permission>, in t: (any WKWebExtensionTab)?, for x: WKWebExtensionContext
    ) async -> (Set<WKWebExtension.Permission>, Date?) {
        guard let a = self[x], await allows(a, p.map(\.rawValue).sorted()) else { return ([], nil) }
        a.record.granted.formUnion(p.map(\.rawValue))
        return (p, nil)
    }
    func webExtensionController(
        _ c: WKWebExtensionController, promptForPermissionMatchPatterns p: Set<WKWebExtension.MatchPattern>, in t: (any WKWebExtensionTab)?,
        for x: WKWebExtensionContext
    ) async -> (Set<WKWebExtension.MatchPattern>, Date?) {
        guard let a = self[x], await allows(a, sites: p.map(\.string)) else { return ([], nil) }
        a.record.sites.formUnion(p.map(\.string))
        return (p, nil)
    }
    func webExtensionController(
        _ c: WKWebExtensionController, promptForPermissionToAccess u: Set<URL>, in t: (any WKWebExtensionTab)?, for x: WKWebExtensionContext
    ) async -> (Set<URL>, Date?) {
        // Asked for each page that loads without an extension being allowed there. A question every time would be a nuisance, so the button is the way.
        ([], nil)
    }
    /// Asks whether an extension may have something it did not ask for when it was added.
    func allows(_ a: AddOn, _ permissions: [String] = [], sites: [String] = []) async -> Bool {
        let json: JSON = [
            "name": .string(a.name), "version": "1", "permissions": .array(permissions.map(JSON.string)), "host_permissions": .array(sites.map(JSON.string)),
        ]
        let q = NSAlert(), powers = ExtensionManifest(json).powers
        q.messageText = "Allow “\(a.name)” to do more?"
        q.informativeText = powers.isEmpty ? "It wants to use: \(permissions.joined(separator: ", "))." : powers.map { "•  \($0)" }.joined(separator: "\n")
        if let icon = a.icon(64) { q.icon = icon }
        q.addButton(withTitle: "Allow")
        q.addButton(withTitle: "Don’t Allow")
        return await answer(q, in: front?.window)
    }

    // MARK: Buttons

    func webExtensionController(_ c: WKWebExtensionController, didUpdate action: WKWebExtension.Action, forExtensionContext x: WKWebExtensionContext) {
        self[x]?.look += 1
    }
    func webExtensionController(_ c: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action, for x: WKWebExtensionContext) async throws {
        guard let a = self[x], let w = front, let view = w.window?.contentView, let pop = action.popupPopover else { return }
        if let button = w.anchor(for: a.id), button.window != nil, !button.visibleRect.isEmpty {
            return pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
        // With the sidebar away it hangs from the top of the page.
        let x = w.lone != nil ? view.bounds.width - 120 : w.sidebarShown ? w.sidebarStart + w.sidebarWidth - 60 : 60
        pop.show(
            relativeTo: NSRect(x: x, y: view.isFlipped ? 8 : view.bounds.height - 40, width: 32, height: 32), of: view,
            preferredEdge: view.isFlipped ? .maxY : .minY)
    }

    // MARK: Messages

    /// Tern's bridge talks to Tern this way. Everything else is for apps on this Mac.
    func webExtensionController(
        _ c: WKWebExtensionController, sendMessage message: Any, toApplicationWithIdentifier app: String?, for x: WKWebExtensionContext
    ) async throws -> Any? {
        guard let a = self[x] else { return nil }
        let said = JSON(bridging: message)
        guard app == "tern" else { return try await host(app, for: a).ask(said).bridged }
        if let failure = said.fail.string { throw Oops(failure) }
        if let fault = said.fault.string {
            a.note(fault, in: said.page.string ?? "")
            return nil
        }
        if let events = said.listen.array {
            a.ears.listen(events.compactMap(\.string).sorted())
            Watch.shared.adjust()
            return nil
        }
        if said.events.bool == true { return a.ears.collect().bridged }
        if said.granted.bool == true { return Array(a.record.granted) }
        guard let name = said.call.string else { return nil }
        do { return ["value": try await ExtensionCalls(a, front).answer(name, said.args.array ?? []).bridged] } catch {
            return ["error": error.localizedDescription]
        }
    }

    /// Not an async function on purpose: that would begin a moment later, and WebKit drops what a port is told before it has a handler.
    func webExtensionController(
        _ c: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort, for x: WKWebExtensionContext,
        completionHandler done: @escaping ((any Error)?) -> Void
    ) {
        guard let a = self[x] else { return done(nil) }
        if port.applicationIdentifier == "tern" {
            a.ears.connect(port)
            return done(nil)
        }
        let (said, line) = AsyncStream.makeStream(of: JSON.self)
        port.messageHandler = { message, _ in line.yield(JSON(bridging: message)) }
        port.disconnectHandler = { _ in line.finish() }
        Task {
            do {
                let talk = try await host(port.applicationIdentifier, for: a).start()
                done(nil)
                Task {
                    for await message in said { await talk.say(message) }
                    talk.end()
                }
                for await answer in talk.answers { try? await port.sendMessage(answer.bridged) }
                line.finish()
                if !port.isDisconnected { port.disconnect(throwing: Oops("Native host has exited.")) }
            } catch { done(error) }
        }
    }

    /// The program an extension wants to talk to. It must have named this extension itself.
    private func host(_ name: String?, for a: AddOn) async throws -> NativeHost {
        guard let name, a.may("nativeMessaging") else { throw NativeHost.Refusal.missing }
        let host = try NativeHost(name, for: a.id, firefoxID: a.manifest?.firefoxID, in: Self.hosts)
        let key = "app:" + name
        // An ID that no store vouches for proves nothing.
        if !a.record.isVouched, !a.record.granted.contains(key) {
            let q = NSAlert()
            q.messageText = "Let “\(a.name)” work with \(host.program.deletingPathExtension().lastPathComponent)?"
            q.informativeText =
                "The extension did not come from a store, so Tern cannot tell who made it. It wants to talk to a program on this Mac:\n\(host.program.path)"
            q.addButton(withTitle: "Allow")
            q.addButton(withTitle: "Don’t Allow")
            guard await answer(q, in: front?.window) else { throw NativeHost.Refusal.forbidden }
            a.record.granted.insert(key)
        }
        return host
    }
    /// The self-test has a folder of its own, so that it never starts a program that belongs to the user.
    private static let hosts = Core.isTrial ? [Core.folder.appending(path: "NativeMessagingHosts")] : NativeHost.folders
}
