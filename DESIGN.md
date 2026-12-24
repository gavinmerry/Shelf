# Shelf: design spec

*Working name, which may change. Keep the name in one place (bundle display name, a `AppInfo.name` constant) so renaming is a find-and-replace.*

Shelf is a macOS app that keeps track of every Ableton Live project on the Mac. It shows what each project contains (BPM, key, tracks, plugins, samples, bounces, versions) and warns about problems, mainly missing samples and missing plugins. It plays bounces back with proper meters, keeps versioned backups, and turns finished projects into self-contained, verified archives on a NAS or cloud folder.

It is a personal tool for one producer. It is not a sync service, a collaboration tool or a sample manager.

- **Screens:** `design/screens/*.png` (static pictures) and `design/source/*.dc.html` (the mockup source, readable HTML with exact colours, spacing and copy). The mockup is a design reference, not code to port: build native macOS UI that looks and behaves like it.
- **Real-file findings:** `docs/als-format-findings.md`, from a real Live 12.4.17 project.
- **Test project:** `fixtures/Triple Point - UKG Idea 2/`, with expected values in `fixtures/README.md`.

---

## 1. Principles (apply everywhere)

1. **Projects are read-only unless the user asks for a change.** Scanning, parsing, previewing and backing up never modify a project folder or a set file.
2. **Shelf never writes its own data into project folders.** All app data lives in `~/Library/Application Support/Shelf/`. (Another app the user tried, MAKID, writes a `.MAKID/` folder into each project. Don't do that, and ignore unknown dot-folders you find.)
3. **Nothing is overwritten.** Restore and unarchive always create a new folder (e.g. `Night Bus Home (restored 2 Nov)`). Archive works on a copy and only touches the original after verification, and only if the user chose that.
4. **Verify, don't assume.** Every backup and archive copy is checked against checksums after writing.
5. **Finding samples is Live's job.** Shelf warns when a referenced sample is missing. It does not search drives, relink, or manage sample-library locations.
6. **Vendor-agnostic storage.** A backup or archive destination is just a folder: an external drive, a network share, or any cloud app's sync folder. No cloud vendor APIs and no vendor names in the code or UI.
7. **Quiet by default.** Only missing samples and missing plugins get loud (red) warnings. Referencing samples from a shared library is normal and is not flagged.

---

## 2. Platform and stack

- **macOS only.** Target macOS 14 (Sonoma) or later unless there's a reason to go lower.
- **Native Swift + SwiftUI** (AppKit where SwiftUI falls short, e.g. some table or menu-bar behaviour).
- **Structure:**
  - `ShelfCore`: a Swift package with no UI, split into two targets because "no AppKit/SwiftUI" and "builds anywhere Swift does" are not the same constraint:
    - **`ShelfCore`** (portable): `.als` parsing, project scanning, sample resolution, plugin-use extraction and matching, backup and archive logic, the loudness maths, the database schema. Pure Swift + Foundation + GRDB.
    - **`ShelfPlatform`** (Darwin-only, still no AppKit/SwiftUI): FSEvents folder watching, the AudioComponent registry scan, plugin-bundle readers, audio file decoding, Accelerate kernels. These are all macOS frameworks, so they cannot live in the portable target.
    - **`ShelfTestSupport`**: the fixture locator, the scratch-tree builders, `SafetyProjectTree` and `TreeFingerprint`. Not in `products`, so nothing ships it; both test targets depend on it, because an archive run spans `ShelfCore` and `ShelfPlatform` and the read-only instrument has to reach across the same seam. It uses only the public API of `ShelfCore` — a helper that needs `@testable` stays in the test target that needs it.
  - `Shelf.app`: the Xcode app target (UI, menu bar, audio playback, notifications, Keychain, SoundCloud sign-in). Hand-written `project.pbxproj` using synchronized file groups, so new source files need no project edits.
  - **Database:** GRDB.swift (`DatabasePool` + `DatabaseMigrator`). Chosen over SQLite.swift (pre-1.0, no migrations) and SwiftData (opaque store schema, Darwin-only), since §9 is an explicit relational schema and Settings shows the database path.
- **Build machine:** the user's MacBook (Xcode installed). An Ubuntu dev server exists but cannot build the app; it could optionally run `swift test` on `ShelfCore`.
- **Storage:** SQLite database at `~/Library/Application Support/Shelf/library.db`. Waveform peaks, listening copies and the backup object store index live alongside it.
- **Secrets:** SoundCloud tokens go in the Keychain, never in the database or preferences.
- **Distribution:** run locally and outside the App Store. No sandbox for now: folder access is approved by the user picking folders. Code signing and notarization are optional and only needed for sharing with others.
- **Lifecycle:** the main window plus a **menu bar item**, with launch at login (`SMAppService`). Shelf keeps running in the menu bar when the window is closed, so it can watch folders and back up when Live quits.

### Visual design
Dark theme, matching the mockup. The core tokens are below; the exact values are in `design/source`.

| Token | Value | Use |
|---|---|---|
| background | `#111215` | window |
| surface | `#16171B` | panels, sidebar, header |
| raised | `#1E2025` | cards, inputs |
| border | `#25272D` / `#2C2F36` | dividers / control borders |
| text | `#E6E7EA` | primary |
| text-2 | `#C9CBD1` | secondary |
| muted | `#9A9DA5` | labels, meta |
| accent | `#F2A541` | primary buttons, play head, selection |
| danger | `#FF8A65` on `#3A1F18` | missing samples or plugins |
| warning | `#F2C46B` on `#2B2414` | changed since backup, older version |
| ok | `#7FD6A0` on `#1F2B22` | verified, installed |
| info | `#7CC0F5` on `#1E2A36` | ready to archive, note pins |

Statuses: Idea `#7CC0F5`/`#1E2A36`, In progress `#7FD6A0`/`#1F2B22`, Mixing `#F2C46B`/`#2B2414`, Finished `#C7B6FF`/`#26213A`, Archived `#A4A7AF`/`#23252B`.

The mockup uses Inter and JetBrains Mono. In the native app, SF Pro and SF Mono are fine equivalents. **Numbers (BPM, key, times, sizes, LUFS) are always monospaced.**

---

## 3. Screens

Top-level navigation is a tab bar or segmented control: **Library · Backups & health · Plugins · Archive · Settings**. A project page opens from the library; an archived project page opens from Archive.

### 3.0 Keyboard

⌘ shortcuts live in the menu bar: ⌘, Settings, ⌘N add folder, ⌘1–⌘5 sections, ⌘F find, ⌘R rescan, ⌘. stop scanning, ⌘[ back from a project.

Single keys are bound to the window, not the menu bar (`ShelfKeyboard`):

| Key | Action |
|---|---|
| <kbd>Space</kbd> | Play/pause the loaded bounce |
| <kbd>/</kbd> | Focus the search field |
| <kbd>←</kbd> <kbd>→</kbd> | Seek ∓10s — the same step the panel's skip buttons use |
| <kbd>Return</kbd> | Open the selected project |
| <kbd>Esc</kbd> | Clear the search, or close the project page |

**None of these are menu key equivalents, deliberately.** `NSMenu` matches a key equivalent *before* the focused view sees the event, so a Play/Pause item bound to <kbd>Space</kbd> would take the space out of every search box and to-do note in the app. They are bound with `onKeyPress` instead, and the **Playback** menu carries the same actions as clickable items so they stay discoverable.

**Typing wins, and that is enforced rather than assumed.** `onKeyPress` on an ancestor is *not* reliably kept out of a focused text field's way: a `TextField` consumes <kbd>Space</kbd> but does **not** consume <kbd>Return</kbd> — `onSubmit` fires and the key still reaches the ancestor. Guessing per key is how the window binding ended up opening a project instead of committing a tag somebody was typing. So the handler asks AppKit whether the key window's first responder is an editable text view and, if it is, does nothing. `StarRating` is separate and does genuinely consume <kbd>←</kbd>/<kbd>→</kbd> while focused.

<kbd>Esc</kbd> is the one exception to that rule, because backing out is the whole purpose of the key. Clearing the search is handled by `ShelfSearchField` itself rather than by the window, because the field lives in the **toolbar**, which is not inside the view the window's bindings are attached to — the window never sees the key while the field has focus.

A key Shelf has no use for in the current state is declined rather than swallowed: <kbd>Space</kbd> with nothing loaded, <kbd>Esc</kbd> with nothing to clear or close, the arrows with no bounce. <kbd>↑</kbd>/<kbd>↓</kbd> are never claimed — the Library table needs them.

### 3.1 Library: `design/screens/01-library.png`
- **Header:** search (projects, plugins, sample names, notes), **Rescan**, **Back up N changed**.
- **Sidebar:**
  - Library: All projects, then each status with counts (Idea, In progress, Mixing, Finished, Archived).
  - Needs attention: Missing samples, Missing plugins, Changed since backup, Ready to archive.
  - Tags.
- **Filter chips:** Key, BPM range, Has bounce, Uses plugin…, plus a sort selector (default: last modified).
- **Table columns:** play button (latest bounce), Project (name + "v4 · 27 tracks · 9 plugins"), Status, BPM, Key, Length, Samples, Backup.
  - Samples shows "All found", "3 missing" (red), or "In archive zip" for archived projects.
  - Backup shows a time, "Changed since backup" (amber), "Never" (red), "Ready to archive" (blue), or "On NAS + cloud".
    - The first three are what `ProjectBackupFactsReader` answers (GitHub #59): the newest content
      change the scan recorded, against the last time a destination was confirmed to hold the
      project. One read for the whole library, because this is drawn per row. A project whose facts
      have not been read yet shows a dash, **not** "Never" — the two look alike and mean opposite
      things. "On NAS + cloud" needs per-destination state the facts do not carry, and "Ready to
      archive" is a judgement about a finished project rather than about its backups; both are
      still outstanding.
- **Missing-samples banner:** at the top whenever any project has missing samples. It names the project, gives a count and one example file name, and says "Live will open the set with those clips silent." It has **Open in Live** and **See which clips** buttons and can be dismissed until the next scan.
- **Detail panel** for the selected row: status, rating, path, Open in Live, Show in Finder, stats, bounces (with LUFS), set versions, plugins (missing ones in red), notes, tags, and an "Open project page →" link.
- **Narrow windows collapse rather than clip** (GitHub #2). The full layout needs **1644pt** — the
  nine table columns need 1012 of it before the 230pt sidebar and the 400pt panel — and the
  breakpoint is derived from those same constants (`LibraryLayout`) so it cannot drift from them.
  Below it the detail panel comes off the screen and returns on a **Show details** toolbar toggle,
  **pushing the table narrower rather than floating over it**, and **search moves from the window
  toolbar into the filter bar**, where it stays visible instead of folding into macOS's `»` overflow
  menu. Widening the window puts the panel back, so the toggle never becomes a hidden mode. The
  window opens at 1704pt for this reason; macOS shrinks that to fit a smaller screen, where the
  collapsed arrangement is then what opens.
    The **scan status** and **Back up** move down with it (GitHub #78): that trailing toolbar group
    is what macOS folds into `»` first, and Back up is an action rather than something to go hunting
    for. `IndexingFailuresButton` stays in the toolbar — it only appears when something is wrong, and
    `»` is an acceptable home for a rare warning.
- **Player bar** at the bottom: play/pause, title and time, waveform (click to seek), live L/R level meter, integrated LUFS, true peak and stereo correlation.
  - The bar draws no playhead line: the accent/grey split between played and unplayed bars **is** the position, as in the mockup. It must therefore be continuous — clipped to a fractional x, not rounded to the nearest bar — and redrawn with the display rather than at the 30Hz position-polling rate, or it steps rather than glides (GitHub #4).

### 3.2 Project page: `design/screens/02-project.png`
- Breadcrumb, status, rating, tags, name, path, Live version, last saved.
- Actions: **Open vN in Live**, **Show in Finder**, **Back up now**, **Archive…**.
- **Stats:** BPM, Key (with "from Scale Mode", or blank), time signature, length (or "Session idea · 8 scenes", see 4.6), tracks (audio/MIDI split), created, time in Live (optional, see 11).
- **Bounces:**
  - Tabs for each bounce, newest first.
  - Large waveform with numbered note pins at timestamps (the user adds them by clicking on the waveform).
  - Play/pause, jump to start, skip ±10s, elapsed-of-total and time remaining.
  - **Loop**, and **loop over a selection**: shift-drag the waveform to pick a stretch, which turns
    looping on and draws the region over the bars. Selecting is deliberately only on the project
    page's large waveform — the player bar shows the region but is too short to drag one out
    accurately. The region is held in **seconds, not fractions**, so the same stretch stays the same
    stretch when another bounce is selected under it, which is the point of it: comparing one
    section of two mixes. A drag too short to be a loop leaves any existing region alone rather than
    clearing it; Clear loop region does that, and leaves looping on so the whole bounce loops again
    (GitHub #9).
  - Meter panel: integrated and short-term LUFS, true peak, loudness range, stereo correlation, and the difference from the A/B bounce.
  - **A/B with** another bounce, with **Match loudness** (gain-matches by integrated LUFS so the louder mix doesn't win by default).
  - **The file:** type, sample rate, channels and size (`WAV · 48 kHz · Stereo · 42.1 MB`), **Show in
    Finder**, and the **output device**. Facts that are not known yet are left out rather than shown
    as zero — analysis runs in the background, so the row exists before the rate does. The device
    picker writes the same preference Settings does, so the two always agree and the choice survives
    a relaunch (GitHub #9).
- **SoundCloud strip** for the selected bounce (see 8): status ("on SoundCloud · Private"), **Copy secret link**, **Open on SoundCloud**, **Upload…**.
- **Tracks in vN:** colour, name (grouped tracks indented), type, devices (missing plugins in red), clip count.
- **To-do checklist** and free-text notes.
- **Set versions:** each version with a one-line "what changed" summary (see 4.5).
- **Samples & plugins:** count used, from library, in project folder (+ size), plugin chips with instance counts, and a "last backup" link.

### 3.3 Backups & health: `design/screens/03-backups-health.png`
- **Backup destinations:** cards showing type icon, name or path, connection state, space used/free and last run. Add an **External drive**, **Network share** or **Cloud sync folder** (all are just folders, see principle 6). Each destination is marked for backups, archives, or both.
- **Backup rules:**
  - back up when Live quits
  - daily at a set time (changed projects only)
  - also copy library samples into snapshots (default **off**)
  - retention (e.g. daily 30 · weekly 26 · forever)
- **Snapshots** for the selected project: a timeline with what changed and size added, **Back up this project now**, and **Restore…** on each snapshot.
- **Project health** cards, each with an action: Missing samples (red), Ready to archive (blue), Missing plugins (red), Duplicate samples (amber, files copied across project folders, informational), No bounce yet (grey).

### 3.4 Plugins: `design/screens/04-plugins.png`
- **Summary:** installed (by format), used in projects, missing (used but not installed), never used (installed, in no project).
- **Table:** plugin, kind, maker, formats, number of projects, last used, status (Installed / Missing / Older version). Filters: All, Instruments, Effects, Missing, Never used.
- **Missing on this Mac:** each missing plugin with the projects and tracks that use it.
- **Installed but never used:** chips, plus Show in Finder.

### 3.5 Settings: `design/screens/05-settings.png`
- **Library folders:** where to look for Live sets, with project counts. Options: Add folder…, Scan whole Mac for sets, watch folders and update as I save, skip Live's Backup folders when listing versions. A tip warns when a cloud app keeps files online-only (detect dataless or placeholder files).
- **Bounces & audio:** treat audio files in the project folder (outside `Samples/`) as bounces; output device; loudness reference (e.g. −14 LUFS); match loudness when A/B comparing. Note: key comes only from Scale Mode.
- **Statuses & tags:** edit statuses; optionally auto-archive (status only) projects untouched for 6 months.
- **Ableton Live:** which Live app opens sets; count time in Live per project (optional feature).
- **Connected accounts:**
  - SoundCloud connect/disconnect
  - default privacy (Private)
  - title template `{project} ({bounce})`
  - add BPM, key and tags to the description
  - offer to upload when a new bounce appears
  - warn before uploading a duplicate
- **Data & privacy:** "Everything stays on this Mac", database path, Export notes & tags (CSV), Rebuild library.

### 3.6 Archive: `design/screens/06-archive.png`
- **Ready to archive** queue (Finished projects not yet archived). Each row has a checkbox, size and a blocker if any (missing plugin, missing sample). Projects are archived one at a time in order.
- **Wizard** for the current project, steps 1–5 (see 6):
  1. Check
  2. Collect all samples
  3. Zip it up (size breakdown, `ARCHIVE.txt`)
  4. Copy and verify (destinations)
  5. Afterwards (what to do with the original; listening copy format)
- **Archived** list: search, size, verification badge for each destination (verified / syncing), archived date, **Unarchive to this Mac**, **Listen & details**.

### 3.7 Archived project: `design/screens/07-archived-project.png`
- **Banner:** "Archived on DATE · not on this Mac", with **Restore to this Mac** and **Download zip only**.
- Name, status, rating, tags, dates, Live version.
- **Stats:** BPM, key, length, tracks, zip size, size kept on this Mac.
- **Listen:** bounce tabs, waveform and loudness, played from the **listening copy** kept on the Mac.
- **Where it's stored:** each destination's path and last verified date. Restore uses the fastest reachable destination (NAS before a cloud folder) and falls back to the others. **Re-check both copies now.**
- **Before you restore:** free space needed vs available, restore location, installed Live version vs saved version, plugins installed vs required.
- **Notes & history:** notes, set versions in the zip, plugin chips.

---

## 4. Projects, sets and what Shelf reads

The `.als` file is **gzip-compressed XML**. Details and examples are in `docs/als-format-findings.md`.

### 4.1 What counts as a project
- A **project** is a folder containing an `Ableton Project Info/` folder. If a `.als` file has no such ancestor, its parent folder is the project.
- The **sets** of a project are the `.als` files in the project folder that are not in `Backup/`. The **current set** is the most recently modified one.
- **Live's auto-backups** are in `Backup/<set name at the time> [YYYY-MM-DD HHMMSS].als`. The name is the set's name *when it was saved*, and sets get renamed (in the fixture, the backups are called `post_ben_ufo` while the set is `Triple Point - UKG Idea 2`). **Group versions by project folder, never by set name.**
- **Pack libraries are not projects (decided 2026-12-20).** `~/Music/Ableton/Factory Packs` itself contains an `Ableton Project Info/` folder, so the rule above would make it one giant "project" wrapping 186 nested project folders and 160,334 audio files — all of which would be listed as bounces. Treat a folder named `Factory Packs`, and any folder containing an `Ableton Folder Info/` folder (two Live packs have one, holding stray `.als` files), as **pack content and skip it**, with a Settings toggle to include it. Real projects live in `My Projects`.
- A project folder with no `.als` file at all is not listed (12 of the user's 211 are empty shells).
- Sets are found **recursively** inside the project folder, not only at its top level — 27 of the user's sets live in `Templates/` subfolders. Assign each set to its nearest ancestor project so nested projects stay separate.
- Skip hidden files and folders and `.app` bundles while scanning. Watch library folders with FSEvents and re-parse a set only when its size or modification time changes (cache parse results).
- **Two verified traps for any file walk in this app** (they also apply to the plugin scan and to archive collect):
  - Do **not** pass `FileManager.DirectoryEnumerationOptions.skipsPackageDescendants`. Ordinary folders can carry the Finder bundle bit — `Factory Packs/Convolution Reverb` and `Granulator III` do — and that option silently hid 3 real `.als` files. Prune by directory extension instead.
  - `URL.resolvingSymlinksInPath()` does **not** canonicalise `/tmp` to `/private/tmp`: Foundation resolves the link and then strips `/private` again. FSEvents reports fully-resolved paths, so comparing a stored folder path against an event path needs `realpath(3)`, not Foundation.
- `kFSEventStreamCreateFlagIgnoreSelf` filters out changes made by Shelf's own process. That is what we want in production, but it means a test that writes files itself receives no events at all — write from a child process when testing the watcher.

### 4.2 Version info
Root element: `<Ableton MajorVersion="5" MinorVersion="12.0_12402" Creator="Ableton Live 12.4.17" …>`. Show `Creator` as the "saved in" version.

### 4.3 Tempo, time signature, key
Element names repeat at many depths, so every path below is **anchored**, never a descendant search.

- **Tempo:** `LiveSet/MainTrack/DeviceChain/Mixer/Tempo/Manual@Value`. Live 12 uses `MainTrack`; older sets use `MasterTrack`, so support both. There are 9 `Tempo` elements in a typical set: the 8 others are `LiveSet/Scenes/Scene/Tempo`, which carry a misleading value **directly** as `@Value` (gated by `IsTempoEnabled`). Only the master tempo has a `Manual` child — use that as the fallback discriminator.
- **Time signature:** `LiveSet/MainTrack/DeviceChain/Mixer/TimeSignature/Manual@Value`, encoded: numerator = `v % 99 + 1`, denominator = `2^(v integer-divided-by 99)` (201 → 4/4). **Integer division**: float division gives 4.08, not 4. Clip-level `TimeSignature` elements use a completely different, unencoded shape (`TimeSignatures/RemoteableTimeSignature` with plain `Numerator`/`Denominator`) and must be skipped.
- **Key (user decision):** only from the project's **Scale Mode**. If `LiveSet/InKey@Value == "true"`, the key is `ScaleInformation/Root@Value` (0 = C … 11 = B) plus the scale from `ScaleInformation/Name@Value` (a numeric index in Live 12). `ScaleInformation` must be anchored as a **direct child of `LiveSet`** — there is one per clip as well. Older sets may use `RootNote` and a string `Name`. If `InKey` isn't true, **leave the key blank. Never guess it from audio.**
- **Scale index table** (recovered from the ordered interval table in the Live 12 binary and cross-checked against the intervals; hardcode it, don't read the app bundle at runtime):

  `0` Major · `1` Minor · `2` Dorian · `3` Mixolydian · `4` Lydian · `5` Phrygian · `6` Locrian · `7` Whole Tone · `8` Half-whole Dim. · `9` Whole-half Dim. · `10` Minor Blues · `11` Minor Pentatonic · `12` Major Pentatonic · `13` Harmonic Minor · `14` Harmonic Major · `15` Dorian #4 · `16` Phrygian Dominant · `17` Melodic Minor · `18` Lydian Augmented · `19` Lydian Dominant · `20` Super Locrian · `21` 8-Tone Spanish · `22` Bhairav · `23` Hungarian Minor · `24` Hirajoshi · `25` In-Sen · `26` Iwato · `27` Kumoi · `28` Pelog Selisir · `29` Pelog Tembung · `30` Messiaen 3 · `31` Messiaen 4 · `32` Messiaen 5 · `33` Messiaen 6 · `34` Messiaen 7

  The LOM docstring in the same binary lists these in a different order and is **wrong at 21–23**; the interval table above is authoritative. Treat an index outside 0–34 (e.g. a user-defined scale) as unknown and leave the key blank.

### 4.4 Tracks and devices
- `LiveSet/Tracks/*`: `AudioTrack`, `MidiTrack`, `GroupTrack`, `ReturnTrack`. The name is in `Name/EffectiveName@Value`. Use `TrackGroupId` (`-1` = ungrouped) to indent grouped tracks. Return tracks **are** counted in the track total.
- `LiveSet/MainTrack` and `LiveSet/PreHearTrack` are **siblings of `Tracks`, not children**. They are not part of the track count, but `MainTrack` holds devices (the fixture's FASTERMASTER lives there), so device and sample walks must include it.
- Devices are in `DeviceChain/DeviceChain/Devices/*`. They nest (Drum Racks, Instrument Racks), so **walk recursively**. Note `DeviceChain/DeviceChain` is a real doubled nesting, not a typo.

### 4.5 Set versions and the save log
- Parse every set in the project folder and in `Backup/` for: Live version, tempo, track count, scene count, unique sample count, plugin names.
- Diff consecutive versions to write the one-line summaries, e.g. "22 → 9 tracks · removed Serum 2", "+ EchoBoy, Pro-Q 3", "tempo 123 → 124". The fixture's history shows this works (see findings).
- **Save log:** Live only keeps a limited number of files in `Backup/`. So every time Shelf notices a set save, it records a row: project, set name, modified time, content hash, size, tempo, track count, scene count, plugin list. This keeps the history complete after Live deletes old backups. It has no UI of its own; it feeds "Set versions".

### 4.6 Length vs session ideas
- Arrangement clips are all `AudioClip` and `MidiClip` elements **except** those under any `ClipSlot` (session clips) and those under `LiveSet/GroovePool` (grooves are stored as MIDI clips). Positively, an arrangement clip has an `ArrangerAutomation` ancestor — but the element above it differs by track type (`MainSequencer/Sample/…` for audio, `MainSequencer/ClipTimeable/…` for MIDI), so don't hardcode one. `CurrentEnd` is a child element with `@Value`, in beats. Length = the largest arrangement `CurrentEnd` converted to time at the set tempo (ignore tempo automation). A set can have **zero** arrangement clips, in which case there is no length at all — don't show 0:00.
- If the set is mostly session-based, show **"Session idea · N scenes"** rather than a misleading length. **The rule (decided 2026-12-20): scenes exist and session clips outnumber arrangement clips.** The fixture qualifies at 7 session vs 3 arrangement, matching the expectation in `fixtures/README.md`; a real arrangement that still has a few leftover session clips keeps its length. This is a display decision, so it belongs in the UI layer — the parser just exposes `sceneCount` and the per-placement clip counts.

### 4.7 Plugins
- **A device is a third-party plugin if and only if it has a `PluginDesc` child.** Built-ins (`Reverb`, `Delay`, `Limiter`, `DrumGroupDevice`, `DrumCell`) have none. Do not key off `SourceContext`/`BrowserContentPath` or `LastPresetRef` — built-ins and plugins both have those.
- **VST3:** `Vst3PluginInfo/Name@Value` (plus `Uid`, `DeviceType`), inside `PluginDevice`. Take the **direct** `Uid` child only: a second one lives under `Preset/Vst3Preset`, so iterating all descendants double-counts.
- **AU:** `AuPluginInfo/Name@Value` and `Manufacturer@Value`, plus the `ComponentType`, `ComponentSubType` and `ComponentManufacturer` four-char codes, inside `AuPluginDevice`. The codes are stored as **signed** `Int32` — convert with `UInt32(bitPattern:)` then read four big-endian bytes as ASCII. A `UInt32(value)` parse traps on the real negative values.
- **VST2:** `VstPluginInfo/PlugName@Value`.
- De-duplicate by (name, uid): the same plugin can appear as several `PluginDevice` elements in one set.
- **Installed plugins:** scan `/Library/Audio/Plug-Ins/{Components,VST3,VST}` and `~/Library/Audio/Plug-Ins/…`, **recursively** — vendors nest bundles in subfolders, and a flat scan misses roughly 10% of them. Stop descending once a directory name ends in `.vst3`/`.vst`. For AU, match exactly on the component codes via the AudioComponent registry (which also gives versions); the registry has no bundle path, so join on the `AudioComponents` array in each `.component`'s `Info.plist`. For VST3 and VST2, read `Contents/Info.plist` (`CFBundleName`, `CFBundleShortVersionString`; vendor is often absent). VST3 `Contents/Resources/moduleinfo.json` gives an exact `CID` match, but only a small minority of bundles ship one and most of those are JSON5 with trailing commas — treat it as a bonus and use a tolerant reader. (Note: macOS 26/27's Foundation happens to accept trailing commas, but we target macOS 14, whose parser does not. So the tolerant reader is still required, and a test asserting "strict JSON throws" will fail on a current dev machine.) Never `dlopen` a plugin binary. "Older version" = the same product family is installed but not the version the set used. The `.als` records no plugin version at all, so this is **best effort**: prefer showing nothing to showing something wrong.

### 4.8 Samples: the important part
- **Only a `FileRef` whose immediate parent is `SampleRef` is a sample.** This is an **allowlist on the parent**, not a blocklist of element names: the preset refs sit two levels below their wrapper (`LastPresetRef > Value > FilePresetRef > FileRef`), so a name blocklist silently fails to match. Each FileRef has `RelativePathType`, `RelativePath`, `Path` (absolute), `Type`, `LivePackName`, `LivePackId`, `OriginalFileSize`, `OriginalCrc` and `SourceHint`.
- **Ignore every other FileRef.** Preset references (`FilePresetRef`, `AbletonDefaultPresetRef`, `OriginalFileRef`) point at caches, the Live app bundle, or even other people's machines (`/Users/nsh/…` from a Live pack author). Counting them would cause false "missing" warnings — most of those paths don't exist.
- **`SampleRef` is mostly a *device*-level element, not a clip-level one.** In the fixture, 5 of the 12 sample refs are reachable only through the Drum Rack device tree (`DrumGroupDevice > Branches > DrumBranch > DeviceChain > MidiToAudioDeviceChain > Devices > DrumCell > UserSample > Value > SampleRef`). A clip-only walk finds none of them and reports the project as entirely missing. **Walk the whole document**, including `MainTrack`. Match the element name and ignore attributes — both `<SampleRef>` and `<SampleRef Id="0">` occur.
- **Resolve** each sample by trying, in order:
  1. project folder + `RelativePath` (when `RelativePathType` is 3)
  2. User Library + `RelativePath` (when `RelativePathType` is 6; the User Library root comes from Live's preferences, defaulting to `~/Music/Ableton/User Library`)
  3. the absolute `Path`

  **The project-relative lookup comes first for type 3, ahead of the absolute `Path`.** A project that has been moved or copied still carries the original absolute path, which points outside the folder being scanned: trusting it would resolve to a different tree, break the "in project" classification, and make archive-collect read from the wrong place.

  Make the roots **and the file-existence check** injectable. Injecting only the roots is not enough for tests: on the developer's Mac every absolute `Path` in the fixture really exists, so the expected 5 missing samples resolve to 0.
- **A `FileRef` with no `Path` and no `RelativePath` is an empty sample slot, not a missing file.** Live writes these for unfilled Drum Rack cells. Classify them `unspecified` and never warn: the real library contains four, and counting them cost one phantom "missing sample" in each affected project. Only warn when a reference actually names a file and that file cannot be found.
- **De-duplicate** by resolved path, since the same file is often referenced several times.
- **Classify** for display: *in project* (type 3 or under the project folder), *library* (type 6, or anywhere else that exists), *Core Library / Pack* (`LivePackName` / `LivePackId` set, or under Live's packs or app bundle), *missing* (doesn't resolve).
- **Warnings:** only *missing* produces a warning (red), shown everywhere listed in 3.1–3.3. Nothing else about sample locations is flagged.

### 4.9 Bounces
- A bounce is any audio file (`wav`, `aif`, `aiff`, `flac`, `mp3`, `m4a`) **in the project folder, outside `Samples/`, `Backup/` and `Ableton Project Info/`**. The user exports bounces into the project folder.
- For each bounce, cache: duration, sample rate, waveform peaks (e.g. 2,000 min/max points), integrated LUFS, short-term max, true peak, loudness range, and the file's hash, size and modification time.
- If a new bounce appears and the SoundCloud setting is on, offer to upload it (see 8).

### 4.10 Unused files
For the archive step, list audio files under `Samples/` that no set in the project references (e.g. the fixture's unused stem-separated vocal). Offer to leave them out of the zip. They are included by default.

---

## 5. Backups (everyday snapshots)

- **Destinations** are folders: external drive, network share, cloud sync folder. Store a bookmark and the path for each; show it as disconnected when the volume isn't mounted.
  - **Where a destination may not be.** Shelf creates one `Shelf Backups/` folder inside a destination, so the folder may not be inside a library folder, inside a known project folder, inside Shelf's own Application Support folder, or nested with another destination in either direction. Otherwise Shelf writes into a tree it promises only to read (principle 2) and the next snapshot starts copying the object store into itself. `DestinationPolicy` decides this from paths alone, and a folder named `Shelf Backups` is pruned from every scan regardless, because a folder can become a library folder after a destination is already inside it.
  - The kind is how the user filed the folder, not something Shelf detects — all three are plain folders (principle 6). It drives the card's icon and the preference for a local or network copy over a cloud one when restoring (§6).
- **Snapshot engine:** content-addressed and de-duplicated, so identical files are stored once.
  - `dest/Shelf Backups/objects/ab/<sha256>` holds the file contents (write to a temp file, then rename).
  - `dest/Shelf Backups/snapshots/<project-id>/<timestamp>.json` is the manifest: project path, created time, and a list of `{relative path, sha256, size, mtime}`.
  - Hash cache keyed by (path, size, mtime) so unchanged files aren't re-hashed.
  - Skip a project if its file list matches the last snapshot.
  - Library samples are **not** copied unless the "also copy library samples" setting is on (default off; the user's sample library is synced separately).
- **Triggers:** Live quits (watch `NSWorkspace` app termination for Ableton Live's bundle id and wait until its writes settle), a daily time, and manual (per project or "Back up N changed").
- **Never snapshot a set mid-save:** wait until its size and modification time have been stable for a few seconds.
- **Retention:** daily N, weekly N, then a choice about everything older — **keep it all** (the default) or **thin it to one per calendar month, for ever**. Prune unreferenced objects afterwards. The two readings of "keep forever" both ship because §5 was ambiguous and they cost very different amounts of disk over a year (#25). The default is keep-everything deliberately: monthly thinning *deletes history the other mode keeps*, so it is never something an upgrade does to you (principle 3). A stored policy naming a mode Shelf does not recognise reads as keep-everything, never as monthly.
- **Verify:** after writing, re-hash new objects.
- **Restore:** always into a new folder next to the original (`<name> (restored <date>)`). Never overwrite.
  - The date is **the restore date**, not the snapshot's: the word is "restored", and which snapshot it came from is recorded exactly in the report and the database. A second restore on the same day appends a counter outside the parenthetical — `Night Bus Home (restored 2 Nov) 2` — so the `(restored <day> <month>)` part keeps one shape.
  - Overwriting is an **absent capability, not a check**: the folder is created with `createDirectory(withIntermediateDirectories: false)` and the name is retried when that fails, so there is no existence test to race. Files land via a temp name and `moveItem`, which cannot overwrite.
  - A manifest's relative paths are untrusted — they came off disk. A component is rejected if it is empty, `.`, `..`, or contains `/`, `:` or NUL; splitting alone is not enough, because one component can carry separators. Only directories the run itself created are written into, so a manifest cannot plant a symlink and then write through it.
  - A partial restore **proceeds and reports**: a missing or corrupt object names the file and is skipped. Only a missing parent folder or a destination with no object store aborts, and both are checked before anything is created, so a disconnected drive leaves no empty folder behind.
  - **Read back what was written.** The object in the store is always re-hashed before it is copied, which catches bit rot and a half-synced cloud file. Whether the bytes that *landed* are read back too is an option (`verifyWritten`), decided once per run from the manifest's total size: on below 4 GB, off above it, because the check costs a third pass over the project. The check happens before the rename, exactly as the object store does it on the way in, so a file that fails never appears in the restore folder — it is reported as a skip. The report names the files it verified, so "complete" means the same thing every time.
- **The app's own database** (notes, tags, ratings) is included in every backup run so user data survives too.

---

## 6. Archive (finished projects)

Goal: one self-contained, verified zip per project that opens on any Mac with nothing missing.

1. **Check.** Samples (found vs missing), plugins (installed vs missing), number of sets, Live version. **Block** if any sample is missing. Warn (don't block) if a plugin is missing. The counts cover **the sets this archive will contain**, decided by the step 2 options rather than by the project's current set: turn on "include Live's auto-backups" and the backups' samples are checked too, which is the point — otherwise step 1 says "all good" and step 2 aborts on samples nobody was told about. A sample several set versions share is counted once, because the archive carries one copy of it.
2. **Collect.** Two options:
   - **Shelf collects into the archive copy (default).** Copy the project folder to a staging area, copy every referenced sample that lives outside the project into the copy's `Samples/Collected/…` (keep file names, avoid collisions), and **rewrite the sample references in the copied sets** to point at the collected files: set `RelativePathType` to 3, set `RelativePath`, and update `Path`. Leave `OriginalFileSize` and `OriginalCrc` alone. The originals (project and sample library) are never touched.
   - **"I'll do Collect All and Save in Live."** Open the set in Live, wait for the user, then re-check that nothing points outside the project folder. (No outside app can trigger Live's own Collect All and Save, which is why the first option exists.)
   - Options: include Core Library and Pack samples (default **on**, as they may not exist on the next Mac); include all set versions (default on); include Live's `Backup/` folder (default off); leave out unused files (4.10).
   - **Collected samples that are not the size the set expected** are **listed, never blocked**. `OriginalFileSize` is left alone by the rewrite, so after collect it still describes the file the reference originally named — the only signal there is for a plan that repointed a reference at the wrong file of the right name, which the resolve gate cannot see. It is not reliable enough to fail on: a Splice sample downloaded again makes a stale value disagree with an archive that is perfectly good. Step 2 therefore shows them as information ("3 collected samples are not the size the set expected") with the file and both sizes.
   - **Rewriting `.als` safely:** decompress, then change only the `Path`, `RelativePath` and `RelativePathType` values inside `SampleRef/FileRef`, keeping everything else byte-for-byte identical (a targeted edit, not a full XML re-serialise). Then recompress with gzip. Afterwards, re-parse the new file and confirm every sample resolves inside the staging folder. **This is the riskiest code in the app: test it hard against the fixture and real projects, and open the result in Live by hand during development.**
   - **The gzip writer is fixed-Huffman DEFLATE** (`ALSDeflate`), not zlib: `ShelfCore` is portable and Foundation ships only the raw-DEFLATE *decompressor*. Fixed tables mean no tree building — the part of an encoder most likely to be subtly wrong is absent — and the ratio comes from an LZ77 hash-chain matcher, because fixed Huffman gives ASCII literals the same 8 bits a stored block does. Stored blocks are still encoded and kept when they come out smaller, so the output is never worse than the uncompressed writer this replaced. A rewritten set is about **1.4× the size Live writes**, down from ~4× (#40). Correctness is held by decoding with implementations that are not Shelf's: Foundation's zlib and `/usr/bin/gzip`, over every fixture set and the format's edges (the 143/144 code-length boundary, the longest match, the furthest distance).
3. **Zip.** `<Project> (archived YYYY-MM-DD).zip` (use `ditto`-compatible zip, keeping macOS metadata sensibly). Inside the project folder, add `ARCHIVE.txt` containing: the Live version, every plugin with its format, maker and version where known, notes, tags, rating, the date archived, and a SHA-256 for every file. Show a size breakdown (project, library samples, Core Library).
4. **Copy and verify.** Copy the zip to each chosen destination, re-read it, check the zip's checksum, and test-extract it (or verify every entry's checksum) to confirm every sample resolves inside it. Show each destination as *verified*, or *syncing* if it's a cloud folder still uploading (best effort: check the file is complete locally).
5. **Afterwards.**
   - Either move the original project folder to the **Bin** once all copies are verified, or keep it.
   - Keep a **listening copy** of every bounce on the Mac: compressed high quality (AAC ~256 kbps, the default) or the original WAV.
   - The project stays in the library with status **Archived**, keeping its metadata (stats, tracks, plugins, versions, notes, tags, rating, waveform peaks, loudness), the listening copies, the archive record (zip name, size, checksum) and the destinations with their last-verified dates.

**Unarchive / restore:** pick the fastest reachable destination (prefer a local or network one over a cloud folder), copy the zip, verify, extract into the Projects folder (never overwriting; add a suffix if the name exists), check it parses with no missing samples, and set the status back to Finished. Before restoring, show free space, the restore location, the installed Live version vs the saved one, and installed vs required plugins. **Download zip only** just copies the zip to a chosen folder.

---

## 7. Audio

- **Playback:** AVAudioEngine with smooth seeking, and output device selection (system default or a chosen device).
- **Waveforms:** drawn from the cached peaks; the current position is highlighted in the accent colour.
- **Offline analysis** (when a bounce first appears, in the background):
  - integrated loudness (ITU-R BS.1770 / EBU R128 with gating)
  - short-term max
  - loudness range
  - true peak (4× oversampled)
  - stereo correlation
- **Live meters during playback:** L/R peak bars, momentary/short-term loudness, correlation.
- **A/B:** switch between two bounces at the same position. **Match loudness** applies a gain offset from the difference in integrated LUFS.
- **Note pins:** add a timestamped note to a bounce. Pins show as numbered markers over the waveform and a list beneath it. Two ways in, because Phase 1 already made a plain waveform click **scrub** and that is what people will expect: an **Add note** button pins at the playhead (discoverable, keyboard-reachable), and **option-click** on the waveform pins at any moment. A plain click still scrubs. Pins belong to a bounce row (`note_pin.bounce_id`), so a bounce file the indexer has not seen cannot carry one and the controls are hidden for it rather than shown and broken.
  - **Still open:** collision handling. The mockup draws pins at percentage positions with none, so two notes within ~22px overlap — decide whether they cluster, stagger, or collapse into a count.

---

## 8. SoundCloud

Facts checked December 2026 (re-check the docs during the build):
- The official API supports uploading tracks to the user's account (`POST /tracks`, multipart). Uploads are **private by default** unless `sharing` is set to public. Private tracks are shared via secret links. Limits: 4 GB per file, 24 h of audio.
- Uploading on the user's behalf uses **OAuth 2.1 Authorization Code + PKCE**. Do this with `ASWebAuthenticationSession` and a custom URL scheme redirect.
- **Registering the API app requires a SoundCloud Artist Pro subscription.** The user has one.
- **To confirm in the build:** how to get the private track's **secret link** from the API (the response or a follow-up call), so "Copy secret link" works.

**Re-checked against the published API documentation on 2026-12-23.** Four details differ from what the shape of the flow would suggest, and all four are now pinned by tests:
- **The token exchange requires `client_secret` as well as the PKCE verifier.** A standard OAuth 2.1 public client sends no secret — PKCE exists so it does not have to. SoundCloud requires both, so Shelf has to hold one. Acceptable for a tool one producer runs on their own Mac (it sits in the Keychain beside the tokens); it would not be if Shelf were distributed.
- **API requests use `Authorization: OAuth <token>`, not `Bearer`.**
- **Refresh tokens are single use.** Each refresh returns a new one; a client that keeps the old one is locked out. Access tokens last about an hour.
- **`track[sharing]` defaults to `public`.** Shelf always sends it explicitly — relying on a remote default to stay what it is today would be a poor way to keep an unreleased mix off the internet.
- Endpoints: `https://secure.soundcloud.com/authorize`, `https://secure.soundcloud.com/oauth/token`, `POST https://api.soundcloud.com/tracks` with `track[...]` multipart field names.

Behaviour:
- Settings → Connected accounts: connect/disconnect, default privacy (Private), title template `{project} ({bounce})`, optionally put BPM, key and tags in the description, offer to upload new bounces, warn before uploading a bounce whose hash is already uploaded.
- Project page strip: upload state per bounce (with upload progress), **Copy secret link**, **Open on SoundCloud**.
- Store a mapping from bounce hash to SoundCloud track id, permalink and secret link.
- Tokens go in the Keychain. Refresh as needed and handle revoked access gracefully.

---

## 9. Data model (SQLite, suggested)

- `library_folder(id, path, bookmark, added_at)`
- `project(id, folder_path, display_name, status, rating, notes, created_at, last_modified, current_set_id, archived bool)`
- `tag(project_id, tag)`
- `todo(id, project_id, text, done, position)`
- `set_file(id, project_id, path, is_backup, size, mtime, content_hash, live_version, tempo, time_sig, key_root, key_scale, in_key, track_count, scene_count, arrangement_end_beats, parsed_json)`
- `save_log(id, project_id, set_name, mtime, content_hash, size, live_version, tempo, track_count, scene_count, unique_sample_count, plugins_json, recorded_at)` — `live_version` and `unique_sample_count` were added to the original sketch because §4.5 diffs both; without them two of the six "what changed" clauses go blank as soon as Live rotates away the `Backup/` file. Unique on `(project_id, content_hash)`: the hash **is** the identity of a save, so re-parsing a set on every rescan cannot append a duplicate, and versions group by project folder rather than by set name (sets in `Backup/` carry an older name).
- `sample_ref(set_id, path, relative_path, relative_path_type, resolved_path, status, original_size, original_crc)`
- `plugin_use(set_id, format, name, maker, uid_or_codes, count, track_names_json)`
- `installed_plugin(format, name, maker, version, bundle_path, codes)`
- `bounce(id, project_id, path, size, mtime, hash, duration, sample_rate, lufs_i, lufs_st_max, true_peak, lra, correlation, peaks_path, listening_copy_path)`
- `note_pin(id, bounce_id, seconds, text, created_at)` — a pin belongs to a **bounce**, not a project: "the vocal is late here" is about one mix at one moment, and carrying it to the next bounce would point it at a timestamp that means something else.
- `destination(id, kind[external|network|cloud], name, path, bookmark, use_for_backups, use_for_archives, added_at, removed_at)`
- `project_backup_identity(backup_id, folder_path, display_name, created_at)`
- `snapshot(id, backup_id, destination_id, created_at, manifest_path, file_count, bytes_total, bytes_added, content_digest, verified_at)`
- `file_hash_cache(path, size, mtime, sha256, hashed_at)`
- `archive(id, project_id, zip_name, size, sha256, created_at, archive_txt)`, `archive_copy(archive_id, destination_id, path, verified_at, state)`
- `soundcloud_upload(bounce_hash, track_id, permalink, secret_link, sharing, uploaded_at)`
- `settings(key, value_json)`

**Migrations are appended per feature, not per phase.** `v1-library` is Phase 1; `v2-destinations`
adds only `destination`; `v3-snapshots` adds the three tables above. The remaining tables arrive
with the code that reads them, so no column is frozen before anything has used it. A shipped
migration is never renamed, reordered or rewritten —
`MigrationTests.migrationNamesAreStable` pins the list.

**A snapshot belongs to a `backup_id`, not to `project.id`.** `project` is keyed by `folder_path`
and the scan's upsert mints a new row whenever a folder moves, so hanging a backup history off the
rowid would orphan it on a rename and destroy it on a delete. `project_backup_identity` therefore
has **no foreign key to `project`**, and the engine also writes
`snapshots/<backup-id>/project.json` on the destination so a drive can be read on a Mac whose
database knows nothing about it.

**Archived projects are exempt from `clearScanData()` and `pruneProjects()`.** Once §6.5 moves the
original folder to the Bin, no rescan can rediscover that project, so its `bounce` rows are the only
record of the listening copies, peaks and loudness §6.5 promises survive. Settings → Rebuild library
would otherwise destroy them in one click.

**Removing a destination is a soft delete** (`removed_at`). `snapshot` and `archive_copy` both point
at `destination`, and §3.7 keeps showing an archived project's copies and their last-verified dates
for good, so a removed row has to stay readable instead of cascading a hole through the history. The
unique index on `path` is partial (`WHERE removed_at IS NULL`), so a folder can be added again later.
Removing a destination never touches the `Shelf Backups/` folder on disk; the user deletes that by
hand if they want the space (principle 3).

---

## 10. Build phases (each ends usable)

**Phase 1: Library**
- `ShelfCore`: `.als` parsing (4.2–4.8), project scanning, folder watching, installed-plugin scan.
- Library screen, project page, Plugins screen, Settings (folders, bounces, statuses).
- Missing-sample banner and all missing-sample and missing-plugin warnings.
- Bounce discovery, waveform, simple playback.
- Notes, tags, rating, status, to-dos.
- *Done when:* the fixture parses to the expected values in `fixtures/README.md`, the user's real `~/Music/Ableton` library shows correctly, and missing samples and plugins are flagged with no false positives.

**Phase 2: Backups and archive**
- Destinations, the snapshot engine, triggers, retention, restore.
- The save log and version summaries.
- The archive wizard (both collect modes), `ARCHIVE.txt`, copy and verify, listening copies, archived project page, unarchive and restore, download zip only.
- *Done when:* archiving the fixture produces a zip that, extracted on a clean folder, has every sample present and the rewritten sets parse with zero missing; restore never overwrites.

**Phase 3: Audio extras and SoundCloud**
- Full meters, A/B with loudness match, note pins.
- SoundCloud connect, upload, secret link, settings.
- Optional extras (section 11) if wanted.

---

## 11. Open questions / later

- ~~**Scale index table** for `ScaleInformation/Name` in Live 12~~ — **answered**, see 4.3. Still unconfirmed: a round-trip (save a set in a known scale and check the index) and what the field holds for a user-defined scale.
- **SoundCloud secret link** retrieval (8) — **partly answered**. The documentation confirms a `secret_token` exists and is what unlocks a private track, and that the share link is the permalink with the token appended. It does **not** say whether the token comes back on the upload response. Shelf reads it from the response when present and falls back to a follow-up `GET /tracks/{id}`; which of the two actually happens needs one real upload to settle. This is the last thing in Phase 3 that cannot be answered without credentials.
- **`OriginalCrc` is not a CRC-32.** It is an unidentified 16-bit value that doesn't match the standard CRC-16 variants, so relink-by-CRC is not implementable today. Treat it as opaque — only useful for comparing two FileRefs to each other.
- **Untested by the fixture**, and needed before trusting the parser on the real library: grouped tracks (`GroupTrack` / non `-1` `TrackGroupId`), frozen tracks and comped takes, a plugin nested inside a rack, VST2 plugins, and Core Library / Pack samples (`RelativePathType` 1, 5 and 7 were only seen on non-sample FileRefs). The tests for all seven are written and **skip until the fixture exists** (`PendingFixtureTests`); `docs/capturing-fixtures.md` says exactly what one Live 12 set has to contain, and dropping `fixtures/Feature Sweep/` in is the whole job (#12).
- **"Time in Live" per project:** needs a reliable way to know which set is open (e.g. Live's window title via Accessibility, which requires permission). Optional; drop it if it's unreliable.
- **Older Live versions** (10/11): confirm the `MasterTrack`, `RootNote` and old-style `RelativePath` element formats with a real older set. Archive collect now **detects** the nested `PathElement` form and refuses the set with "this was saved by an older version of Live — use Collect All and Save" rather than a field-level splice error (#41), and the detection is tested against a synthesised set. Whether a real Live 10/11 set actually uses that form is still unobserved; `fixtures/Legacy Live/` and the skipped tests in `PendingFixtureTests` are waiting for one. If it turns out older Live writes flat attributes too, the refusal is dead code worth deleting.
- **Plugin version detection** for "Older version" is best effort.
- ~~**Per-destination backup schedules**~~ — **answered: global only** (issue #18). One "daily at HH:MM" plus "on Live quit" applies to every destination marked `use_for_backups`, which is what §3.3's Backup rules panel and §5 describe and what `v2-destinations` shipped. The mockup's "Weekly · Sun 02:00" on the NAS card was flavour and is gone: a destination card now shows the real global rule ("Backed up daily at 07:00 and when Live quits"), with one line under the cards saying the schedule covers all of them. No schedule column is added to `destination` (§9); per-destination schedules stay additive as nullable columns in a later migration if they are ever wanted. The related sub-question is answered the same way, by what the code does: a run writes to **every** destination marked for backups, one at a time — there is no nominated primary, `destination` has no such column, and `DestinationStore.destinationsForBackups()` returns all of them (as `ArchiveRunner.run` already loops over every archive destination).
- ~~**Retention's "forever"**~~ — **answered**: both readings ship as a setting, defaulting to the literal one (see §5). `SnapshotRetentionTail` is a *mode*, not a third count, because "for ever" has no far boundary to configure. The Backup rules panel carries the choice, and its `daily N · weekly N · …` line names the tail rather than always reading "forever".
- **`OriginalCrc` and the archive rewrite.** `OriginalFileSize` and `OriginalCrc` are left alone by collect (§6.2), so a rewritten `FileRef` keeps values describing the original file. That is deliberate and matches what Live itself writes.
- **Integrated cloud syncing** (vendor APIs) is explicitly out of scope; destinations are folders.
- Dropped on purpose: pinning, collections (tags cover it), play history, drive searching and relinking for samples.

---

## 12. Testing

- `ShelfCore` unit tests run against `fixtures/` (see expected values in `fixtures/README.md`). Never modify the fixture; copy it to a temp folder for anything that writes.
- The fixture's sets contain the user's real absolute paths (`/Users/gavinmerry/…`). Tests must inject the User Library root and must not depend on files outside the repo. In the repo, the 5 User Library (Splice) samples are absent, which makes the fixture a good **missing-sample** test case. The 5 Live-made project samples are present.
- Archive tests: collect into staging with a fake User Library containing stand-in files for the 5 missing samples, then verify that the rewritten sets resolve everything inside the staging folder, and that bytes outside the edited elements are unchanged.
- Add more fixtures over time (an older Live 10/11 set, a set with Group tracks and racks, a set with Core Library samples).
