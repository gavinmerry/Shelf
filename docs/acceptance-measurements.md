# Phase 1 acceptance measurements

Produced by `scripts/acceptance.sh --record`. Numbers are per-machine — compare a
re-run against the previous one rather than against someone else's.

| Measurement | Value |
|---|---|
| Measured | 2026-12-23 15:20 GMT |
| Library | ~/Music/Ableton |
| Projects | 22 |
| Sets parsed (cold) | 371 |
| Cold scan (Debug) | 166.53s |
| Cold scan (Release) | 21.20s |
| Warm scan (Debug) | 0.07s |
| Warm scan (Release) | 0.04s |
| Sets re-parsed when warm | 0 |
| Missing samples | 6 |
| Distinct missing-sample groups | 6 |
| Synthetic scale | 120 set-only projects — cold 13.57s, warm 0.09s, warm re-parsed 0 |

## Missing samples, as classified

Every row here must be a genuinely absent file: "no false positives" is the Phase 1
acceptance bar (DESIGN.md §10).

**Paths are deliberately not recorded.** This file is committed and the repository is
public, and the full paths name a real person's folder layout, unreleased track titles
and sample-pack purchases. What a re-run needs to diff is the counts and how each row
was classified; run the script yourself to see which files they are.

```
backup   type=1  x1  <path withheld>
backup   type=1  x1  <path withheld>
backup   type=1  x1  <path withheld>
backup   type=1  x1  <path withheld>
backup   type=1  x1  <path withheld>
backup   type=1  x1  <path withheld>
backup   type=1  x1  <path withheld>
backup   type=1  x1  <path withheld>
backup   type=1  x1  <path withheld>
backup   type=1  x1  <path withheld>
backup   type=1  x1  <path withheld>
backup   type=1  x1  <path withheld>
```

## Raw

```
[shelf] SCALE 120 set-only projects — cold 13.57s, warm 0.09s, warm re-parsed 0
[shelf] COLD ~/Music/Ableton: projects=22 parsed=371 cached=0 failures=0 bouncesAnalysed=0 bouncesSkipped=0 bouncesFailed=0 projectsWithMissingSamples=4 missingSamples=6 duration=166.53s
[shelf] COLD progress updates: 379, longest gap: 16.00s
[shelf] WARM ~/Music/Ableton: projects=22 parsed=0 cached=371 failures=0 bouncesAnalysed=0 bouncesSkipped=0 bouncesFailed=0 projectsWithMissingSamples=4 missingSamples=6 duration=0.07s
[shelf] ROWS project=22 set_file=371 (unparsed 0) sample_ref=13645 plugin_use=4359 bounce=55 (analysed 0)
[shelf] MISSING-ROWS total distinct groups: 6
[shelf] RELEASE-COLD ~/Music/Ableton: projects=22 parsed=371 cached=0 failures=0 bouncesAnalysed=0 bouncesSkipped=0 bouncesFailed=0 projectsWithMissingSamples=4 missingSamples=6 duration=21.20s
[shelf] RELEASE-COLD progress updates: 379, longest gap: 0.52s
[shelf] RELEASE-WARM ~/Music/Ableton: projects=22 parsed=0 cached=371 failures=0 bouncesAnalysed=0 bouncesSkipped=0 bouncesFailed=0 projectsWithMissingSamples=4 missingSamples=6 duration=0.04s
[shelf] ROWS project=22 set_file=371 (unparsed 0) sample_ref=13645 plugin_use=4359 bounce=55 (analysed 0)
[shelf] MISSING-ROWS total distinct groups: 6
```
