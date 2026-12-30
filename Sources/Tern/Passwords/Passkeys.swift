import AuthenticationServices
import WebKit

/// Passkeys need a permission that Apple grants to browsers from paying developers. With it, WebKit does the whole job.
/// Without it, WebKit still tells sites that passkeys work and then turns every request down, which leaves people stuck.
/// So until Tern has the permission, sites are told there are none here, and they offer a password or a code instead.
@MainActor enum Passkeys {
    static let isAllowed: Bool = {
        guard let me = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(me, "com.apple.developer.web-browser.public-key-credential" as CFString, nil) as? Bool == true
    }()

    static func add(to u: WKUserContentController) {
        guard !isAllowed else { return }
        u.addUserScript(WKUserScript(source: hide, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        u.addUserScript(WKUserScript(source: listen, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
    }

    /// Sites look for these names before they offer a passkey. Some ask without looking, and get the answer they would get if the user had said no.
    private static let hide = """
        (() => {
          for (const n of ['PublicKeyCredential', 'AuthenticatorResponse', 'AuthenticatorAssertionResponse', 'AuthenticatorAttestationResponse']) delete window[n];
          const all = window.CredentialsContainer?.prototype;
          if (all) for (const n of ['get', 'create']) {
            const own = all[n];
            Object.defineProperty(all, n, { configurable: true, writable: true, enumerable: true, value: { [n](o) {
              if (!o?.publicKey) return own.apply(this, arguments);
              if (o.mediation !== 'conditional') dispatchEvent(new CustomEvent('tern-passkey'));
              return Promise.reject(new DOMException('Passkeys are not available in this browser.', 'NotAllowedError'));
            } }[n] });
          }
        })()
        """
    private static let listen = "addEventListener('tern-passkey', () => webkit.messageHandlers.ternPasskey.postMessage(''), { once: true })"

    /// Once Tern has the permission, macOS still asks the user whether this browser may use their passkeys.
    static func ask() {
        let all = ASAuthorizationWebBrowserPublicKeyCredentialManager()
        if isAllowed, all.authorizationStateForPlatformCredentials == .notDetermined { all.requestAuthorizationForPublicKeyCredentials { _ in } }
    }

    /// Tells the user why nothing happens when a site insists.
    final class Ear: NSObject, WKScriptMessageHandler {
        static let shared = Ear()
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            guard let tab = m.webView?.navigationDelegate as? WebTab, let win = tab.window, win.page === tab else { return }
            win.say("Passkeys don’t work in Tern yet. Choose a password or another way to sign in.", for: 5)
        }
    }
}
