@AGENTS.md

# Claude Code

## How to work

- **Finish what was asked,** including the edges, the tests, and the documentation. Say plainly what is missing or wasn't
  checked. A result counts once a command has shown it.
- **Read before writing.** Look at how the neighbours of a change do it, and check the active macOS SDK headers and
  swiftinterfaces rather than relying on memory for Apple APIs or entitlements.
- **Decide small things yourself,** and say what you chose. Ask only about what "Ask first" lists, or when the answer
  changes what gets built.
- **Be careful with other work.** Never discard changes that you didn't make, and never force a push.

## Subagents

- Use them for independent work, in parallel, always with the newest frontier model. Each gets its own worktree and
  branch, and a brief with the goal, the files, the rules, and what done looks like.
- Subagents commit and report. Only the main session pushes, opens pull requests, and merges.
- Before a merge, another agent reviews the change without having seen how it was made. It looks for bugs, entitlement
  risks, data loss or concurrency hazards, memory/wakeup regressions, and duplicated code.
- An agent's report is a claim. Read the diff and run the tests before you pass it on.

## The computer

- Several Swift release builds at once saturate the Mac: avoid overlapping heavy builds, and run `just format && just check`
  before full integration runs.
- Split integration suites (`just test core basics web`, `just test pointer windows extensions`, `just test services extras assistants`)
  instead of waiting on a single monolithic run when iterating.
- Run `just rehearse` whenever touching `Sources/Tern/Updates/`, `Sources/TernCore/Updates/`, or `Sources/dev/`.
- Temporary files stay in the scratchpad, never left untracked in the repository or `/tmp`.
- After each merge: remove its worktree, delete its local and remote branch, and clean unused build folders.
