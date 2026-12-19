# Findings from a real Ableton project (Triple Point - UKG Idea 2)

Source: user-supplied zip, Live 12.4.17 on macOS. Notes for DESIGN.md / Claude Code handoff.

## Folder layout
- `<Project>/<Set>.als` — current set (gzip-compressed XML, ~470 KB → 1.9 MB XML)
- `<Project>/Backup/<old set name> [YYYY-MM-DD HHMMSS].als` — Live auto-backups. Named after the set's name *at the time* (here `post_ben_ufo`, the set was later renamed), so group versions by project folder, never by set name.
- `<Project>/Samples/Processed/Crop/…wav` — created by Live's Crop Sample; `Samples/Processed/Stems/… (Vocals).wav` — created by Live 12 stem separation. Each has a `.asd` analysis file next to it.
- `<Project>/Ableton Project Info/` — empty in this project. Don't rely on its contents; its presence marks a project folder.
- `<Project>/Icon\r` — macOS custom folder icon (0 bytes, name ends in carriage return). Preserve or skip safely when zipping.
- `<Project>/.MAKID/project-data.json` — written by another project-manager app (MAKID). Our app must not depend on it, must not write its own data into project folders, and must leave unknown dot-folders alone.
- No bounces in the project folder: bounce discovery must also look elsewhere (user's export folder — to confirm).

## Root / version
`<Ableton MajorVersion="5" MinorVersion="12.0_12402" Creator="Ableton Live 12.4.17" …>`

## Tempo, time signature, key
- Tempo: `LiveSet/MainTrack//Tempo/Manual@Value` (Live 12 uses `MainTrack`; older sets use `MasterTrack`). Here 139.5.
- Time signature: `LiveSet/MainTrack//TimeSignature/Manual@Value` = 201 → numerator = v % 99 + 1 = 4, denominator = 2^(v // 99) = 4.
- Key: `LiveSet/ScaleInformation/Root@Value` (0 = C … 11 = B) and `ScaleInformation/Name@Value` (a numeric index in Live 12, here 0), plus `LiveSet/InKey@Value` (true here). Only show a key when `InKey` is true. Name index → scale name mapping still needs confirming (0 is presumably Major).

## Tracks
`LiveSet/Tracks/*` children: `MidiTrack`, `AudioTrack`, `GroupTrack`, `ReturnTrack`. Name in `Name/EffectiveName@Value`. Devices in `DeviceChain/DeviceChain/Devices/*` (e.g. `DrumGroupDevice`, `PluginDevice`, `AuPluginDevice`, `Reverb`, `Delay`). Devices nest (plugins inside Drum Racks), so scan recursively.

## Plugins
- VST3: `Vst3PluginInfo/Name@Value` (+ `Uid`, `DeviceType`) inside `PluginDevice`. Seen: Phase Plant, EchoBoy, FASTERMASTER.
- AU: `AuPluginInfo/Name@Value` and `Manufacturer@Value`, plus `ComponentType/SubType/Manufacturer` four-char codes (exact match against installed AUs), inside `AuPluginDevice`. Seen: Pro-Q 3 (FabFilter).
- VST2: `VstPluginInfo/PlugName@Value` (none in this set).

## Samples — the important part
Only `SampleRef/FileRef` counts as a sample. Each FileRef has: `RelativePathType`, `RelativePath`, `Path` (absolute), `Type`, `LivePackName`, `LivePackId`, `OriginalFileSize`, `OriginalCrc`, `SourceHint`.
- `RelativePathType 3` = relative to the project folder (`Samples/Processed/Crop/…`).
- `RelativePathType 6` = relative to the User Library (`Samples/Splice/…` → `~/Music/Ableton/User Library/Samples/Splice/…`). This is the user's main sample library (Splice downloads).
- Same sample can be referenced several times (one file used 3×): de-duplicate by path.
- `OriginalFileSize` + `OriginalCrc` make relinking moved/renamed samples possible: search candidate files by size, then confirm by CRC.
- Resolve order: `Path` → project folder + `RelativePath` (type 3) → User Library + `RelativePath` (type 6).

**Ignore other FileRefs**: presets (`FilePresetRef`, `AbletonDefaultPresetRef`, `OriginalFileRef`) point at caches, the Live app bundle and even other people's machines (`/Users/nsh/…Live 11 Core Library…` from a pack author). Treating them as samples would flag false "missing" files.

## Arrangement vs session
- Clips under `ClipSlot` are session clips (7 here, 8 scenes). Arrangement clips are the rest — but exclude `LiveSet/GroovePool` (it contains a `MidiClip` groove).
- This idea is mostly session-based: arrangement only runs to beat 112 (~48 s). Show "Session idea · 8 scenes" rather than a misleading length.

## Version diffs are feasible
Parsing the Backup sets gave a clear history:
- 26 Oct: Live 12.4.6, 22 tracks, plugins Phase Plant + Serum 2
- 18 Dec: same
- 19 Dec 19:37: Live 12.4.17, 9 tracks, Serum 2 removed
- 19 Dec 19:37: + EchoBoy, Pro-Q 3
- current: + FASTERMASTER

## Housekeeping candidates
- `Samples/Processed/Stems/…(Vocals).wav` is not referenced by the current set: an unused file the archive step can offer to leave out.

## Decisions from the user (19 Dec)
- Key: only from the project's Scale Mode (`InKey` true → Root + Name). No Scale Mode → key left blank. No guessing from audio.
- Samples: warn when a referenced sample is missing. Do not search drives, relink, or manage sample-library locations; finding samples is Live's job. No "risky location" warnings.
- Bounces: exported into the project folder. Audio files in the project folder outside `Samples/` are bounces.
- MAKID: not used; its dot-folder won't be in real projects. Ideas taken from its data model: an app-side save log (tempo, track/scene count, content hash per save) independent of Live's Backup folder; pinning and collections (e.g. an EP); play history; cached waveform peaks; arrangement locators shown on the waveform.
- Archived projects stay in the library: keep a listening copy of each bounce on the Mac (compressed by default, WAV optional), waveform, loudness, notes, tags, plugin list and version history. Archived project page offers Restore to this Mac (fastest reachable destination first, others as fallback, with free-space, Live-version and plugin checks) and Download zip only.
- Cloud is vendor-agnostic: a destination is just a folder (external drive, network share, or any cloud app’s sync folder). No vendor APIs, no vendor names hardcoded. The app writes the zip into the folder and verifies it; the user’s own cloud app does the uploading.
- SoundCloud integration: upload a bounce from the project page via the official API (OAuth Authorization Code + PKCE, POST multipart to /tracks). Default sharing = private; show "Copy secret link" / "Open on SoundCloud"; remember which bounce each upload came from. Settings > Connected accounts: default privacy, title template "{project} ({bounce})", put BPM/key/tags in the description, offer upload on new bounce, warn on duplicate upload. Registering the API app needs an Artist Pro subscription. Confirm in the build how to get the secret link for a private track from the API response.
