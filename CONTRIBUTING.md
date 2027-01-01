# Contributing

Thank you for helping. A change is small, does one thing, and has a test. AI agents also follow [AGENTS.md](AGENTS.md).

## From an idea to `main`

There is one long-lived branch, `main`, and it always works.

1. Start a short branch from the newest `main`. It should live for a day or two, not for weeks.
2. Open a pull request early. Large work goes in as several small ones.
3. If `main` has moved on, rebase the branch instead of merging `main` into it.
4. When everything is green, the pull request becomes one squashed commit on `main`, and its branch goes away. Nobody can
   push to `main` directly, the maintainer included: the checks `ci` and `message` have to pass, and every conversation
   has to be resolved.

Before you push (requires macOS 14+, Xcode 27 / Swift 6.4, and `just`):

```sh
just format
just check
just test
```

If you don't have `just`, every recipe calls `swift run dev <command>` directly.

## The title

The title and the text of the pull request become the message of the commit on `main`. The title follows
[Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/):

```text
feat(sync): merge per-device history snapshots over iCloud
fix(passwords): preserve Keychain items across reinstalls
perf(page): sleep idle background tabs sooner
```

| Type | For |
|---|---|
| `feat` | Something that users can do now |
| `fix` | A wrong answer, crash, or broken flow |
| `perf` | Less memory, fewer wakeups, faster start or builds |
| `refactor`, `test`, `docs`, `build`, `ci`, `chore` | Everything that users of Tern don't notice |
| `revert` | Takes a change back |

The part in brackets is optional (`core`, `sync`, `passwords`, `extensions`, `page`, `sidebar`, `icon`, `dev`, `ci`, etc.).
A `!` marks a breaking change.

## Who worked on it

The text of the pull request ends with a line for you:

```text
Co-authored-by: Your Name <you@users.noreply.github.com>
```

Nobody else belongs there. Everyone else who worked on it, AI models too, has such a line at the end of the commits
instead. GitHub adds those lines when it squash-merges, so that everyone is named once. The check `message` verifies this.

AI is welcome, under three conditions:

- **Use the newest model** that its maker offers.
- **Name the exact model** in the commits (not only the family name):
  - `Co-authored-by: Claude Opus 5.6 <noreply@anthropic.com>`
  - `Co-authored-by: GPT-6.3 Astra <noreply@openai.com>`
  - `Co-authored-by: Gemini Neon <176961590+gemini-code-assist[bot]@users.noreply.github.com>`
- **Answer for it.** You have read and tested everything, and can explain it.

## A new version

A pull request with the title `chore: release 0.2.0` adds release notes under `## 0.2.0` in [CHANGELOG.md](CHANGELOG.md)
and bumps the version in [Info.plist](Sources/Tern/Resources/Info.plist) and [Casks/tern.rb](Casks/tern.rb). The pull
request runs `just rehearse` automatically before merge. Once merged and `CI` is green on `main`, a tag publishes that
commit:

```sh
git tag v0.2.0 origin/main && git push origin v0.2.0
```

GitHub locks release tags (`v*`) once pushed: nobody can change or delete a release tag any more. If something is wrong
with a version, the next one fixes it. See [docs/releasing.md](docs/releasing.md) for signing, notarization, and update
keys.
