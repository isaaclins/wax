#!/usr/bin/env bash
# Waits for the latency probe's report (#680), as scripts/latency-test.sh runs it:
#
#   scripts/latency-wait.sh <report.json> <app pid>
#   LATENCY_APP=<app executable path> scripts/latency-wait.sh <report.json> ""
#
# With an empty pid and LATENCY_APP, the app's process is looked up while waiting: on a busy Mac
# `open` can return before it's there (#1229), and a short run can be over before it's looked for.
# The path comes from the environment, not an argument: `pgrep -f` matches command lines, and on
# Linux it would find this script (an ancestor of pgrep) by its own arguments.
#
# The app writes the id of each step it starts into <report.json>.progress. There's no limit for
# the whole run, which grows with every step added: it waits as long as each step starts within
# LATENCY_STEP_LIMIT seconds (default 300) of the last one, launching and loading the library
# counting as the first. Before the first step the app writes the launch stage it waits on (the
# window, the library, the player: InteractionLatency.LaunchStage), each starting the limit over;
# no line yet means the app hasn't started (#1229). A step is 8 tries of at most a 10 s setup, a
# 3 s timeout and a few seconds of putting the app back, about 3 minutes at worst. Fails with the
# step that got stuck, or when the app quit without a report. On CI the job's own timeout-minutes still caps the run.
set -euo pipefail

report="${1:?report path}"
pid="${2:-}"
pattern="${LATENCY_APP:-}"
limit="${LATENCY_STEP_LIMIT:-300}"
progress="$report.progress"

# Nothing written yet: the process hasn't reached the app's first line. A macOS permission prompt
# held it there (#1229), so the line says to look for one.
launch="the launch (waiting for the app to start; is a macOS permission prompt open?)"
step="" since=0
while [ ! -f "$report" ]; do
    current="$(cat "$progress" 2>/dev/null || true)"
    [ "$current" = "$step" ] || since=0
    step="$current"
    if [ -z "$pid" ] && [ -n "$pattern" ]; then pid="$(pgrep -f "$pattern" | sed -n 1p || true)"; fi
    [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null && break
    if [ "$since" -ge "$limit" ]; then
        echo "latency: ${step:-$launch} took over $limit s, stopping" >&2
        exit 1
    fi
    sleep 1
    since=$((since + 1))
done
[ -f "$report" ] || { echo "latency: the app quit during ${step:-$launch} and wrote no report" >&2; exit 1; }
