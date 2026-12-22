#!/usr/bin/env bash
# Waits for the latency probe's report (#680), as scripts/latency-test.sh runs it:
#
#   scripts/latency-wait.sh <report.json> <app pid>
#
# Before every try the app writes the id of the step it is on into <report.json>.progress (with
# the lines below), and while it launches what it still waits for ("the launch (waiting for:
# window, player)"). There's no limit for the whole run, which grows with every step added: it waits as long as each step starts within
# LATENCY_STEP_LIMIT seconds (default 300) of the last one, the launch counting as the first. A
# step is 8 tries of at most a 10 s setup, a 3 s timeout and a few seconds of putting the app back,
# about 3 minutes at worst. Fails with the step that got stuck, or when the app quit without a report.
# On CI the job's own timeout-minutes still caps the run.
#
# The app is launched before its pid is looked up, so an empty <app pid> means it already quit
# (#1251). It used to switch the check for a gone app off, and the wait sat out its limits.
#
# Steps that keep starting are no progress by themselves: once steps run, the app also writes how
# many tries got through (their result showed) and what last kept one from it. With no try through
# for LATENCY_STEP_LIMIT seconds the run fails too, with the step it is on and that problem. Steps
# whose 8 tries all failed, each just under the step limit, ran on silently for half an hour (#1305).
#
# The probe writes its first line as soon as the app shows its window. With nothing written after
# LATENCY_LAUNCH_LIMIT seconds (default 120) the app is stuck before that, at launch (#1230: a
# macOS prompt held a file write there): it fails then, with where the app's main thread is.
#
# The limits are wall-clock seconds, not turns of the loop: on a loaded Mac a turn takes longer than
# its 1 s sleep. Stopped from outside (a run's own time limit), it says where the run was.
set -euo pipefail

report="${1:?report path}"
pid="${2?app pid (empty when the app is already gone)}"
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

alive() { [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; }

# Where the run is, for every way this ends without a report.
where() {
    local line="${step:-the launch} ($((SECONDS - step_at)) s on it"
    [ -z "$through" ] || line+=", $((SECONDS - through_at)) s since a try last got through"
    printf '%s)' "$line"
}
problem() {
    [ -z "$last_problem" ] || echo "  last problem: $last_problem" >&2
}
stuck() {
    echo "latency: $1, stopping" >&2
    problem
    if alive; then
        echo "  the app's main thread is in:" >&2
        main_thread "$pid" >&2
    fi
    exit 1
}

step="" step_at=$SECONDS through="" through_at=$SECONDS last_problem=""
stopped() {
    echo "latency: stopped from outside during $(where)" >&2
    problem
    exit "$1"
}
trap 'stopped 143' TERM
trap 'stopped 130' INT
trap 'stopped 129' HUP
while [ ! -f "$report" ]; do
    content="$(cat "$progress" 2>/dev/null || true)"
    current="${content%%$'\n'*}"
    tries="$(printf '%s\n' "$content" | sed -n 's/^tries through: //p')"
    last_problem="$(printf '%s\n' "$content" | sed -n 's/^last problem: //p')"
    [ "$current" = "$step" ] || step_at=$SECONDS
    step="$current"
    [ "$tries" = "$through" ] || { through="$tries"; through_at=$SECONDS; }
    alive || break
    if [ -z "$step" ] && [ $((SECONDS - step_at)) -ge "$launch_limit" ]; then
        echo "latency: the app showed no window in $launch_limit s (the probe never started), stopping" >&2
        echo "  its main thread is in:" >&2
        main_thread "$pid" >&2
        exit 1
    fi
    [ $((SECONDS - step_at)) -lt "$limit" ] || stuck "${step:-the launch} took over $limit s"
    if [ -n "$through" ] && [ $((SECONDS - through_at)) -ge "$limit" ]; then
        stuck "no try got through in $limit s, now on $step"
    fi
    sleep 1
done
[ -f "$report" ] || { echo "latency: the app quit during $(where) and wrote no report" >&2; problem; exit 1; }
