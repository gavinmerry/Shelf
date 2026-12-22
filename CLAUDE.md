# Working on Shelf

- **New session? Read `docs/handover.md` first.** Current state, measured numbers, the decisions
  already made, and the traps that have already cost a day. It is a dated snapshot — verify
  anything load-bearing rather than trusting it.

- **Read `DESIGN.md` first.** It is the source of truth for behaviour, and the principles in §1 are hard rules (never write into project folders, never overwrite, warn about missing samples but don't search for them, destinations are plain folders).
- **Look at `design/screens/*.png`** before building a screen. Use `design/source/*.dc.html` for exact colours, spacing and wording. Build native SwiftUI that matches the look and follows macOS conventions; don't port the HTML.
- **Platform:** macOS 14+, Swift + SwiftUI. Put logic in the `ShelfCore` Swift package (no AppKit or SwiftUI imports) and UI in the app target.
- **Build order:** follow the phases in `DESIGN.md` §10. Finish Phase 1 before starting backups or archive.
- **Tests:** `ShelfCore` tests use `fixtures/`. Expected values are in `fixtures/README.md`. Never modify fixture files; copy to a temp folder for anything that writes. Inject the User Library and other roots; don't rely on the absolute `/Users/...` paths inside the sets.
- **`.als` facts:** `docs/als-format-findings.md`. Only `SampleRef/FileRef` counts as a sample. Group set versions by project folder, not by set name.
- **Archive collect rewrites `.als` files:** use a targeted edit of the sample `FileRef` values only and keep every other byte identical. Test thoroughly.
- **Open questions** are listed in `DESIGN.md` §11. Check them (e.g. the SoundCloud secret link, the scale index table) rather than guessing, and update the spec when they're answered.
- **Keep `DESIGN.md` current** when a decision changes.
- **File what you don't fix as a GitHub issue**, with labels (`bug`, `enhancement`, `accessibility`, `phase-2`, `phase-3`, `needs-fixture`, …). Beads is a local database and invisible on github.com, so a finding that lives only in a bead is lost to anyone not at this machine. Link the two with `bd update <id> --external-ref "gh-<n>"`. Say what is wrong, how it surfaced, what it costs and a suggested fix — see issues #2 and #3. Details in `AGENTS.md`.
- **Rebuild before asking the user to test.** Never point them at a build you haven't just rebuilt — it has twice produced "it's still broken" reports against binaries that predated the fix. Rebuild, state the build time, and check it against the change. Give them the **Release** build for anything touching audio: analysis is ~106× slower in Debug, so a delay that looks like a bug there is imperceptible in Release. If a fix is reported as not working, compare the binary's timestamp to the commit before reinvestigating. Details in `AGENTS.md`.

<!-- BEGIN BEADS INTEGRATION v:1 profile:minimal hash:cdcea925 -->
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
   git push
   git status
   ```
5. **Hand off** - Summarize changes, validation, issue status, and any blocked sync/commit/push step

**Critical rules:**
- Explicit user or orchestrator instructions override this Beads block.
- Do not commit or push without clear authority from the active profile or the current user request.
- If a required sync or push is blocked, stop and report the exact command and error.
<!-- END BEADS INTEGRATION -->
