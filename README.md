# Shelf

*(working name)*

A macOS app for organising Ableton Live projects. It shows every project with its BPM, key, tracks, plugins, samples and bounces, warns about missing samples and plugins, plays bounces back with proper loudness meters, keeps versioned backups, and archives finished projects into verified, self-contained zips on a NAS or cloud folder. It can also upload bounces privately to SoundCloud.

Status: **design complete, build not started.**

## Repo layout

| Path | What |
|---|---|
| `DESIGN.md` | The full spec. Start here. |
| `design/screens/` | Screenshots of every screen in the mockup |
| `design/source/` | Mockup source (`.dc.html`) with exact colours, spacing and copy. A reference, not code to reuse. |
| `docs/als-format-findings.md` | What a real Live 12 `.als` file contains, and the decisions made |
| `fixtures/` | A real Ableton project for tests, with expected values in `fixtures/README.md` |

## Building

macOS only. Build on a Mac with Xcode. The planned structure is a `ShelfCore` Swift package (logic, testable with `swift test`) plus a SwiftUI app target. See `DESIGN.md` §2 and §10.
