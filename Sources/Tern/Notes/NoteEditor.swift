import AppKit
import TernCore
import WebKit

/// A note is a page whose body can be edited, so it works anywhere a tab does.
@MainActor final class NoteEditor: NSObject, WKScriptMessageHandler {
    weak var tab: WebTab?

    static func attach(to tab: WebTab) {
        let e = NoteEditor()
        e.tab = tab
        tab.web.configuration.userContentController.add(e, contentWorld: .defaultClient, name: "note")
    }

    /// Scripts and remote files are blocked, whatever gets pasted in.
    static func page(_ text: String) -> String {
        """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
        <style>:root { color-scheme: light dark } body { font: 16px/1.6 -apple-system; max-width: 680px; margin: 0 auto; padding: 56px 32px 40vh; outline: none; overflow-wrap: break-word }
        body > :first-child { font-size: 28px; font-weight: 700; line-height: 1.25; margin: 0 0 14px } p, div { margin: 0 0 8px }
        body:empty::before { content: 'Title'; font-size: 28px; font-weight: 700; opacity: .3 }</style>
        <body contenteditable="true">\(text)</body>
        """
    }

    static let script = """
        (() => { document.execCommand('defaultParagraphSeparator', false, 'p'); let wait; const send = () =>
            webkit.messageHandlers.note.postMessage({ text: document.body.innerHTML, title: (document.body.innerText.trim().split('\\n')[0] || '') });
          document.body.addEventListener('input', () => { clearTimeout(wait); wait = setTimeout(send, 250); });
          addEventListener('pagehide', send); document.body.focus(); })()
        """

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let tab, let core = tab.core, let b = m.body as? [String: String], core.state.items[tab.id]?.isNote == true else { return }
        core.setNote(tab.id, b["text"] ?? "", title: b["title"] ?? "")
        tab.title = core.state.items[tab.id]?.label ?? ""
    }
}
