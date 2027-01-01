<div align="center">

<img src="docs/images/icon.png" width="112" alt="">

# Tern

**A calm, fast browser for the Mac, with its tabs in a sidebar.**

Swift 6 · AppKit and SwiftUI · WebKit · macOS 14 or later

<br>

<img src="docs/images/window.png" width="860" alt="A Tern window: favourites, pinned tabs and a folder in the sidebar on the left, and a web page on the right">

</div>

<br>

Tern works the way Arc did, with its own name, look and code. It is one native program of about 8 MB with no dependencies, because pages are shown by the WebKit that comes with macOS.

## Highlights

- **Spaces.** Tabs, folders and favourites in a sidebar, with separate colours for each part of your life, and separate logins if you like. Unused tabs archive themselves.
- **One search bar.** Open tabs, history, commands and the web in one place. Type `github`, press Tab, and search there directly.
- **Split view, previews and Little Tern.** Up to four pages side by side, links that open on top, and a small window for links from other apps.
- **Extensions.** From the Chrome Web Store, Edge and Firefox Add-ons, Safari apps and files. [What works and what cannot](docs/extensions.md).
- **History you can describe.** Finds pages by their words and by what they were about.
- **On-device intelligence.** Summaries, translation, questions about a page and tidy tabs, with Apple's own models. Works with Siri, Spotlight and Shortcuts.
- **Made for agents.** Claude Code, Codex, OpenCode and others can drive the browser over MCP, and Tern can use the tools of other MCP servers.
- **Native iCloud sync.** Sync Spaces, tabs, folders, archive, history, notes, and end-to-end encrypted passwords natively through iCloud Drive (or iCloud Keychain when entitled), plus automatic Safari iCloud history and bookmarks import.
- **Light on memory.** Pages out of sight go to sleep, and come back where you left them.

<div align="center">
<br>
<img src="docs/images/search.png" width="860" alt="The search bar in the middle of the window, offering an open tab and a web search for the word light">
</div>

## Install

### One-line installer

Downloads the latest verified GitHub release (checking `SHA256SUMS` and code signature), or builds from source if no release is published yet:

```sh
curl -fsSL https://raw.githubusercontent.com/Liteykin/tern/main/scripts/install.sh | sh
```

### Build and install from source

You need Xcode 27 (Swift 6.4). This builds, signs with your local Apple certificate when available so macOS preserves permissions and Keychain access, installs into `/Applications/Tern.app`, and opens Tern:

```sh
just run
# or without just:
swift run dev install --open
```

To build without installing, run `just build && open build/Tern.app`, or build a local drag-and-drop disk image with `just dmg`. [More about installing](docs/install.md), including Homebrew and provenance verification.

Some features ask for a newer system than macOS 14:

| Feature | Needs |
|---|---|
| Translation | macOS 15 |
| Extensions | macOS 15.4 |
| Summaries, questions, tidy tabs, and Credential Exchange | macOS 26 with Apple Intelligence |
| Descriptions of pictures, and Siri's own search | macOS 27 |

## Native iCloud Sync

Open **Settings → iCloud** to opt in per category:

- **Spaces, tabs, folders, archive, and settings** sync natively through Apple's CloudDocs daemon (iCloud Drive, or a dedicated iCloud Container when provisioned) with deterministic conflict-free merging and deletion tombstones.
- **Browsing history and notes** sync per-device snapshots (`history/<device-id>.json`) and timestamped note files so multiple Macs never corrupt SQLite or overwrite each other.
- **Saved passwords** automatically use **Apple iCloud Keychain** (`kSecAttrSynchronizable`) when the app is signed with a provisioning profile carrying `keychain-access-groups`, or an **AES-256-GCM end-to-end encrypted vault** (`passwords.vault`, PBKDF2-HMAC-SHA256 600,000 iterations or 256-bit Keychain-stored sync key) in iCloud Drive otherwise.
- **Safari & Apple Passwords:** import Safari bookmarks, Reading List, and iCloud-synced Safari history (`~/Library/Safari/History.db`) once or automatically, and transfer credentials with Apple Passwords via macOS 26+ Credential Exchange or CSV. Direct system Passkeys and Safari AutoFill still require Apple's private browser entitlements (`com.apple.developer.web-browser.public-key-credential`).

## Development

Everything goes through `dev`, written in Swift, with [just](https://just.systems) recipes matching [Typhon](https://github.com/Liteykin/typhon):

| `just` recipe | Underlying command | What it does |
|---|---|---|
| `just run` | `swift run dev install --open` | Builds, signs, installs to `/Applications`, and opens Tern |
| `just install` | `swift run dev install` | Builds, signs, and installs to `/Applications` |
| `just build` | `swift run dev build` | Builds `build/Tern.app` |
| `just dmg` | `swift run dev dmg` | Builds a local drag-and-drop DMG in `dist/` |
| `just doctor` | `swift run dev doctor` | Checks toolchain, signing, iCloud Drive, and Safari access |
| `just test` | `swift run dev test` | Runs every test, or only the suites you name: `just test core services` |
| `just check` | `swift run dev check` | Compiles everything, runs strict `swift format lint`, and checks scripts |
| `just format` | `swift run dev format` | Formats all Swift code |
| `just rehearse` | `swift run dev rehearse` | Plays a full local auto-update rehearsal |
| `just measure` | `swift run dev measure` | Shows what browsing costs in memory and processor time |
| `just` | `just --list` | Lists all recipes |

The tests need no network. They check the core, then drive the real app through nine suites against pages served from your Mac. To try something without touching your own tabs and logins, start the app with another profile:

```bash
TERN_PROFILE=Tern-Test build/Tern.app/Contents/MacOS/Tern
```

### Where things are

```
Sources
├── Tern          The app, one folder per feature
├── TernCore      Everything without an interface: tabs, history, search, extensions, MCP
└── dev           The tool that builds, tests and releases
Tests
├── TernCoreTests The core's tests
├── TernTestKit   Plays the outside world: websites, a store, MCP servers
└── Fixtures      Pages and extensions for the tests
docs              Extensions, what matches Arc, and releasing
```

## Privacy

By default everything stays on your Mac: tabs, history and notes in `~/Library/Application Support/Tern`, passwords in the Keychain. There is no account and no tracking. Searching history by meaning stores a list of numbers for each page, never its text, and clearing the history removes them. When you opt into **Settings → iCloud**, sync data travels exclusively through your own Apple iCloud account; synced passwords are always encrypted before leaving your Mac.

## More

- [Installing](docs/install.md): one-line installer, Homebrew, source builds, and provenance verification
- [Extensions](docs/extensions.md): where they come from, and what WebKit cannot run
- [Tern and Arc](docs/arc-parity.md): what matches, and what is missing
- [Releasing](docs/releasing.md): signing, notarization, SLSA provenance, and updates
- [Security](SECURITY.md): cryptographic model and vulnerability reporting
- [Contributing](CONTRIBUTING.md) and [AGENTS.md](AGENTS.md)
- [What is new](CHANGELOG.md)

Tern is an independent project. It is not connected to The Browser Company, and contains none of Arc's code or artwork.
