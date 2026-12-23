#!/bin/bash
#
# The Phase 1 acceptance measurements, in one command.
#
# The numbers DESIGN.md §10 judges Phase 1 on — project and set counts, cold and warm scan time,
# missing samples and plugins — have only ever been produced by remembering three environment
# variables and reading them off the console (GitHub #13). Re-measuring was an act of memory, so it
# did not happen, so a regression in scan cost or in missing-sample classification would have gone
# unnoticed until someone thought to look.
#
#   scripts/acceptance.sh                      # synthetic scale only; needs no Ableton library
#   scripts/acceptance.sh ~/Music/Ableton      # the full measurement against a real library
#   scripts/acceptance.sh ~/Music/Ableton --release   # also measure Release, the honest number
#   scripts/acceptance.sh ~/Music/Ableton --with-ui   # also the real-library playback UI test
#   scripts/acceptance.sh ~/Music/Ableton --record    # write docs/acceptance-measurements.md
#
# Measure with --release before believing a scan time. Debug is roughly 7x slower on the parser
# (148.79s against 20.92s for 371 sets, measured 2026-12-23), and the gap is wide enough that a
# Debug figure read as a regression is the obvious mistake to make here.
#
# Nothing here writes to the library. The measurement suite indexes into a temp database and
# DESIGN.md §1's "never write into project folders" is enforced by its own test suite.

set -uo pipefail

cd "$(dirname "$0")/.."
REPO_ROOT="$(pwd)"

LIBRARY=""
WITH_UI=0
RECORD=0
RELEASE=0

for arg in "$@"; do
    case "$arg" in
        --with-ui) WITH_UI=1 ;;
        --record)  RECORD=1 ;;
        --release) RELEASE=1 ;;
        -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)         LIBRARY="$arg" ;;
    esac
done

# Expand a leading ~ ourselves: the path usually arrives quoted.
[ -n "$LIBRARY" ] && LIBRARY="${LIBRARY/#\~/$HOME}"

LOG="$(mktemp -t shelf-acceptance)"
trap 'rm -f "$LOG"' EXIT

say() { printf '\n\033[1m%s\033[0m\n' "$1"; }

# ---------------------------------------------------------------- synthetic scale (always runs)

say "Synthetic library at scale (no Ableton library needed)"
( cd ShelfCore && swift test --filter SyntheticLibraryScaleTests 2>&1 ) | tee -a "$LOG" \
    | grep -E '^\[shelf\]|error:|Test run with' || true

# ------------------------------------------------------------------- real library (needs a path)

if [ -z "$LIBRARY" ]; then
    say "No library path given — skipping the real-library measurement"
    echo "Pass one to measure it, e.g: scripts/acceptance.sh ~/Music/Ableton"
elif [ ! -d "$LIBRARY" ]; then
    say "No such folder: $LIBRARY"
    exit 1
else
    say "Real library measurement against $LIBRARY"
    ( cd ShelfCore && SHELF_REAL_LIBRARY="$LIBRARY" swift test --filter RealLibraryMeasurement 2>&1 ) \
        | tee -a "$LOG" | grep -E '^\[shelf\]|error:|Test run with' || true

    if [ "$RELEASE" -eq 1 ]; then
        say "Real library measurement, Release build"
        ( cd ShelfCore && SHELF_REAL_LIBRARY="$LIBRARY" \
            swift test -c release --filter RealLibraryMeasurement 2>&1 ) \
            | sed 's/^\[shelf\] COLD /[shelf] RELEASE-COLD /; s/^\[shelf\] WARM /[shelf] RELEASE-WARM /' \
            | tee -a "$LOG" | grep -E '^\[shelf\]|error:|Test run with' || true
    fi

    if [ "$WITH_UI" -eq 1 ]; then
        # Deliberately not the default: this analyses every bounce it finds, which on a real
        # library is hours of audio, and it needs a frontmost GUI session to drive the app.
        say "Real library playback UI test (slow; needs an unlocked screen)"
        TEST_RUNNER_SHELF_REAL_LIBRARY_TESTS=1 \
        SHELF_REAL_LIBRARY="$LIBRARY" \
        xcodebuild -project Shelf.xcodeproj -scheme Shelf -configuration Debug \
            -destination 'platform=macOS' -derivedDataPath build/DerivedData \
            -only-testing:ShelfUITests/RealLibraryPlaybackUITests test 2>&1 \
            | tee -a "$LOG" | grep -E '\*\* TEST|error:|Executed [0-9]+ test' || true
    fi
fi

# --------------------------------------------------------------------------------- the table

field() { # field <line-prefix> <key>  -> value of key=… on that line
    grep -m1 "^\[shelf\] $1 " "$LOG" 2>/dev/null \
        | tr ' ' '\n' | grep -m1 "^$2=" | cut -d= -f2-
}

COLD_PROJECTS=$(field COLD projects)
COLD_PARSED=$(field COLD parsed)
COLD_DURATION=$(field COLD duration)
COLD_MISSING=$(field COLD missingSamples)
WARM_DURATION=$(field WARM duration)
WARM_PARSED=$(field WARM parsed)
RELEASE_COLD=$(field RELEASE-COLD duration)
RELEASE_WARM=$(field RELEASE-WARM duration)
SCALE_LINE=$(grep -m1 '^\[shelf\] SCALE' "$LOG" 2>/dev/null | sed 's/^\[shelf\] SCALE //')
MISSING_GROUPS=$(grep -m1 'MISSING-ROWS total distinct groups:' "$LOG" 2>/dev/null \
    | sed 's/.*groups: //')

# The console shows the real path; anything written to the repo shows ~, because that file is
# committed and the repository is public.
LIBRARY_SHOWN="${LIBRARY/#$HOME/~}"

TABLE="$(cat <<EOF
| Measurement | Value |
|---|---|
| Measured | $(date '+%Y-%m-%d %H:%M %Z') |
| Library | ${LIBRARY_SHOWN:-(not measured)} |
| Projects | ${COLD_PROJECTS:-–} |
| Sets parsed (cold) | ${COLD_PARSED:-–} |
| Cold scan (Debug) | ${COLD_DURATION:-–} |
| Cold scan (Release) | ${RELEASE_COLD:-not measured — pass --release} |
| Warm scan (Debug) | ${WARM_DURATION:-–} |
| Warm scan (Release) | ${RELEASE_WARM:-–} |
| Sets re-parsed when warm | ${WARM_PARSED:-–} |
| Missing samples | ${COLD_MISSING:-–} |
| Distinct missing-sample groups | ${MISSING_GROUPS:-–} |
| Synthetic scale | ${SCALE_LINE:-–} |
EOF
)"

say "Measurements"
echo "$TABLE"

if [ -n "${COLD_PROJECTS:-}" ] && [ "${WARM_PARSED:-x}" != "0" ]; then
    printf '\n\033[33m%s\033[0m\n' \
        "WARNING: a warm scan re-parsed ${WARM_PARSED} sets. It should re-parse none."
fi

if [ "$RECORD" -eq 1 ]; then
    OUT="$REPO_ROOT/docs/acceptance-measurements.md"
    {
        echo "# Phase 1 acceptance measurements"
        echo
        echo "Produced by \`scripts/acceptance.sh --record\`. Numbers are per-machine — compare a"
        echo "re-run against the previous one rather than against someone else's."
        echo
        echo "$TABLE"
        echo
        echo "## Missing samples, as classified"
        echo
        echo "Every row here must be a genuinely absent file: \"no false positives\" is the Phase 1"
        echo "acceptance bar (DESIGN.md §10)."
        echo
        echo "**Paths are deliberately not recorded.** This file is committed and the repository is"
        echo "public, and the full paths name a real person's folder layout, unreleased track titles"
        echo "and sample-pack purchases. What a re-run needs to diff is the counts and how each row"
        echo "was classified; run the script yourself to see which files they are."
        echo
        echo '```'
        grep '^\[shelf\] MISSING ' "$LOG" 2>/dev/null \
            | sed 's/^\[shelf\] MISSING //' \
            | sed 's#\(x[0-9]*\)  .*#\1  <path withheld>#' \
            || echo "(none recorded)"
        echo '```'
        echo
        echo "## Raw"
        echo
        echo '```'
        grep '^\[shelf\] ' "$LOG" 2>/dev/null \
            | grep -v '^\[shelf\] MISSING ' \
            | sed "s#$HOME#~#g" \
            || echo "(nothing)"
        echo '```'
    } > "$OUT"
    say "Wrote $OUT"
fi
