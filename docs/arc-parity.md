# Tern and Arc

Tern aims to work the way Arc did, with its own name, icon, palette and artwork. This is what matches so far.

- ✅ works, and the automatic checks cover it
- 🟡 built, but partial or never tried in real use
- ⬜ missing
- ➖ not planned, with the reason

## Sidebar and tabs

| | Feature | Notes |
|---|---|---|
| ✅ | Favourites, pinned tabs and unpinned tabs in one sidebar | |
| ✅ | Closing a pinned tab keeps it; clicking its icon returns to its page | |
| ✅ | Archive, restore the last closed tab, clear all unpinned tabs | Unused tabs archive themselves after 12 hours by default |
| ✅ | Folders, including nested ones | |
| ✅ | Folders that fill themselves | News feeds, GitHub pull requests and issues. GitHub is checked against made-up answers only |
| ✅ | Drag to reorder, pin, file or move to another Space, or onto another tab to show both side by side | |
| ✅ | Select several tabs at once | |
| ✅ | Rename tabs, and give them an emoji | |
| ✅ | Hide the sidebar, and bring it out at the window's edge | The window buttons go and come with it |
| ✅ | Library with history, archive and downloads | Opens as a column to the left of the sidebar |
| ✅ | Sort tabs into folders by topic | Uses the Mac's own model. One click puts them back |
| ✅ | Preview a tab by hovering over it | |
| ✅ | Playing indicator and mute | |

## Spaces

| | Feature | Notes |
|---|---|---|
| ✅ | Several Spaces, with a name, icon and colours of their own | |
| 🟡 | Swipe between Spaces | The logic is checked. Not tried on a real trackpad |
| ✅ | Separate logins for a Space | |

## Command bar

| | Feature | Notes |
|---|---|---|
| ✅ | Addresses, searches, open tabs, history and browser commands | |
| ✅ | Search one site: type its name, press Tab, and type what to look for | YouTube, GitHub, Spotify, ChatGPT, Claude and more, and sites you add yourself |
| ✅ | Find pages in the history by words and by what they were about | Words are ranked with BM25, meanings with Apple's language model. Both stay on this Mac |
| ✅ | Suggestions from the search engine | Off by default, because they send it what you type |

## Pages and windows

| | Feature | Notes |
|---|---|---|
| ✅ | Split view, up to four panes, side by side or stacked | |
| ✅ | Previews of links from pinned tabs | |
| ✅ | Little Tern, a small window for links from other apps | |
| ✅ | Rules for which Space a link opens in | |
| ✅ | Find in page, private windows, downloads, tracker blocking | |
| ✅ | Picture in picture when leaving a video | |
| ✅ | Media controls in the sidebar | Also for Music and Spotify. Those are checked without the real apps |
| 🟡 | Developer tools | WebKit's inspector, not Chrome's |
| ✅ | A summary of a link, by holding Shift over it | Needs macOS 26 and Apple Intelligence |

## Making things

| | Feature | Notes |
|---|---|---|
| ✅ | Custom styles for a site, like Boosts | |
| ✅ | Notes and easels, alone or beside a page | No sharing |
| ✅ | Page capture, whole or an area | |

## Accounts, data and extensions

| | Feature | Notes |
|---|---|---|
| ✅ | Import Spaces, folders, favourites and tabs | From Arc and Safari Bookmarks / Reading List |
| ✅ | Import history | From Safari (including automatic iCloud history sync), Arc, Chrome, Brave and Edge |
| 🟡 | Extensions | From the Chrome Web Store, Edge and Firefox Add-ons, Safari apps on this Mac, other browsers, and files. Checked with a stand-in store, seven real extensions, and uBlock Origin Lite from the Chrome Web Store. Edge, Firefox and Safari were only tried with stand-ins. See [what cannot work](extensions.md#what-cannot-work) |
| ✅ | Saved passwords & iCloud password sync | Kept in the Keychain behind Touch ID; syncs via iCloud Keychain when entitled or AES-256-GCM encrypted iCloud Drive vault; supports CSV import/export and macOS 26+ Credential Exchange |
| ⬜ | Passkeys, and direct Safari AutoFill | Need an entitlement that Apple grants to paid browser teams |
| 🟡 | Next meeting in the sidebar | Not tried with a real calendar |
| ✅ | Asking about a page, summaries, tidy tab titles and download names | Uses the Mac's own model, so nothing leaves it |
| ✅ | Actions for Siri, Spotlight and Shortcuts | 11 actions. Tried through the checks, not by voice |
| ✅ | MCP, both ways | LLMs can use Tern, and Tern can use tools from other servers. Servers that need a sign-in page do not work yet |
| ✅ | Native iCloud sync | Spaces, tabs, folders, archive, history, notes, settings and encrypted passwords via Apple iCloud Drive / Container |
| ➖ | Arc account and shared folders, Spaces and Easels | Ran on Arc's servers |

## Shortcuts

Most of Arc's everyday shortcuts do the same thing here, and every one can be changed in Settings. Still missing: shortcuts for meetings and email.

## Motion

| | Movement | Notes |
|---|---|---|
| ✅ | Spaces, sidebar, command bar and link previews | Played by the window server, so a busy app does not interrupt them |
| ✅ | The background blends from Space to Space | |
| ✅ | Tabs make room for the one being dragged | |

## Look

➖ Arc's own colours, icons, illustrations and sounds are not copied. Layout habits carry over: a sidebar instead of a tab strip, a page set in a coloured frame, and controls that stay out of the way.
