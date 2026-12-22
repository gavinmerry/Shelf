# Agent Instructions

This project uses **bd** (beads) for issue tracking. Run `bd prime` for full workflow context.

> **Architecture in one line:** Issues live in a local Dolt database
> (`.beads/dolt/`); cross-machine sync uses `bd dolt push/pull` (a
> git-compatible protocol), stored under `refs/dolt/data` on your git
> remote — separate from `refs/heads/*` where your code lives.
> `.beads/issues.jsonl` is a passive export, not the wire protocol.
>
> See [sync-concepts](https://github.com/gastownhall/beads/blob/main/docs/core-concepts/sync-concepts.md)
> for the one-screen overview and anti-patterns (don't treat JSONL as the
> source of truth; don't `bd import` during normal operation; don't
> reach for third-party Dolt hosting before trying the default).

## Quick Reference

```bash
bd ready              # Find available work
bd show <id>          # View issue details
bd update <id> --claim  # Claim work atomically
bd close <id>         # Complete work
bd dolt push          # Push beads data to remote
```

## File bugs and follow-ups as GitHub issues

Anything you find and do not fix in the same change — a bug, a gap, a deferred decision, a test
you had to weaken — goes in the repo's issues with labels. Beads is a local Dolt database and is
invisible on github.com, so a finding that lives only in a bead is effectively lost to anyone not
sitting at this machine.

```bash
gh issue create --title "..." --label bug --body "..."
gh issue list --label bug
```

**Labels in use.** `bug`, `enhancement`, `documentation`, `accessibility`, `question`,
`good first issue`, `help wanted`, `duplicate`, `invalid`, `wontfix`, plus three for this project:

| Label | Use for |
|---|---|
| `phase-2` | Backups and archive — deferred by DESIGN.md §10 |
| `phase-3` | Audio extras and SoundCloud — deferred by DESIGN.md §10 |
| `needs-fixture` | Cannot be tested until a suitable Live set exists in `fixtures/` (frozen tracks, VST2, Live 10/11, Core Library samples) |

Add a label rather than inventing a new one for a single issue; create one only when a category
genuinely recurs.

**Keep the two trackers tied together.** Beads stays the working tracker for decomposing active
work; GitHub issues are the durable, visible record. When something exists in both, link it:

```bash
bd update <bead-id> --external-ref "gh-<issue-number>"
```

and name the bead id in the issue body. Issues #2 and #3 are the worked example.

**Write the issue so it is actionable later.** What is wrong, how it surfaced, what it currently
costs, and a suggested fix. "StarRating accessibility" is a reminder; an issue explaining that the
value reads as empty, that a test therefore has to query the database instead of the UI, and that
VoiceOver should be checked before changing anything, is a task someone can pick up cold.

## Rebuild the app after changing code

**Never ask the user to test a build you have not just rebuilt.** This has wasted their time twice:
once they re-tested a crash against a binary built before the fix, and once they saw the measuring
spinner from a Release app built five hours before the change that removed it. Both times the fix
was correct and the report was "it's still broken".

After any change you want verified in the running app:

```bash
# Debug — what the UI tests use
xcodebuild -project Shelf.xcodeproj -scheme Shelf -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build/DerivedData build

# Release — what the user should actually run
xcodebuild -project Shelf.xcodeproj -scheme Shelf -configuration Release \
  -derivedDataPath build/Rel build
open build/Rel/Build/Products/Release/Shelf.app
```

Then state the build time, and check it against the change:

```bash
stat -f 'built: %Sm' build/Rel/Build/Products/Release/Shelf.app/Contents/MacOS/Shelf
```

**Hand the user the Release build for anything involving audio.** Analysis is ~106× slower in
Debug (11× realtime versus 1165×), because the loudness maths is hand-written scalar Swift with no
Accelerate path. A delay that looks like a bug in Debug is imperceptible in Release.

When a user reports a fix "didn't work", check the binary's timestamp against the commit *before*
re-opening the investigation.

### Running the tests

```bash
# Package — 407 tests across ShelfCore and ShelfPlatform
cd ShelfCore && swift test

# App unit tests
xcodebuild -project Shelf.xcodeproj -scheme Shelf -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO -only-testing:ShelfTests test

# UI tests — note the absent CODE_SIGNING_ALLOWED=NO. A macOS UI-test runner
# must be signed or it is killed before it can connect to the app.
xcodebuild -project Shelf.xcodeproj -scheme Shelf -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build/DerivedData \
  -only-testing:ShelfUITests test
```

Two suites are gated behind environment variables and skipped by default, because CI has no Ableton
library and a real one is hours of audio:

```bash
SHELF_REAL_LIBRARY=~/Music/Ableton swift test --filter RealLibraryMeasurement
TEST_RUNNER_SHELF_REAL_LIBRARY_TESTS=1 xcodebuild … \
  -only-testing:ShelfUITests/RealLibraryPlaybackUITests
```

Leave them opt-in. See issue #13 for why running them is currently an act of memory, and #14 for why
the UI one blows its timeout in Debug.

### Inspecting the library database

It is in WAL mode. Copying `library.db` alone leaves every recent commit behind in
`library.db-wal`, so the copy looks stale — this produced a confident but wrong "the cache is
empty" conclusion. Copy `library.db`, `library.db-wal` and `library.db-shm` together, or query the
live file with `sqlite3`, which reads the log.

## Non-Interactive Shell Commands

**ALWAYS use non-interactive flags** with file operations to avoid hanging on confirmation prompts.

Shell commands like `cp`, `mv`, and `rm` may be aliased to include `-i` (interactive) mode on some systems, causing the agent to hang indefinitely waiting for y/n input.

**Use these forms instead:**
```bash
# Force overwrite without prompting
cp -f source dest           # NOT: cp source dest
mv -f source dest           # NOT: mv source dest
rm -f file                  # NOT: rm file

# For recursive operations
rm -rf directory            # NOT: rm -r directory
cp -rf source dest          # NOT: cp -r source dest
```

**Other commands that may prompt:**
- `scp` - use `-o BatchMode=yes` for non-interactive
- `ssh` - use `-o BatchMode=yes` to fail instead of prompting
- `apt-get` - use `-y` flag
- `brew` - use `HOMEBREW_NO_AUTO_UPDATE=1` env var

<!-- BEGIN BEADS INTEGRATION v:1 profile:minimal hash:6ffdf896 -->
## Beads Issue Tracker

This project uses **bd (beads)** for issue tracking. Run `bd prime` to see full workflow context and commands.

### Quick Reference

```bash
bd ready              # Find available work
bd show <id>          # View issue details
bd update <id> --claim  # Claim work
bd close <id>         # Complete work
```

### Rules

- Use `bd` for ALL task tracking — do NOT use TodoWrite, TaskCreate, or markdown TODO lists
- Run `bd prime` for detailed command reference and session close protocol
- Use `bd remember` for durable project facts — not per-tool memory files, which fragment across accounts; keep per-operator preferences in your harness's own memory

**Architecture in one line:** issues live in a local Dolt DB; sync uses `refs/dolt/data` on your git remote; `.beads/issues.jsonl` is a passive export. See https://github.com/gastownhall/beads/blob/main/docs/core-concepts/sync-concepts.md for details and anti-patterns.

## Agent Context Profiles

The managed Beads block is task-tracking guidance, not permission to override repository, user, or orchestrator instructions.

- **Conservative (default)**: Use `bd` for task tracking. Do not run git commits, git pushes, or Dolt remote sync unless explicitly asked. At handoff, report changed files, validation, and suggested next commands.
- **Minimal**: Keep tool instruction files as pointers to `bd prime`; use the same conservative git policy unless active instructions say otherwise.
- **Team-maintainer**: Only when the repository explicitly opts in, agents may close beads, run quality gates, commit, and push as part of session close. A current "do not commit" or "do not push" instruction still wins.

## Session Completion

This protocol applies when ending a Beads implementation workflow. It is subordinate to explicit user, repository, and orchestrator instructions.

1. **File issues for remaining work** - Create beads for anything that needs follow-up
2. **Run quality gates** (if code changed) - Tests, linters, builds
3. **Update issue status** - Close finished work, update in-progress items
4. **Handle git/sync by active profile**:
   ```bash
   # Conservative/minimal/default: report status and proposed commands; wait for approval.
   git status

   # Team-maintainer opt-in only, unless current instructions forbid it:
   git pull --rebase
   bd dolt push
   git push
   git status
   ```
5. **Hand off** - Summarize changes, validation, issue status, and any blocked sync/commit/push step

**Critical rules:**
- Explicit user or orchestrator instructions override this Beads block.
- Do not commit or push without clear authority from the active profile or the current user request.
- If a required sync or push is blocked, stop and report the exact command and error.
<!-- END BEADS INTEGRATION -->

<!-- BEGIN BEADS CODEX SETUP: generated by bd setup codex -->
## Beads Issue Tracker

Use Beads (`bd`) for durable task tracking in repositories that include it. Use the `beads` skill at `.agents/skills/beads/SKILL.md` (project install) or `~/.agents/skills/beads/SKILL.md` (global install) for Beads workflow guidance, then use the `bd` CLI for issue operations.

### Quick Reference

```bash
bd ready                # Find available work
bd show <id>            # View issue details
bd update <id> --claim  # Claim work
bd close <id>           # Complete work
bd prime                # Refresh Beads context
```

### Rules

- Use `bd` for all task tracking; do not create markdown TODO lists.
- Run `bd prime` when Beads context is missing or stale. Codex 0.129.0+ can load Beads context automatically through native hooks; use `/hooks` to inspect or toggle them.
- Keep durable project facts in Beads via `bd remember` rather than in per-tool memory files, which fragment across accounts; per-operator preferences belong in your harness's own memory.

**Architecture in one line:** issues live in a local Dolt DB; sync uses `refs/dolt/data` on your git remote; `.beads/issues.jsonl` is a passive export. See https://github.com/gastownhall/beads/blob/main/docs/core-concepts/sync-concepts.md for details and anti-patterns.
<!-- END BEADS CODEX SETUP -->
