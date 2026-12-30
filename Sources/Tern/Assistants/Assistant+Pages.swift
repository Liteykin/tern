import AppKit
import TernCore
import WebKit

/// Using pages the way a person does.
extension Assistant {
    func about(_ tab: WebTab, _ more: [String: JSON] = [:]) -> JSON {
        var r: [String: JSON] = ["tab": .string(tab.id), "title": .string(tab.title), "url": .string(tab.url?.absoluteString ?? "")]
        if let failure = tab.failure { r["problem"] = .string("\(failure)") }
        return .object(r.merging(more) { $1 })
    }

    func settle(_ tab: WebTab, _ patience: Duration) async {
        let end = ContinuousClock.now + patience
        while tab.loading || (tab.web.url == nil && tab.failure == nil), .now < end { try? await Task.sleep(for: .milliseconds(80)) }
    }

    /// Gives a click or key time to start loading something, then waits for it.
    func after(_ tab: WebTab) async -> JSON {
        try? await Task.sleep(for: .milliseconds(150))
        await settle(tab, .seconds(10))
        return about(tab)
    }

    /// Whether a password is in reach of scripts here. Pages of one site can reach into each other.
    func holdsPassword(_ tab: WebTab) async -> Bool {
        for page in Core.shared.pool.live.values where page === tab || (page.filledIn != nil && page.url?.host == tab.url?.host) {
            if await page.holdsPassword() { return true }
        }
        return await tab.holdsPassword()
    }

    /// Runs the page tools in a world the page itself cannot see.
    @discardableResult func js(_ tab: WebTab, _ code: String, _ arguments: [String: JSON] = [:]) async throws -> JSON {
        JSON(
            bridging: try await Self.explained {
                try await tab.web.callAsyncJavaScript(PageTools.script + code, arguments: arguments.mapValues(\.bridged), in: nil, contentWorld: .defaultClient)
            })
    }

    /// Lets errors speak in the script's own words.
    static func explained(_ run: () async throws -> Any?) async throws -> Any? {
        do { return try await run() } catch { throw Oops((error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription) }
    }

    func picture(_ tab: WebTab, full: Bool) async throws -> Data {
        let how = WKSnapshotConfiguration()
        how.afterScreenUpdates = false
        if full {
            let size = try await js(tab, "return [document.documentElement.scrollWidth, Math.min(document.documentElement.scrollHeight, 12000)]")
            if let width = size[0].double, let height = size[1].double { how.rect = CGRect(x: 0, y: 0, width: width, height: height) }
        }
        guard let image = try? await tab.web.takeSnapshot(configuration: how), let raw = image.tiffRepresentation, let drawn = NSBitmapImageRep(data: raw)
        else {
            throw Oops("This page has not been drawn yet. Show its tab first.")
        }
        // One pixel per point is enough to read, and keeps the picture small.
        let scale = min(1, 1400 / image.size.width), width = Int(image.size.width * scale), height = Int(image.size.height * scale)
        guard
            let small = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0,
                bitsPerPixel: 0)
        else { throw Oops("No picture could be made.") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: small)
        NSGraphicsContext.current?.imageInterpolation = .high
        drawn.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = small.representation(using: .jpeg, properties: [.compressionFactor: 0.75]) else { throw Oops("No picture could be made.") }
        return data
    }

    /// A real click where the element is, so the page cannot tell it from the user's. Pages out of sight get a scripted one.
    func click(_ tab: WebTab, _ ref: String, double: Bool) async throws {
        let at = try await js(tab, "return aim(byRef(ref))", ["ref": .string(ref)])
        if let cover = at.covered.string { throw Oops("Something is in front of it: \(cover)") }
        guard let window = tab.web.window, let x = at.x.double, let y = at.y.double else {
            try await js(tab, "byRef(ref).click()", ["ref": .string(ref)])
            return
        }
        let zoom = tab.web.pageZoom * tab.web.magnification, point = tab.web.convert(NSPoint(x: x * zoom, y: y * zoom), to: nil)
        for count in 1...(double ? 2 : 1) {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(
                    with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: count,
                    pressure: 1)
                guard let event else { continue }
                if kind == .leftMouseDown { tab.web.mouseDown(with: event) } else { tab.web.mouseUp(with: event) }
            }
        }
    }

    private static let keys: [String: (code: UInt16, text: String)] = [
        "enter": (36, "\r"), "return": (36, "\r"), "tab": (48, "\t"), "escape": (53, "\u{1b}"), "backspace": (51, "\u{7f}"), "delete": (117, "\u{F728}"),
        "space": (49, " "),
        "arrowleft": (123, "\u{F702}"), "arrowright": (124, "\u{F703}"), "arrowdown": (125, "\u{F701}"), "arrowup": (126, "\u{F700}"),
        "home": (115, "\u{F729}"), "end": (119, "\u{F72B}"), "pageup": (116, "\u{F72C}"), "pagedown": (121, "\u{F72D}"),
    ]

    func press(_ tab: WebTab, _ key: String) async throws {
        var parts = key.split(separator: "+").map { $0.lowercased() }
        guard let last = parts.popLast() else { throw Oops("`key` is empty.") }
        var held: NSEvent.ModifierFlags = []
        for part in parts {
            switch part {
            case "cmd", "meta", "command": held.insert(.command)
            case "ctrl", "control": held.insert(.control)
            case "alt", "option": held.insert(.option)
            case "shift": held.insert(.shift)
            default: throw Oops("“\(part)” is not a modifier key.")
            }
        }
        guard let (code, text) = Self.keys[last] ?? (last.count == 1 ? (0, held.contains(.shift) ? last.uppercased() : last) : nil) else {
            throw Oops("There is no key “\(last)”.")
        }
        guard let window = tab.web.window else { throw Oops("Show this tab before pressing keys in it.") }
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(
                with: kind, location: .zero, modifierFlags: held, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
            guard let event else { continue }
            if kind == .keyUp {
                tab.web.keyUp(with: event)
            } else if held.contains(.command) {
                _ = tab.web.performKeyEquivalent(with: event)
            } else {
                tab.web.keyDown(with: event)
            }
        }
        try await Task.sleep(for: .milliseconds(20))
    }
}
