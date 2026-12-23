# Fixtures

Real Ableton Live projects used as test inputs. **Do not modify these files.** Copy a fixture to a temp folder before running anything that writes.

## `Triple Point - UKG Idea 2/`

A small test project from the user's Mac, saved in **Ableton Live 12.4.17**. It was zipped *without* Collect All and Save, so its library samples are referenced, not included.

### Folder contents
- `Triple Point - UKG Idea 2.als`: the current set
- `Backup/`: 4 Live auto-backups named `post_ben_ufo [YYYY-MM-DD HHMMSS].als` (the set's old name)
- `Samples/Processed/Crop/`: 5 Live Crop Sample files (+ `.asd` analysis files)
- `Samples/Processed/Stems/`: 1 stem-separated vocal (+ `.asd`), **not referenced** by the current set
- `Ableton Project Info/`: **not present in the repo.** It was empty in the original project and git cannot store an empty directory. So this fixture exercises only the fallback half of the project-detection rule (DESIGN.md §4.1: a `.als` with no `Ableton Project Info/` ancestor makes its parent folder the project). Cover the primary rule with a temp folder built in the test — do not add files to the fixture.
- `Icon`: macOS custom folder icon file (0 bytes, name has **no** trailing carriage return; the icon lived in a resource fork that git dropped)
- `.MAKID/project-data.json`: written by another app (MAKID). Shelf must ignore it; it stays here as a realistic "unknown dot-folder" case.
- No bounces

### Expected values for the current set

| Field | Expected |
|---|---|
| Creator | `Ableton Live 12.4.17` (MinorVersion `12.0_12402`) |
| Tempo | 139.5 |
| Time signature | 201 → 4/4 |
| Key | `InKey` = true, Root = 0, Name = 0 → C (scale index 0, presumably Major; test project, so this key isn't musically meaningful) |
| Tracks | 9: 5 audio, 2 MIDI, 2 return (no group tracks) |
| Scenes | 8 |
| Clips | 7 session clips; 3 arrangement clips (excluding the 1 MIDI clip in `GroovePool`); arrangement ends at beat 112 (≈ 48.2 s at 139.5 BPM). Expect "Session idea · 8 scenes". |
| Plugins | Phase Plant (VST3, on MIDI track "7-Phase Plant"), EchoBoy (VST3, on return "A-Reverb \| EchoBoy"), FASTERMASTER (VST3, on `LiveSet/MainTrack`), Pro-Q 3 (AU, FabFilter, on the "DRUMS" track — a **sibling** of the Drum Rack in that track's top-level `Devices`, *not* inside it) |
| Sample references | 12 `SampleRef`s → **10 unique** files |
| In project (`RelativePathType` 3) | 5 Crop files, all **present** in the repo |
| User Library (`RelativePathType` 6) | 5 files under `Samples/Splice/…`, all **absent** in the repo → **5 missing** when the User Library root is a test folder |
| Non-sample FileRefs | 10 preset references (AU preset cache, Reverb/Delay/Limiter presets, including `/Users/nsh/…`). These must **not** count as samples or as missing. |
| Unused project files | `Samples/Processed/Stems/RKU_RTJ5_70_songstarter_loop_tape_watch_me_vocal_top [2026-10-23 224128] (Vocals).wav` |

### Expected version history (backups + current, oldest first)

| File | Live | Tracks | Plugins |
|---|---|---|---|
| `post_ben_ufo [2026-10-26 210033].als` | 12.4.6 | 22 | Phase Plant, Serum 2 |
| `post_ben_ufo [2026-12-18 130836].als` | 12.4.6 | 22 | Phase Plant, Serum 2 |
| `post_ben_ufo [2026-12-19 193732].als` | 12.4.17 | 9 | Phase Plant |
| `post_ben_ufo [2026-12-19 193753].als` | 12.4.17 | 9 | EchoBoy, Phase Plant, Pro-Q 3 |
| `Triple Point - UKG Idea 2.als` | 12.4.17 | 9 | EchoBoy, FASTERMASTER, Phase Plant, Pro-Q 3 |

Tempo is 139.5 throughout. Unique samples are 11 in the October/18 Dec versions and 10 after.

### Gotchas this fixture covers
- Backups named after an old set name: group by folder, not by name.
- Absolute paths contain `/Users/gavinmerry/…`: inject roots in tests, don't rely on them. **Inject the file-existence check too** — on the developer's Mac all ten absolute paths really exist, so a test that only injects roots sees 0 missing instead of 5.
- Preset FileRefs pointing at another person's machine: ignore them.
- A groove clip in `GroovePool` that looks like an arrangement MIDI clip.
- **Samples nested inside a Drum Rack**: 5 of the 12 sample refs hang off `DrumCell > UserSample`, not off any clip, so a clip-only walk misses every sample that is actually present.
- A plugin on `LiveSet/MainTrack`, which is a sibling of `Tracks` — a `Tracks`-only walk misses FASTERMASTER.

Not covered here, so don't assume the parser handles them: grouped tracks, frozen/comped tracks, a plugin nested inside a rack, VST2, Core Library/Pack samples, and Live 10/11 sets. Two more fixtures are wanted for exactly those — see below.

## `Feature Sweep/` — **not captured yet**

One Live 12 set covering the seven features nothing currently exercises (issue #12): a group track with two tracks inside it, a frozen track, a comped take, a plugin nested *inside* a rack, a VST2 instance, a Pack sample, a Core Library sample, and a known scale.

`ShelfCore/Tests/ShelfCoreTests/ALS/PendingFixtureTests.swift` already holds the tests and **skips every one until this folder exists**. Drop the folder in and they start running; `LibraryFixtures.fixturesRoot` finds it by shape, so no code change is needed.

What to save, and why each item is there, is in [`docs/capturing-fixtures.md`](../docs/capturing-fixtures.md). Record the expected values here once it exists, in the same shape as the table above — this file is the source of truth the tests assert against.

| Field | Expected |
|---|---|
| Creator | *(to record)* |
| Tracks | *(to record — including how many are group tracks and which point at them)* |
| Plugins | *(to record — the VST2 by name and format, and the one inside the rack)* |
| Key | *(to record — save in **G Minor**, so neither root nor scale is index 0 and an off-by-one shows up)* |
| Sample references | *(to record — with the `RelativePathType` of the Pack and Core Library ones)* |

## `Legacy Live/` — **not captured yet**

One Live 10 or 11 set, needing nothing more than a single audio clip referencing one sample. The version that saved it is the whole point.

It settles three things DESIGN.md §11 records as unconfirmed: the `MasterTrack` and `RootNote` element names, and whether older Live actually writes the nested `PathElement` form for `RelativePath`. Shelf already detects and refuses that form with an explanation (#41) and `ALSLegacyNestedPathTests` proves the detection against a synthesised set — but nobody has seen a real one. If it turns out Live 10/11 writes flat attributes too, that is a good result and #41's refusal is dead code worth deleting.

| Field | Expected |
|---|---|
| Creator | *(to record — must be Live 10.x or 11.x)* |
| Main/master track element | *(to record — `MasterTrack` or `MainTrack`)* |
| `RelativePath` form | *(to record — flat `Value` attribute, or nested `PathElement` children)* |
