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
- **Light on memory.** Pages out of sight go to sleep, and come back where you left them.

<div align="center">
<br>
<img src="docs/images/search.png" width="860" alt="The search bar in the middle of the window, offering an open tab and a web search for the word light">
</div>

## Get started

You need Xcode 27. This builds `build/Tern.app` and opens it:

```bash
swift run dev build && open build/Tern.app
```

Some features ask for a newer system than macOS 14:

| Feature | Needs |
|---|---|
| Translation | macOS 15 |
| Extensions | macOS 15.4 |
| Summaries, questions and tidy tabs | macOS 26 with Apple Intelligence |
| Descriptions of pictures, and Siri's own search | macOS 27 |

## Development

There are no scripts and no other tools to install. Everything goes through `dev`, which is written in Swift too:

| Command | What it does |
|---|---|
| `swift run dev build` | Builds the app |
| `swift run dev test` | Runs every test, or only the suites you name: `test pointer web` |
| `swift run dev check` | Compiles everything and checks the code style |
| `swift run dev format` | Fixes the code style |
| `swift run dev measure` | Shows what browsing costs in memory and processor time |
| `swift run dev help` | Lists the rest |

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

Everything stays on your Mac: tabs, history and notes in `~/Library/Application Support/Tern`, passwords in the Keychain. There is no account and no tracking. Searching history by meaning stores a list of numbers for each page, never its text, and clearing the history removes them.

## More

- [Extensions](docs/extensions.md): where they come from, and what WebKit cannot run
- [Tern and Arc](docs/arc-parity.md): what matches, and what is missing
- [Releasing](docs/releasing.md): signing, publishing and updates
- [What is new](CHANGELOG.md)

Tern is an independent project. It is not connected to The Browser Company, and contains none of Arc's code or artwork.
