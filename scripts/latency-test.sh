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
# macOS runner is mostly a little slower than a Mac, up to 3 times for a few interactions, and swings
# more, so 50 ms can't be checked there; with --ci each one is checked against its own time on that
# runner instead. The rules are in scripts/latency_gate.py.
set -euo pipefail

cd -P "$(dirname "$0")/.."
start_args=()
mode=mac
while [ $# -gt 0 ]; do
    case "$1" in
        --ci) mode=ci; shift ;;
        --only) export WAX_LATENCY_ONLY="${2:?--only needs a comma-separated list of ids}"; shift 2 ;;
        *) start_args+=("$1"); shift ;;
    esac
done

# One timing run at a time on this Mac: each brings its window to the front to measure real key
# presses, so two take the keyboard from each other and lose checks. By hand it stops at once;
# --ci waits for the other run, and gives up with 75 ("not now") rather than with a verdict. The
# lock is held by file descriptor 9 of this script, so it is free again however the script ends.
if command -v lockf >/dev/null 2>&1; then
    lock="${WAX_LATENCY_LOCK:-/tmp/wax-latency-$(id -u).lock}"
    patience=0
    [ "$mode" = mac ] || patience=1800
    exec 9>>"$lock"
    rc=0
    lockf -s -t "$patience" 9 || rc=$?
    if [ "$rc" = 75 ]; then
        echo "latency-test: another timing run is going on this Mac, and two spoil each other; try again when it is done" >&2
        exit "$rc"
    fi
fi

OUT="$PWD/build/latency"
mkdir -p "$OUT"
rm -f "$OUT/report.json"
# The app writes its report and progress on the startup disk: with the checkout on an external
# drive, macOS holds an app's write there until someone allows access to a removable volume (#1230).
RUN_DIR="${TMPDIR:-/tmp}"
RUN_DIR="${RUN_DIR%/}/wax-latency-$(printf '%s' "$PWD" | shasum | cut -c1-12)"
REPORT="$RUN_DIR/report.json"
mkdir -p "$RUN_DIR"
rm -f "$REPORT" "$REPORT.progress"

# A screenshot session already open in this checkout is someone else's: refuse before the cleanup
# below could stop it (#1274). A mock.pid is a leftover, not a session, when its process is gone or
# is some other process that got its number (#1327).
if [ -n "$(scripts/screenshots.sh mock-pid)" ] \
    || pgrep -f "$PWD/build/screenshot-mode/Wax.app/Contents/MacOS/Wax" >/dev/null; then
    echo "latency-test: screenshot mode is running in this checkout; run 'scripts/screenshots.sh stop' first" >&2
    rm -rf "$RUN_DIR"
    exit 1
fi

# The mock gets a free port of its own unless one is given, chosen here so that the cleanup below
# and `start` mean the same one (#1274).
if [ -z "${SPOTIGLASS_MOCK_PORT:-}" ]; then
    SPOTIGLASS_MOCK_PORT="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
fi
export SPOTIGLASS_MOCK_PORT

cleanup() {
    scripts/screenshots.sh stop >/dev/null 2>&1 || true
    rm -rf "$RUN_DIR"
}
trap cleanup EXIT

# A playlist long enough that scrolling it is real work (#655).
WAX_LATENCY_PROBE="$REPORT" scripts/screenshots.sh start --release --long-playlist 1000 ${start_args[@]+"${start_args[@]}"} 9>&-   # nothing it starts may keep the lock

pid="$(pgrep -f "$PWD/build/screenshot-mode/Wax.app/Contents/MacOS/Wax" | head -1 || true)"
echo "==> measuring (the app quits by itself when it's done)"
scripts/latency-wait.sh "$REPORT" "$pid" 9>&-
cp "$REPORT" "$OUT/report.json"

python3 scripts/latency_gate.py "$OUT/report.json" scripts/latency-baseline.json "$mode"
