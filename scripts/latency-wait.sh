#!/usr/bin/env bash
# Waits for the latency probe's report (#680), as scripts/latency-test.sh runs it:
#
#   scripts/latency-wait.sh <report.json> <app pid>
#
# The app writes the id of each step it starts into <report.json>.progress, and while it launches
# what it still waits for ("the launch (waiting for: window, player)"). There's no limit for the
# whole run, which grows with every step added: it waits as long as each step starts within
# LATENCY_STEP_LIMIT seconds (default 300) of the last one, the launch counting as the first. A
# step is 8 tries of at most a 10 s setup, a 3 s timeout and a few seconds of putting the app back,
# about 3 minutes at worst. Fails with the step that got stuck, or when the app quit without a report.
# On CI the job's own timeout-minutes still caps the run.
#
# The probe writes its first line as soon as the app shows its window. With nothing written after
# LATENCY_LAUNCH_LIMIT seconds (default 120) the app is stuck before that, at launch (#1230: a
# macOS prompt held a file write there): it fails then, with where the app's main thread is.
set -euo pipefail

report="${1:?report path}"
pid="${2:-}"
limit="${LATENCY_STEP_LIMIT:-300}"
launch_limit="${LATENCY_LAUNCH_LIMIT:-120}"
progress="$report.progress"

# The innermost calls of the app's main thread (the first in the call graph), from one second of
# `sample`. awk reads to the end: stopping early would fail the pipe under pipefail (#1023).
main_thread() {
    local out
    out="$(sample "$1" 1 2>/dev/null)" || return 0
    printf '%s\n' "$out" | awk '/^Call graph:/ {on = 1; next} on && /^    [0-9]+ Thread_/ {n++} on && n == 1' \
        | sed -n 's/^[ +!:|]*[0-9][0-9]* //p' | sed 's/  (in .*//' | tail -n 6 | sed 's/^/    /' || true
}

step="" since=0
while [ ! -f "$report" ]; do
    current="$(cat "$progress" 2>/dev/null || true)"
    [ "$current" = "$step" ] || since=0
    step="$current"
    [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null && break
    if [ -z "$step" ] && [ "$since" -ge "$launch_limit" ]; then
        echo "latency: the app showed no window in $launch_limit s (the probe never started), stopping" >&2
        if [ -n "$pid" ]; then
            echo "  its main thread is in:" >&2
            main_thread "$pid" >&2
        fi
        exit 1
    fi
    if [ "$since" -ge "$limit" ]; then
        echo "latency: ${step:-the launch} took over $limit s, stopping" >&2
        exit 1
    fi
    sleep 1
    since=$((since + 1))
done
[ -f "$report" ] || { echo "latency: the app quit during ${step:-the launch} and wrote no report" >&2; exit 1; }
