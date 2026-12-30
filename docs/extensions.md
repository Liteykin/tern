# Extensions

Tern runs extensions made for Chrome, Edge, Firefox and Safari. They need macOS 15.4 or later, and private windows never load them.

## Adding one

- **From a store.** Open its page in the Chrome Web Store, Edge Add-ons or Firefox Add-ons, and press Add to Tern.
- **From a file.** Settings → Extensions takes CRX, XPI and ZIP files, and folders.
- **From your Mac.** The same page finds Safari extensions inside your apps, and offers those you have in other browsers.

Before adding anything, Tern shows what the extension may do and which parts of it will not work. Packages from a store are checked against the store's checksum, and those from Chrome and Edge against their signature too. Updates arrive once a day. A version that wants more permissions waits for your yes.

To keep an extension off a site, right-click its button and choose Do Not Run.

## What cannot work

WebKit offers no way to do these things:

| What | Example |
|---|---|
| Blocking requests with `webRequest` | The classic uBlock Origin. Blockers built on `declarativeNetRequest`, such as uBlock Origin Lite, work |
| Controlling pages with `debugger` | Parts of the ChatGPT and Claude extensions |
| Recording tabs or the screen | Screen recorders |
| Proxy scripts, themes, and `getAuthToken` | |
| What a Safari extension does through its own app | |
| Apps on your Mac that accept only browsers they know | Possibly iCloud Passwords |

## How it works

WebKit runs the extensions but lacks many of Chrome's features. Tern puts a script ahead of the extension's own code ([`ExtensionBridge.swift`](../Sources/TernCore/Extensions/ExtensionBridge.swift)) that adds the missing ones. Among them are history, bookmarks (your pinned tabs), downloads, notifications, the side panel, search bar keywords, sign-in, user scripts, tab groups (your folders) and proxies.

## Trying your own

Put extensions in a folder, and the tests add each one, open its pages and print what went wrong:

```bash
TERN_MORE_EXTENSIONS=~/some-folder swift run dev test extensions
```
