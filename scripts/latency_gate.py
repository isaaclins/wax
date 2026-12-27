#!/usr/bin/env python3
"""
Decides whether a latency report passes (#656). scripts/latency-test.sh runs it on the report the
app wrote; the rules are in docs/latency.md.

    python3 scripts/latency_gate.py <report.json> <latency-baseline.json> mac|ci

mac: anything over 50 ms that isn't listed under `known` fails, and so does a listed one that got
     more than twice as slow as when it was listed (or past its own `failsAboveMs`), or stopped
     showing.
ci:  GitHub's runner is mostly a little slower than a Mac, up to 3 times for a few interactions, and
     swings more, so each interaction is held to its own time there (`ci`): it fails when all its
     odd or all its even tries take more than twice that, or when more than one try never showed.
     Slower code slows every try, or every other one where the tries alternate (open, close, open);
     a runner that is busy for a few seconds slows only the tries it falls on. Slow tries in no
     such pattern are left to the Mac run.
"""
import json
import math
import sys

BUDGET = 50.0
# A listed one is only "fixed" with some room under the budget, so one slow try can't fail the next
# run (#678).
FIXED_BELOW = 40.0


def median(times):
    """Same as InteractionLatency.Measurement.median: of the tries that showed."""
    times = sorted(times)
    mid = len(times) // 2
    if not times:
        return None
    return times[mid] if len(times) % 2 else (times[mid - 1] + times[mid]) / 2


def checked(times, timed_out):
    """Same as InteractionLatency.Measurement.gated: the worst try is dropped (one that never showed
    counts as the worst) and the next one is checked."""
    tries = sorted(times) + [math.inf] * timed_out
    if not tries:
        return None
    return tries[-2] if len(tries) >= 3 else tries[-1]


def unhindered(times):
    """What the code takes when the machine lets it: the fastest of the odd and of the even tries,
    in the order they were made, and the slower of those two. A toggle opens on the one and closes
    on the other, so a slow opening doesn't hide behind a fast closing."""
    return max(min(times[first::2]) for first in (0, 1) if times[first::2])


def judge(report, baseline, mode):
    """Returns (lines to print, what failed, listed ones now within the budget)."""
    known, ci = baseline["known"], baseline["ci"]
    lines = [
        f"Wax {report['appVersion']} ({report['configuration']}), "
        f"one frame = {report['frameMilliseconds']:.1f} ms, included"
    ]
    # How long the launch took (#1236): reported, not held to a budget.
    launch = report.get("launch")
    if launch:
        shown = lambda v: "never" if v is None else f"{v:.1f} ms"
        lines.append(f"launch: first window {shown(launch.get('firstWindowMilliseconds'))}, "
                     f"library {shown(launch.get('libraryMilliseconds'))} after the process started")
    if report.get("setupFailure"):
        return lines + ["setup failed: " + report["setupFailure"]], ["setup"], []
    if not report["measurements"]:
        return lines + ["nothing was measured"], ["nothing measured"], []

    fmt = lambda v: "     -" if v is None else ("never " if math.isinf(v) else f"{v:6.1f}")
    failed, fixed = [], []
    for m in report["measurements"]:
        # Another app had the keyboard, a menu or a drag of it was in the way, or the window stayed
        # too small (#1450): that says nothing about how fast this one is (#1195).
        if m.get("setupProblem"):
            failed.append(f"{m['id']} (setup failed: {m['setupProblem']})")
            lines.append(f"{'SETUP':<5} {m['id']:<22} setup failed: {m['setupProblem']}  {m['title']}")
            continue
        mid = median(m["milliseconds"])
        chk = checked(m["milliseconds"], m["timedOut"])
        # The work of a follow-up frame is held to one display refresh (#752).
        budget = m.get("budgetMilliseconds") or BUDGET
        ok = chk is not None and chk <= budget
        own_budget = f" (over its {budget:.1f} ms)" if budget != BUDGET else ""
        entry = known.get(m["id"], {})
        issue = entry.get("issue")
        if mode == "ci":
            ref = ci.get(m["id"], "missing")
            if ref == "missing":
                why = "not in the ci list yet: start with its median here, set it again after five runs (docs/latency.md)"
            elif ref is None:
                why = None
                if m["timedOut"] == 0:
                    fixed.append(f"{m['id']} (shows here now: start its ci time at {mid:.0f}, set it again after five runs)")
            elif m["timedOut"] > 1 or not m["milliseconds"]:
                why = f"{m['timedOut']} of {m['timedOut'] + len(m['milliseconds'])} tries never showed"
            elif unhindered(m["milliseconds"]) > 2 * ref:
                why = f"every try, or every other one, over twice its {ref:.0f} ms here"
            else:
                why = None
            note = "never showed here before" if ref is None else (why or f"was {ref:.0f} ms here")
            verdict = "SLOW" if why else "ok  "
            if why:
                failed.append(f"{m['id']} ({why})")
        else:
            was = entry.get("measuredMs")
            # One listed while still within 50 ms, only because a busy Mac takes it over now and
            # then, gets a ceiling of its own: twice 49 ms would let a real slowdown through (#1271).
            ceiling = entry.get("failsAboveMs") or (2 * was if was is not None else None)
            regressed = issue is not None and ceiling is not None and chk is not None and chk > ceiling
            bad = not ok and (issue is None or regressed)
            verdict = "ok  " if ok else ("SLOW" if bad else f"#{issue}")
            note = None
            if bad:
                over = f", over {ceiling:.0f}" if entry.get("failsAboveMs") else ""
                failed.append(m["id"] + (f" (listed at {was:.0f} ms{over} for #{issue})" if issue else own_budget))
            # The same room under a follow-up frame's own budget: 40 of 50 ms, 13.3 of 16.7. One
            # listed for a busy Mac was within 50 ms when listed, so a quick run at 40 says
            # nothing about its fix (#1271): it leaves the list when its issue cuts its work.
            if issue and not entry.get("failsAboveMs") and chk is not None and chk <= FIXED_BELOW * budget / BUDGET:
                fixed.append(f"{m['id']} (#{issue})")
        problems = sorted(set(m.get("problems", [])))
        never = f"  ({m['timedOut']} never showed: {'; '.join(problems)})" if m["timedOut"] else ""
        if m.get("triesRedone"):
            n = m["triesRedone"]
            never += f"  ({n} {'try' if n == 1 else 'tries'} redone: another app was in the way or the window too small)"
        lines.append(
            f"{verdict:<5} {m['id']:<22} median {fmt(mid)} ms  checked {fmt(chk)} ms  {m['title']}"
            + (f"  [{note}]" if note else "")
            + never
        )

    if fixed:
        hint = "update scripts/latency-baseline.json" if mode == "ci" else (
            f"now under {FIXED_BELOW:.0f} ms (or 80 % of their own budget), remove from scripts/latency-baseline.json")
        lines += ["", f"{hint}: {', '.join(fixed)}"]
    setup = [f for f in failed if "(setup failed:" in f]
    slow = [f for f in failed if f not in setup]
    if setup:
        lines += ["", f"{len(setup)} check(s) couldn't run: another app on the same desktop had the "
                  "keyboard or the pointer, or the window stayed too small. That says nothing about speed"]
    if slow:
        what = "got slower than before on this runner" if mode == "ci" else f"over {BUDGET:.0f} ms or their own budget"
        lines += ["", f"{len(slow)} interaction(s) {what}: {', '.join(slow)}"]
    elif setup:
        lines += ["", "no interaction measured was slow"]
    elif mode == "ci":
        lines += ["", "nothing got slower on this runner; the 50 ms check is scripts/latency-test.sh on a Mac"]
    else:
        lines += ["", f"every interaction within {BUDGET:.0f} ms, apart from the known ones in scripts/latency-baseline.json"]
    return lines, failed, fixed


def main(argv):
    report_path, baseline_path, mode = argv[1:4]
    with open(report_path) as f:
        report = json.load(f)
    with open(baseline_path) as f:
        baseline = json.load(f)
    lines, failed, _ = judge(report, baseline, mode)
    print("\n".join(lines))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
