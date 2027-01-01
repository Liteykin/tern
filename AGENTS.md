# Working on Tern

Tern is a calm, fast native macOS browser with its tabs in a sidebar, written in Swift 6 with AppKit, SwiftUI, and WebKit.
This file is for everyone who changes the project, above all for AI agents. People find the short version in
[CONTRIBUTING.md](CONTRIBUTING.md).

## What decides

When two goals collide, the one further up wins.

1. **Native and reliable.** One small Mac app built directly on Apple's frameworks. Never corrupt user data, never lose
   tabs or history, and fail clearly when macOS refuses an entitlement or permission.
2. **Private by default.** Everything stays on this Mac until the user opts into iCloud sync or search suggestions.
   Passwords are never written to disk or iCloud in plaintext; autofill stays isolated in WebKit's `.defaultClient` world.
3. **Fast and light on memory.** Pages out of sight sleep, motions run on the window server, and browsing stays lean in
   both memory and wakeups.
4. **Simple.** Zero external package dependencies. One Swift `dev` tool wrapped by `just`, the least code that does the
   job, in the place where everybody would look for it.

Nothing is hardcoded for a benchmark or a test. Every fix or optimization holds for real browsing, not only test fixtures.

## The map

Targets only depend on those above them in this list.

| Target / Folder | What it does |
|---|---|
| `Sources/TernCore` | Pure logic without UI: `Browser` state/store/imports, `History` (SQLite + FTS5 + semantic vectors), `Sync` (conflict-free state/history merge + AES-256-GCM encrypted password vault), `Search`, `Extensions`, `MCP`, `Updates` |
| `Sources/Tern` | The Mac app (`MainActor` default isolation): `App`, `Core`, `Window`, `Sidebar`, `Page`, `CommandBar`, `Library`, `Notes`, `Spaces`, `Passwords`, `Sync`, `Extensions`, `Intelligence`, `Assistants`, `Integrations`, `Settings`, `Updates`, `SelfTest` |
| `Sources/dev` | Build, install, doctor, lint, test, rehearsal, DMG, icon, and release tool (`swift run dev help`) |
| `Tests/TernTestKit` | Local web server, fake extension store, and stand-in MCP servers so tests never need network |
| `Tests/TernCoreTests` | Swift Testing unit tests for `TernCore` |

## Commands

```sh
just doctor               # check Xcode, Swift, signing, iCloud Drive, and Safari access
just check                # compile all targets, strict swift-format lint, shell syntax check
just format               # format all Swift files
just build                # build release build/Tern.app
just install              # build, sign with local Apple cert, install to /Applications
just run                  # install and open Tern.app
just test                 # run core unit tests and all 9 app integration suites
just test core services   # run specific suites
just rehearse             # end-to-end auto-update rehearsal
just measure              # memory and CPU browsing benchmarks
swift run dev usage <pid> # inspect live Tern + WebKit helper memory, CPU, and wakeups
```

## Code

- **Swift 6.4 strict mode** with `NonisolatedNonsendingByDefault`, `InferIsolatedConformances`, `ExistentialAny`, and
  `MemberImportVisibility`. Every file explicitly imports every module it uses.
- **No external dependencies.** What is missing gets written directly on Apple's system frameworks (`AppKit`, `SwiftUI`,
  `WebKit`, `Security`, `CryptoKit`, `AuthenticationServices`, `LocalAuthentication`, `Foundation`, `OSLog`, `SQLite3`),
  or the need for it goes away.
- **Keep `TernCore` pure and UI-free** so business logic, sync merges, encryption, and imports stay fast to unit-test.
- **Respect macOS entitlement boundaries.** Never add restricted entitlements (`keychain-access-groups`,
  `com.apple.developer.icloud-container-identifiers`, `com.apple.developer.web-browser.public-key-credential`) to
  `Tern.entitlements` without a matching provisioning profile — AMFI terminates unprovisioned binaries at launch. Detect
  entitlements dynamically at runtime via `SecTaskCopyValueForEntitlement`.
- **Names say what something is.** Comments say why, in whole sentences, and only where the code can't. No comment
  describes a change, a plan, or a conversation. No block comments (`/* ... */` fails `swift format lint --strict`).
- **One place for each fact.** Look for what exists before you write something like it. Split a file when it does two
  things, and restructure without mercy when a feature doesn't fit.

## Speed and memory

- **Measure before and after.** `just measure` benchmarks browsing memory, CPU, and speed across heavy local fixtures;
  `swift run dev usage <pid> [seconds]` profiles a live Tern instance and its WebKit helpers.
- **No wakeup or process without a use.** Background tabs sleep cleanly, timers carry generous tolerances, and motions
  run on the window server. Never leave polling loops or uncancelled tasks behind.

## Tests

- Every change to `TernCore` or `Tern` carries a test. Run `just check` and `just test` before pushing.
- **Never touch real user data in tests.** Guard live side effects (iCloud Drive, Keychain, Spotlight, LaunchServices)
  with `Core.isTrial` and inject temporary folders.
- No test depends on the network, external services, or real user accounts. All pages, feeds, stores, and MCP servers run
  locally via `TernTestKit`.
- A failing test is a finding. Never weaken an assertion to hide a bug.

## Git

- **Trunk-based.** Short branches from `main`, small pull requests, rebase instead of merge. Nobody pushes to `main`
  directly, the maintainer included: every change goes through a squash-merged pull request where `ci` and `message` pass
  and all review threads are resolved.
- **[Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/)** for PR titles: `feat(sync): merge
  per-device history snapshots`. The PR title and body become the squashed commit on `main`.
- **Everyone is named once.** The pull request body names the person; commits name the exact AI model (never only a
  family name like `Gemini`, `Claude`, or `Codex`) with its provider or verified GitHub bot address, e.g.
  `Co-authored-by: Claude Opus 5.6 <noreply@anthropic.com>`,
  `Co-authored-by: GPT-6.3 Astra <noreply@openai.com>`, or
  `Co-authored-by: Gemini Neon <176961590+gemini-code-assist[bot]@users.noreply.github.com>`.
- **Merged means gone.** GitHub deletes merged branches automatically; remove local branches and worktrees right after
  merge.
- **Immutable releases.** Release tags (`v*`) are locked by repository rulesets once pushed and cannot be moved or
  deleted.

## Documentation

User-facing guides live in `docs/`, apart from `README.md`, `CHANGELOG.md`, `CONTRIBUTING.md`, `SECURITY.md`, and this
file. Code and comments never point there. State platform limitations plainly (such as Apple's browser entitlements for
Passkeys and Safari AutoFill).

## Ask first

Some things need a clear yes from the maintainer each time: rewriting history that is pushed, publishing a release or
tag, generating or rotating production signing/update keys, changing the licence or repository rules, downloading external
artifacts, and adding a dependency.
