# Handover — state of play

Snapshot taken 2026-12-22, at the end of the session that built Phase 1. Treat the facts here as
true *then*: verify anything load-bearing before relying on it. `DESIGN.md` is the source of truth
for behaviour; this file only records state, measurements and the traps that cost time.

## Where things stand

- Branch `phase-1-library`, PR #1 against `main`. `main` is branch-protected: PR required, no
  force-push, admin can override.
- **Phase 1 is complete.** All 28 Phase 1 beads and the 5 bounce-caching beads are closed.
- Tests: **407 package** (348 ShelfCore + 59 ShelfPlatform), **54 app**, **20 UI**.
- CI is a single job (`Build and test`) rather than three, because macOS arm64 runners are
  capacity constrained and three jobs meant queueing three times — jobs were being cancelled after
  ~15 minutes of queueing for ~11 minutes of work.

## Build and test

```bash
# Package
cd ShelfCore && swift test

# App unit tests
xcodebuild -project Shelf.xcodeproj -scheme Shelf -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO -only-testing:ShelfTests test

# UI tests — NO CODE_SIGNING_ALLOWED=NO. A macOS UI-test runner must be signed
# or it is killed before it can connect.
xcodebuild -project Shelf.xcodeproj -scheme Shelf -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build/DerivedData \
  -only-testing:ShelfUITests test

# Release build — hand this to the user for anything involving audio
xcodebuild -project Shelf.xcodeproj -scheme Shelf -configuration Release \
  -derivedDataPath build/Rel build
```

Opt-in tests, both skipped by default:
- `SHELF_REAL_LIBRARY=~/Music/Ableton swift test --filter RealLibraryMeasurement` — the acceptance
  numbers against the real library.
- `TEST_RUNNER_SHELF_REAL_LIBRARY_TESTS=1 ... -only-testing:ShelfUITests/RealLibraryPlaybackUITests`
  — plays a real mp3. Off by default because indexing analyses every bounce and a real library is
  hours of audio, which in Debug blows the test timeout and restarts the runner.

## Measurements

| | |
|---|---|
| Real library | 22 projects, 371 sets in `~/Music/Ableton/My Projects` |
| Pack content correctly excluded | 189 of 211 `Ableton Project Info` folders |
| Cold scan | ~28s, 0 failures |
| Warm scan | **0.07s**, 371/371 cache hits |
| Missing samples | 6 — all confirmed absent from disk by hand |
| Missing plugins | 10 — all confirmed absent in every format |
| Bounces | 54 (35 wav, 18 mp3, 1 aiff), all analysed and cached |
| Loudness maths | **11× realtime in Debug, 1165× in Release** — a 106× gap |

That last row explains a lot of apparent bugs. The maths is hand-written scalar Swift with no
Accelerate path; that was a deliberate call made on Release numbers alone.

## Verified by eye, and not

Checked by screenshot against the real library: Library screen, project page (including grouped
tracks indenting, which no fixture covers), Plugins screen, Settings, the detail panel, and
playback with a waveform.

**Not verified:** whether waveforms *look* right — correct shape, visible transients — as opposed
to merely existing. The tests only assert the element is present.

## Decisions the user made

- **2026-12-20** Pack libraries are not projects. `Factory Packs`, and any folder containing an
  `Ableton Folder Info/` folder, is skipped by default with a Settings toggle. Without it that one
  root parses as a single project wrapping 186 nested projects and 160,334 "bounces".
- **2026-12-20** "Session idea · N scenes" shows when scenes exist *and* session clips outnumber
  arrangement clips.
- **2026-12-22** A delay on first import is acceptable; a delay on every play is not. Hence the
  analysis cache.

## Traps that cost real time

Recorded in `DESIGN.md §4.1`, `§4.3`, `§4.7`, `§4.8` and `AGENTS.md`. The ones worth knowing cold:

- **Actor-isolated closures handed to C or realtime callbacks compile and then crash.** Hit twice:
  FSEvents, and the AVAudioEngine tap (`EXC_BREAKPOINT` via `_dispatch_assert_queue_fail`). They
  must be `@Sendable` / file-scope `nonisolated`.
- **`URL` caches resource values on the instance.** Size and mtime kept reporting stale values
  after a file was replaced, so a re-exported bounce would have been served the old analysis
  forever. Use `FileManager.attributesOfItem`.
- **The library database is in WAL mode.** Copying `library.db` without `library.db-wal` loses
  every recent commit and looks like an empty cache.
- **`URL.resolvingSymlinksInPath()` does not canonicalise `/tmp` → `/private/tmp`.** FSEvents paths
  are fully resolved, so comparison needs `realpath(3)` — see `CanonicalPath`.
- **`skipsPackageDescendants` silently hides real content.** Ordinary folders can carry the Finder
  bundle bit; it hid 3 real `.als` files.
- **Sample refs live in device trees, not just clips.** 5 of the fixture's 12 hang off
  `DrumCell/UserSample`. A clip-only walk finds none of the samples that exist.
- **A `FileRef` with no path and no relative path is an empty slot, not a missing file.** Reporting
  those cost a phantom warning per project.

## Backlog

GitHub issues, each linked to a bead via `bd update <id> --external-ref "gh-<n>"`:

- **#2** Library layout is clipped rather than collapsing below ~1300pt (`bug`). Four UI tests skip
  because of it.
- **#3** `StarRating` exposes no accessibility value (`bug`, `accessibility`). A test has to read
  the database instead of the UI.
- **#4** Waveform playhead moves in visible steps (`enhancement`). Two causes: the compact style
  shows position as a bar-boundary split (4pt quantisation), and position polls at 30Hz.
- **#5** Timestamped comments on the waveform (`enhancement`, `phase-3`). Already specified in
  `DESIGN.md` as note pins; `note_pin` is in the schema design but not the migration.

## How work is tracked

Beads (`./node_modules/.bin/bd`) is the working tracker — local Dolt database, not visible on
github.com. GitHub issues are the durable record. Anything found and not fixed in the same change
goes to GitHub with labels, linked back to its bead. `bd ready` shows unblocked work.

## Still open from the original spec

`DESIGN.md §11` lists these. The scale-index table is answered; the rest stand. Nothing in the
fixture covers grouped tracks, frozen or comped tracks, plugins nested in racks, VST2, Core Library
or Pack samples, or Live 10/11 — label those `needs-fixture`.

Phase 2 (backups and archive) and Phase 3 (audio extras, SoundCloud) are untouched by design.
`DESIGN.md §10` has the order and the done-when criteria.

## One thing that no longer exists

The reconnaissance reports that produced most of the `.als` findings lived in `/tmp/shelf-recon/`
and will not survive. Everything durable from them was folded into `DESIGN.md`,
`docs/als-format-findings.md` and `fixtures/README.md`. If a `.als` fact is needed that is not in
those three, it has to be re-derived from the fixture rather than recovered.
