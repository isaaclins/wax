#!/usr/bin/env bash
# Times every interaction in a Release build and fails when one takes more than 50 ms (#656).
#
#   scripts/latency-test.sh [--only id,id] [--light]   build Release, time on the sample library, report
#   scripts/latency-test.sh --ci                         what CI runs: fail when one got slower (below)
#
# Runs the real app in screenshot mode (no account, no audio) with WAX_LATENCY_PROBE set: the app
# presses each shortcut and clicks each control itself, times it from the input to the first frame
# that shows it, writes build/latency/report.json and quits. The list of interactions and what each
# time means are in docs/latency.md.
#
# On a Mac, anything over 50 ms that isn't listed in scripts/latency-baseline.json fails. GitHub's
# macOS runners are 2-4 times slower than a Mac, so no interaction gets near 50 ms there; with --ci
# each one is checked against its own time on that runner instead. The rules are in
# scripts/latency_gate.py.
set -euo pipefail

cd "$(dirname "$0")/.."
OUT="$PWD/build/latency"
# The app writes the report and its progress on the startup disk, as screenshots.sh keeps its fake
# home there: a file call on an external disk waits on a macOS prompt nobody answers (#1229). The
# report is copied into build/latency when the run ends.
RUN="/tmp/wax-latency-$(id -u)/$(printf %s "$PWD" | shasum | cut -c1-12)"
REPORT="$RUN/report.json"
mkdir -p "$OUT" "$RUN"
rm -f "$REPORT" "$REPORT.progress" "$OUT/report.json"

start_args=()
mode=mac
while [ $# -gt 0 ]; do
    case "$1" in
        --ci) mode=ci; shift ;;
        --only) export WAX_LATENCY_ONLY="${2:?--only needs a comma-separated list of ids}"; shift 2 ;;
        *) start_args+=("$1"); shift ;;
    esac
done

cleanup() {
    scripts/screenshots.sh stop >/dev/null 2>&1 || true
    if [ -f "$REPORT" ]; then cp "$REPORT" "$OUT/report.json"; fi
    rm -rf "$RUN"
    rmdir "$(dirname "$RUN")" 2>/dev/null || true
}
trap cleanup EXIT

# A playlist long enough that scrolling it is real work (#655).
WAX_LATENCY_PROBE="$REPORT" scripts/screenshots.sh start --release --long-playlist 1000 ${start_args[@]+"${start_args[@]}"}

echo "==> measuring (the app quits by itself when it's done)"
# The wait looks the app's process up itself: on a busy Mac it may not be there yet (#1229).
LATENCY_APP="$PWD/build/screenshot-mode/Wax.app/Contents/MacOS/Wax" scripts/latency-wait.sh "$REPORT" ""

cp "$REPORT" "$OUT/report.json"
python3 scripts/latency_gate.py "$OUT/report.json" scripts/latency-baseline.json "$mode"
