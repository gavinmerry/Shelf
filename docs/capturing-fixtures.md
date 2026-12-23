# Capturing the missing fixtures

Seven parser features have no fixture, so nothing exercises them in CI (GitHub #12), and archive
collect's refusal of the Live 10/11 path form is untested end to end (#41). Both need Live sets that
only the person with Live can save.

The tests are already written and are **skipped until the folders exist**
(`ShelfCore/Tests/ShelfCoreTests/ALS/PendingFixtureTests.swift`). Drop a folder in and the matching
tests start running — no code change needed, because `LibraryFixtures.fixturesRoot` finds project
folders by shape.

Two sets are needed, because the Live version is a property of the file and one set cannot be saved
by two versions.

---

## 1. `fixtures/Feature Sweep/` — one Live 12 set

A single project containing all of this at once. The point is coverage, not music; everything can be
two bars of nothing.

- [ ] **A group track with two tracks inside it.** Gives a `GroupTrack` and children whose
      `TrackGroupId` is not `-1`. The project page indents grouped tracks, which has only ever been
      checked by eye.
- [ ] **One frozen track.** Freeze an audio or MIDI track and leave it frozen when saving. It is
      unknown whether frozen tracks parse at all or produce phantom clips.
- [ ] **One comped take.** Record two takes into a take lane and comp between them.
- [ ] **A rack with a plugin inside it.** An Instrument or Audio Effect Rack containing a VST3 or
      AU plugin — *inside* the rack, not beside it. The fixture's existing Pro-Q 3 is deliberately
      a sibling of a Drum Rack, so the nested case is untested and the device-tree walk goes
      through racks.
- [ ] **One VST2 plugin instance.** A different `PluginDesc` shape from VST3 and AU. If no VST2 is
      installed, say so — this is the one item that may be impossible on a current Mac, and an
      unrecognised VST2 reads as a *missing* plugin, which is a false positive, and "no false
      positives" is the Phase 1 acceptance bar (DESIGN.md §10).
- [ ] **One Pack sample.** Any sample from an installed Ableton Pack.
- [ ] **One Core Library sample.** Any sample from Live's own Core Library.
      These two cover `RelativePathType` 1, 5 and 7, which have only ever been seen on *non-sample*
      `FileRef`s — so the resolve order for them is inferred, not observed.
- [ ] **Saved in a known scale.** Set Scale Mode on, pick something unambiguous — **G Minor** is a
      good choice because neither the root nor the scale is index 0, so an off-by-one shows up.
      Write down what you picked.
- [ ] **A user-defined scale, if Live 12 allows saving one.** What the field holds for a
      user-defined scale is unknown (DESIGN.md §11). Skip if not possible.

**Keep it small.** The existing fixture is 7.8 MB and all of it is committed. Replace long samples
with short ones *before* saving — a two-bar clip of a Core Library sample is as good as a four-minute
one. Do not run Collect All and Save: referenced-not-included is what makes a fixture a useful
missing-sample case.

---

## 2. `fixtures/Legacy Live/` — one Live 10 or 11 set

Only needs to be a project with **one audio clip referencing one sample**. What matters is the
version that saved it.

- [ ] Saved by **Live 10 or 11** (either is fine; note which).
- [ ] At least one sample reference, so there is a `SampleRef/FileRef` to look at.
- [ ] Ideally a `MasterTrack` rather than Live 12's `MainTrack`, which is automatic for that era.

This settles three things recorded as unconfirmed in DESIGN.md §11: the `MasterTrack` and `RootNote`
element names, and **whether older Live actually writes the nested `PathElement` form** for
`RelativePath`. Shelf already detects and refuses that form with an explanation (#41), and
`ALSLegacyNestedPathTests` proves the detection against a synthesised set — but whether a real older
set uses it has never been observed. If it turns out Live 10/11 writes flat attributes too, that is
a *good* result and #41's refusal becomes dead code worth deleting.

---

## After adding a folder

1. Run `cd ShelfCore && swift test` — the pending tests will start running and most will fail,
   because they assert values nobody has filled in yet.
2. Read the values off the failures and record them in `fixtures/README.md`, in the same shape as
   the existing fixture's table. **That file is the source of truth the tests assert against.**
3. Fill in the expectations in `PendingFixtureTests.swift`, replacing the placeholder assertions.

**The hard rule while doing any of this:** fixture files are read-only and must never be modified by
a test. Anything that writes copies to a temp folder first (CLAUDE.md, and the read-only invariant
suite in `ShelfCore/Tests/ShelfCoreTests/Safety/` enforces it).
