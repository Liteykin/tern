import AVFoundation
import AppKit
import TernCore
import UserNotifications
import WebKit

/// Notifications of extensions, shown by the Mac in the usual place.
@available(macOS 15.4, *)
@MainActor final class Notices: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notices()
    private var shown: [String: [String: JSON]] = [:]
    /// What the self-test sees instead of the Mac's notifications.
    var standIn: ((UNNotificationRequest) -> Void)?
    private lazy var center: UNUserNotificationCenter = {
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        return c
    }()

    func all(of a: AddOn) -> [String] { (shown[a.id] ?? [:]).keys.sorted() }
    var isAllowed: Bool { get async { if standIn != nil { true } else { await center.notificationSettings().authorizationStatus != .denied } } }

    func show(_ id: String, _ options: JSON, for a: AddOn) async throws {
        var all = shown[a.id]?[id] ?? [:]
        for (k, v) in options.object ?? [:] { all[k] = v }
        shown[a.id, default: [:]][id] = all
        let note = UNMutableNotificationContent()
        note.title = all.title.string ?? a.name
        note.subtitle = all.contextMessage.string ?? ""
        note.body = [all.message.string, all.items.array?.map { "\($0.title.string ?? ""): \($0.message.string ?? "")" }.joined(separator: "\n")]
            .compactMap(\.self).joined(separator: "\n")
        if let percent = all.progress.int { note.body += "\n\(percent) %" }
        note.threadIdentifier = a.id
        note.userInfo = ["extension": a.id, "id": id]
        if all.silent.bool != true { note.sound = .default }
        if let picture = picture(all.imageUrl.string ?? all.iconUrl.string, of: a) { note.attachments = [picture] }
        let buttons = (all.buttons.array ?? []).prefix(2).enumerated().map { UNNotificationAction(identifier: "\($0)", title: $1.title.string ?? "") }
        let kind = UNNotificationCategory(identifier: a.id + id, actions: buttons, intentIdentifiers: [], options: .customDismissAction)
        note.categoryIdentifier = kind.identifier
        let request = UNNotificationRequest(identifier: a.id + "/" + id, content: note, trigger: nil)
        if let standIn { return standIn(request) }
        guard try await center.requestAuthorization(options: [.alert, .sound]) else { return }
        center.setNotificationCategories(await center.notificationCategories().filter { $0.identifier != kind.identifier }.union([kind]))
        try await center.add(request)
    }
    /// Pictures come as data or as files of the extension. The Mac moves the file away, so it gets a copy.
    private func picture(_ address: String?, of a: AddOn) -> UNNotificationAttachment? {
        guard let address, let url = URL(string: address, relativeTo: a.context?.baseURL), url.scheme == "data" || url.host() == a.id else { return nil }
        let file = url.scheme == "data" ? url : a.folder.appending(path: url.path())
        guard let data = try? Data(contentsOf: file),
            let png = NSImage(data: data)?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
        else { return nil }
        let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
        return (try? png.write(to: copy)).flatMap { try? UNNotificationAttachment(identifier: "", url: copy) }
    }
    func clear(_ id: String, of a: AddOn) -> Bool {
        guard shown[a.id]?.removeValue(forKey: id) != nil else { return false }
        if standIn == nil { center.removeDeliveredNotifications(withIdentifiers: [a.id + "/" + id]) }
        a.ears.tell("notifications.onClosed", .string(id), false)
        return true
    }

    /// The user did something with a notification.
    func answered(_ id: String, of owner: String, _ action: String) {
        guard let a = Extensions.shared[owner] else { return }
        switch action {
        case UNNotificationDefaultActionIdentifier: a.ears.tell("notifications.onClicked", .string(id))
        case UNNotificationDismissActionIdentifier:
            shown[owner]?[id] = nil
            a.ears.tell("notifications.onClosed", .string(id), true)
        default: a.ears.tell("notifications.onButtonClicked", .string(id), .int(Int(action) ?? 0))
        }
    }
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        let info = r.notification.request.content.userInfo, action = r.actionIdentifier
        guard let owner = info["extension"] as? String, let id = info["id"] as? String else { return }
        await answered(id, of: owner, action)
    }
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}

/// Reads texts aloud for extensions.
@MainActor final class Voice: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = Voice()
    let speech = AVSpeechSynthesizer()
    private var waiting: [CheckedContinuation<Void, Never>] = []
    override init() {
        super.init()
        speech.delegate = self
    }
    func say(_ text: String, _ options: JSON) {
        if options.enqueue.bool != true { speech.stopSpeaking(at: .immediate) }
        let line = AVSpeechUtterance(string: text)
        line.voice =
            AVSpeechSynthesisVoice.speechVoices().first { $0.name == options.voiceName.string }
            ?? options.lang.string.flatMap(AVSpeechSynthesisVoice.init(language:))
        // Chrome counts 1 as normal, and so does the pitch here. The speed has a scale of its own.
        line.rate = min(
            max(AVSpeechUtteranceDefaultSpeechRate * Float(options.rate.double ?? 1), AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        line.pitchMultiplier = Float(min(max(options.pitch.double ?? 1, 0.5), 2))
        line.volume = Float(options.volume.double ?? 1)
        speech.speak(line)
    }
    /// Waits until nothing is being said.
    func finished() async { if speech.isSpeaking { await withCheckedContinuation { waiting.append($0) } } }
    private func done() {
        guard !speech.isSpeaking else { return }
        for w in waiting { w.resume() }
        waiting = []
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { Task { await done() } }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { Task { await done() } }
}

/// Keeps an eye on the Mac for extensions that want to know, and only while there are any.
@available(macOS 15.4, *)
final class Watch {
    static let shared = Watch()
    var idleAfter: [String: Double] = [:]
    private var isLocked = false
    private var timer: Timer?
    private var said: [String: String] = [:]
    private var awake: [String: any NSObjectProtocol] = [:]

    private init() {
        let center = DistributedNotificationCenter.default()
        for (name, on) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            center.addObserver(forName: .init(name), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    Watch.shared.isLocked = on
                    Watch.shared.look()
                }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Extensions.shared.tell("system.display.onDisplayChanged") }
        }
    }

    /// How long nobody has touched the Mac. The self-test says so itself.
    var idle: () -> Double = { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) }
    func state(after seconds: Double) -> String { isLocked ? "locked" : idle() >= seconds ? "idle" : "active" }

    private var listeners: [AddOn] { Extensions.shared.running.filter { $0.ears.hears("idle.onStateChanged") } }
    func adjust() {
        if listeners.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in MainActor.assumeIsolated { Watch.shared.look() } }
            timer?.tolerance = 5
        }
    }
    func look() {
        for a in listeners {
            let now = state(after: idleAfter[a.id] ?? 60)
            if now != said[a.id] ?? "active" { a.ears.tell("idle.onStateChanged", .string(now)) }
            said[a.id] = now
        }
    }

    func keepAwake(for id: String, display: Bool) {
        letSleep(id)
        awake[id] = ProcessInfo.processInfo.beginActivity(
            options: display ? [.idleDisplaySleepDisabled, .idleSystemSleepDisabled] : .idleSystemSleepDisabled, reason: "An extension asked for it")
    }
    func letSleep(_ id: String) { if let old = awake.removeValue(forKey: id) { ProcessInfo.processInfo.endActivity(old) } }
}
