# Findings from a real Ableton project (Triple Point - UKG Idea 2)

Source: user-supplied zip, Live 12.4.17 on macOS. Notes for DESIGN.md / Claude Code handoff.

## Folder layout
- `<Project>/<Set>.als` — current set (gzip-compressed XML, ~470 KB → 1.9 MB XML)
- `<Project>/Backup/<old set name> [YYYY-MM-DD HHMMSS].als` — Live auto-backups. Named after the set's name *at the time* (here `post_ben_ufo`, the set was later renamed), so group versions by project folder, never by set name.
- `<Project>/Samples/Processed/Crop/…wav` — created by Live's Crop Sample; `Samples/Processed/Stems/… (Vocals).wav` — created by Live 12 stem separation. Each has a `.asd` analysis file next to it.
- `<Project>/Ableton Project Info/` — empty in this project. Don't rely on its contents; its presence marks a project folder. (It is absent from the repo copy: git cannot store an empty directory.)
- `<Project>/Icon` — macOS custom folder icon (0 bytes). The repo copy's name has **no** trailing carriage return, and the icon data lived in a resource fork that git dropped. Preserve or skip safely when zipping.
- `<Project>/.MAKID/project-data.json` — written by another project-manager app (MAKID). Our app must not depend on it, must not write its own data into project folders, and must leave unknown dot-folders alone.
- No bounces in the project folder: bounce discovery must also look elsewhere (user's export folder — to confirm).

## Root / version
`<Ableton MajorVersion="5" MinorVersion="12.0_12402" Creator="Ableton Live 12.4.17" …>`

## Tempo, time signature, key
- Tempo: `LiveSet/MainTrack/DeviceChain/Mixer/Tempo/Manual@Value` (Live 12 uses `MainTrack`; older sets use `MasterTrack`). Here 139.5. **Trap:** the 8 `LiveSet/Scenes/Scene/Tempo` elements carry a value directly as `@Value` (120 here, `IsTempoEnabled=false`); the master tempo has no `@Value` and keeps its value in the `Manual` child. A `//Tempo/@Value` search returns the wrong number 8 times and misses the right one.
- Time signature: `LiveSet/MainTrack/DeviceChain/Mixer/TimeSignature/Manual@Value` = 201 → numerator = v % 99 + 1 = 4, denominator = 2^(v // 99) = 4. Integer division — float gives 4.08. Clip-level `TimeSignature` elements use a different, unencoded shape and must be skipped.
- Key: `LiveSet/ScaleInformation/Root@Value` (0 = C … 11 = B) and `ScaleInformation/Name@Value` (a numeric index in Live 12, here 0), plus `LiveSet/InKey@Value` (true here). Only show a key when `InKey` is true. **Anchor `ScaleInformation` as a direct child of `LiveSet`** — there are 13 more, one per clip. The index → scale name table is now resolved; see DESIGN.md §4.3.
- Root attributes: `MinorVersion` is identical (`12.0_12402`) for 12.4.6 and 12.4.17 sets. Only `Creator` distinguishes point releases.

## Tracks
`LiveSet/Tracks/*` children: `MidiTrack`, `AudioTrack`, `GroupTrack`, `ReturnTrack`. Name in `Name/EffectiveName@Value`. Devices in `DeviceChain/DeviceChain/Devices/*` (e.g. `DrumGroupDevice`, `PluginDevice`, `AuPluginDevice`, `Reverb`, `Delay`). Devices nest (plugins inside Drum Racks), so scan recursively.

## Plugins
- A device is a third-party plugin **iff it has a `PluginDesc` child**. `Reverb`, `Delay`, `Limiter`, `DrumGroupDevice` and `DrumCell` have none.
- VST3: `Vst3PluginInfo/Name@Value` (+ `Uid`, `DeviceType`) inside `PluginDevice`. Seen: Phase Plant, EchoBoy, FASTERMASTER. `Uid` appears **twice** per plugin (once under `Preset/Vst3Preset`) — take the direct child.
- AU: `AuPluginInfo/Name@Value` and `Manufacturer@Value`, plus `ComponentType/SubType/Manufacturer` four-char codes (exact match against installed AUs), inside `AuPluginDevice`. Seen: Pro-Q 3 (FabFilter). Codes are **signed Int32** — `1635085670` = `0x61756D66` = `aumf`. Use `UInt32(bitPattern:)`; `Uid` fields go negative.
- VST2: `VstPluginInfo/PlugName@Value` (none in this set).
- **Correction:** Pro-Q 3 is a *sibling* of `DrumGroupDevice` in the DRUMS track's top-level `Devices`, not inside the rack. This set contains no plugin nested in a rack. FASTERMASTER sits on `LiveSet/MainTrack`, a sibling of `Tracks`.
- The 12.4.6 backup holds Serum 2 as two separate `PluginDevice` elements — de-duplicate by (name, uid).

## Samples — the important part
Only a `FileRef` whose **immediate parent** is `SampleRef` counts as a sample (allowlist the parent; the preset refs nest their `FileRef` two levels below the wrapper, so an element-name blocklist never matches). In this set: 22 `FileRef`s, 12 samples → 10 unique files, 10 non-samples. **5 of the 12 live in the Drum Rack device tree** (`DrumGroupDevice > Branches > DrumBranch > DeviceChain > MidiToAudioDeviceChain > Devices > DrumCell > UserSample > Value > SampleRef`), not in any clip — a clip-only walk finds none of the files that are actually present. Both `<SampleRef>` and `<SampleRef Id="0">` occur. Each FileRef has: `RelativePathType`, `RelativePath`, `Path` (absolute), `Type`, `LivePackName`, `LivePackId`, `OriginalFileSize`, `OriginalCrc`, `SourceHint`.
- `RelativePathType 3` = relative to the project folder (`Samples/Processed/Crop/…`).
- `RelativePathType 6` = relative to the User Library (`Samples/Splice/…` → `~/Music/Ableton/User Library/Samples/Splice/…`). This is the user's main sample library (Splice downloads).
- Same sample can be referenced several times (one file used 3×): de-duplicate by path.
- `OriginalFileSize` matches the file on disk exactly. **`OriginalCrc` is NOT a CRC-32** — it is a 16-bit value that could not be reproduced with CRC-16/ARC or CRC-16/CCITT over the whole file or the first 1k/4k/16k. Relink-by-CRC is therefore not implementable; treat the value as opaque.
- Resolve order (**corrected**, see DESIGN.md §4.8): project folder + `RelativePath` (type 3) → User Library + `RelativePath` (type 6) → absolute `Path` last. The absolute path points at the original project tree, which is the wrong tree once a project has been moved or copied.
- `RelativePath` is a flat attribute in Live 12; the legacy nested `PathElement` form does not appear.
- `SourceHint` carries `splice:<uuid>` for Splice downloads, and is empty for Live-made files.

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
