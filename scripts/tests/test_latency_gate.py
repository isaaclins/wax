"""
Tests for the verdicts of scripts/latency_gate.py, which scripts/latency-test.sh and the CI job
"Interaction latency (Release)" run on the app's latency report (#656).

The times are real: the CI runner's run of the job on PR #684, my Mac mini's run of the same probe,
and the play/pause times my work Mac logged before #645 was fixed.

Run from the repository root:  python3 -m unittest discover -s scripts/tests
"""
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import latency_gate  # noqa: E402


def m(id, times, timed_out=0):
    return {"id": id, "title": id, "milliseconds": times, "timedOut": timed_out}


def report(*measurements):
    return {"appVersion": "0.8.67", "configuration": "Release", "frameMilliseconds": 16.7,
            "setupFailure": None, "measurements": list(measurements)}


BASELINE = {
    "known": {
        "palette.open": {"issue": 671, "measuredMs": 88},
        "playback.next": {"issue": 687, "measuredMs": None},
        "menu.pinAfterClick": {"issue": 1289, "measuredMs": 49, "failsAboveMs": 65},
    },
    "ci": {"playback.toggle.key": 83, "palette.open": 291, "queue.toggle": 279, "playback.next": None,
           "list.firstClick": 51},
}

# The CI runner's times on PR #684.
CI_TOGGLE = m("playback.toggle.key", [104, 72, 90, 60, 64, 75, 72, 75])
CI_PALETTE = m("palette.open", [376, 240, 203, 220, 183, 179, 196, 178])
CI_QUEUE = m("queue.toggle", [513, 166, 358, 269, 289, 213, 321, 172])


def verdict(mode, *measurements):
    _, failed, fixed = latency_gate.judge(report(*measurements), BASELINE, mode)
    return failed, fixed


class CIGateTests(unittest.TestCase):
    def test_the_ci_runners_own_times_pass(self):
        self.assertEqual(verdict("ci", CI_TOGGLE, CI_PALETTE, CI_QUEUE), ([], []))

    def test_play_pause_as_slow_as_before_645_fails(self):
        # 50-610 ms per press on a Mac; on the macOS 26 runner of the time, 2-4 times that.
        failed, _ = verdict("ci", m("playback.toggle.key", [180, 1830, 420, 290, 210, 260, 690]))
        self.assertEqual(len(failed), 1)
        self.assertIn("every other one, over twice", failed[0])

    def test_a_runner_that_is_busy_for_a_few_tries_passes(self):
        # The first click in a long playlist on main, 2026-12-26, in the order they were made: the
        # median (115 ms) was over twice its 51 ms, and the clicks after it were as fast as ever.
        self.assertEqual(verdict("ci", m("list.firstClick", [94, 110, 169, 173, 142, 120, 85, 63])), ([], []))

    def test_one_lucky_try_does_not_hide_a_slowdown(self):
        failed, _ = verdict("ci", m("list.firstClick", [50, 110, 108, 115, 109, 112, 107, 111]))
        self.assertEqual(len(failed), 1)

    def test_one_press_that_never_shows_is_forgiven_but_not_two(self):
        self.assertEqual(verdict("ci", m("playback.toggle.key", [72, 90, 60, 64, 75, 72, 75], 1))[0], [])
        failed, _ = verdict("ci", m("playback.toggle.key", [72, 90, 60, 64, 75, 72], 2))
        self.assertIn("2 of 8 tries never showed", failed[0])

    def test_showing_once_in_eight_fails(self):
        failed, _ = verdict("ci", m("playback.toggle.key", [70], 7))
        self.assertIn("7 of 8 tries never showed", failed[0])

    def test_one_made_only_once_that_never_shows_fails(self):
        failed, _ = verdict("ci", m("playback.toggle.key", [], 1))
        self.assertIn("1 of 1 tries never showed", failed[0])

    def test_a_toggle_that_got_slow_only_one_way_fails(self):
        # The queue on the runner in 0.8.262, opening (~400 ms) and closing (~70 ms) in turn, passes
        # at its 279 ms; the same with an opening twice as slow doesn't.
        times = [450, 81, 407, 72, 366, 68, 363, 47]
        self.assertEqual(verdict("ci", m("queue.toggle", times))[0], [])
        slower = [t * 2 if i % 2 == 0 else t for i, t in enumerate(times)]
        self.assertEqual(len(verdict("ci", m("queue.toggle", slower))[0]), 1)

    def test_a_few_slow_tries_among_fast_ones_are_the_mac_runs_to_catch(self):
        # On the runner they can't be told from a busy moment; on a Mac two of them fail.
        self.assertEqual(verdict("ci", m("queue.toggle", [190, 200, 210, 220, 230, 2500, 2600, 2700]))[0], [])
        self.assertEqual(verdict("mac", m("queue.toggle", [30, 31, 32, 33, 34, 35, 2600, 2700]))[0], ["queue.toggle"])

    def test_an_interaction_without_a_ci_time_fails_until_it_has_one(self):
        failed, _ = verdict("ci", m("settings.open", [300] * 8))
        self.assertIn("not in the ci list yet", failed[0])

    def test_one_that_never_showed_on_the_runner_is_only_reported(self):
        self.assertEqual(verdict("ci", m("playback.next", [], 8)), ([], []))

    def test_once_it_shows_on_the_runner_the_gate_asks_for_its_time(self):
        failed, fixed = verdict("ci", m("playback.next", [40, 42, 41, 39, 40, 43, 41, 40]))
        self.assertEqual(failed, [])
        self.assertEqual(fixed, ["playback.next (shows here now: start its ci time at 40, set it again after five runs)"])


class MacGateTests(unittest.TestCase):
    def test_an_unlisted_interaction_over_50_ms_fails(self):
        failed, _ = verdict("mac", m("queue.toggle", [87, 90, 100, 85, 88, 86, 87, 89]))
        self.assertEqual(failed, ["queue.toggle"])

    def test_a_listed_one_passes_until_it_doubles_or_stops_showing(self):
        self.assertEqual(verdict("mac", m("palette.open", [96, 99, 95, 97, 94, 96, 98, 99]))[0], [])
        self.assertEqual(len(verdict("mac", m("palette.open", [190, 200, 180, 185, 190, 195, 200, 210]))[0]), 1)
        self.assertEqual(len(verdict("mac", m("palette.open", [], 8))[0]), 1)

    def test_one_listed_for_a_busy_mac_fails_past_its_own_ceiling(self):
        # ⌥⌘P after a click, listed at 49 ms because a busy Mac takes it over 50 now and then
        # (#1271): 61 ms with a look of my own passes; 80 ms, still under twice 49, fails.
        self.assertEqual(verdict("mac", m("menu.pinAfterClick", [40, 43, 47, 45, 61, 42, 44, 61]))[0], [])
        self.assertEqual(verdict("mac", m("menu.pinAfterClick", [78, 80, 79, 81, 80, 82, 79, 80]))[0],
                         ["menu.pinAfterClick (listed at 49 ms, over 65 for #1289)"])

    def test_play_pause_is_held_to_50_ms_once_off_the_list(self):
        # My Mac mini's run: within 50 ms, one try at 50.
        self.assertEqual(verdict("mac", m("playback.toggle.key", [43, 38, 42, 40, 50, 40, 43, 41])), ([], []))
        # The same at 75 ms fails; while it was listed at 40 ms it would have passed up to 80.
        self.assertEqual(verdict("mac", m("playback.toggle.key", [75, 74, 76, 75, 73, 77, 75, 74]))[0],
                         ["playback.toggle.key"])

    def test_a_letter_in_the_palette_is_held_to_50_ms_off_the_real_list(self):
        # The wait for the display's tick counts, and a run on my Mac mini fits it in (#1359).
        with open(os.path.join(os.path.dirname(__file__), "..", "latency-baseline.json")) as file:
            real = json.load(file)

        def failed(times):
            return latency_gate.judge(report(m("palette.type", times)), real, "mac")[1]

        self.assertEqual(failed([44.3, 42.7, 45.1, 37.6, 29.9, 42.7, 39.1, 42.3]), [])
        # 10 ms of work more on every letter; listed, it would have passed up to 65.
        self.assertEqual(failed([54.3, 52.7, 55.1, 47.6, 39.9, 52.7, 49.1, 52.3]), ["palette.type"])

    def test_a_listed_one_well_under_50_ms_is_called_fixed(self):
        failed, fixed = verdict("mac", m("palette.open", [30, 31, 29, 32, 30, 31, 30, 33]))
        self.assertEqual((failed, fixed), ([], ["palette.open (#671)"]))

    def test_one_listed_for_a_busy_mac_is_not_called_fixed_by_a_quick_run(self):
        # ⌥⌘P after a click was listed at 49 ms while within 50 (#1271): a run at 36-40 is how it
        # looks on a quiet Mac, not its fix, so the gate doesn't tell the reader to drop it.
        self.assertEqual(verdict("mac", m("menu.pinAfterClick", [36, 37, 38, 36, 40, 37, 36, 38])), ([], []))

    def test_the_median_matches_the_apps_report_for_an_even_count(self):
        self.assertEqual(latency_gate.median([10, 40, 20, 30]), 25)

    def test_a_broken_setup_fails(self):
        r = report()
        r["setupFailure"] = "the library never loaded"
        lines, failed, _ = latency_gate.judge(r, BASELINE, "mac")
        self.assertTrue(failed)
        self.assertIn("setup failed: the library never loaded", lines)



class KeyWindowTests(unittest.TestCase):
    """The full run on #1185 (a PR that only changed sidebar tile shapes): the scrubber and three
    Settings clicks never showed in 8 of 8 tries, each with "key window none", because a test run's
    window on the same Mac had taken the keyboard. That is a setup failure, not a slow app (#1195)."""

    LOST = ("the app had no key window in 8 tries: another app kept the keyboard (key window none, "
            "window 1320×860, page library, app active false, focus none)")

    def test_tries_without_a_key_window_fail_as_setup_not_as_slow(self):
        for mode in ("mac", "ci"):
            scrub = dict(m("player.scrub", []), setupProblem=self.LOST)
            lines, failed, _ = latency_gate.judge(report(m("queue.toggle", [30] * 8), scrub), BASELINE, mode)
            self.assertEqual(failed, [f"player.scrub (setup failed: {self.LOST})"], mode)
            row = next(line for line in lines if "player.scrub" in line and not line.startswith("1 "))
            self.assertTrue(row.startswith("SETUP player.scrub"), row)
            self.assertNotIn("SLOW", "\n".join(lines))
            self.assertNotIn("never showed", "\n".join(lines))
            self.assertIn("another app on the same desktop had the keyboard or the pointer", "\n".join(lines))

    def test_a_window_that_stayed_too_small_is_a_setup_failure_that_says_so(self):
        small = "the window was 900×450 instead of 1320×860"
        for mode in ("mac", "ci"):
            scrub = dict(m("player.scrub", []), setupProblem=small)
            lines, failed, _ = latency_gate.judge(report(m("queue.toggle", [30] * 8), scrub), BASELINE, mode)
            self.assertEqual(failed, [f"player.scrub (setup failed: {small})"], mode)
            self.assertNotIn("SLOW", "\n".join(lines))
            self.assertIn("or the window stayed too small", "\n".join(lines))

    def test_a_step_with_a_follow_up_fails_as_setup_on_both_lines(self):
        # A step with no time on the runner yet is null in the ci list: an empty one there used to raise.
        with open(os.path.join(os.path.dirname(__file__), "..", "latency-baseline.json")) as file:
            real = json.load(file)
        real["ci"]["lyrics.toggle.frames"] = None
        toggle = dict(m("lyrics.toggle", []), setupProblem=self.LOST)
        frames = dict(m("lyrics.toggle.frames", []), budgetMilliseconds=16.7, setupProblem=self.LOST)
        for mode in ("mac", "ci"):
            lines, failed, fixed = latency_gate.judge(report(toggle, frames), real, mode)
            self.assertEqual(
                failed,
                [f"lyrics.toggle (setup failed: {self.LOST})", f"lyrics.toggle.frames (setup failed: {self.LOST})"],
                mode,
            )
            self.assertEqual(fixed, [], mode)
            self.assertNotIn("SLOW", "\n".join(lines))

    def test_redone_tries_are_judged_on_the_tries_that_had_the_keyboard(self):
        toggle = dict(CI_TOGGLE, triesRedone=3)
        lines, failed, _ = latency_gate.judge(report(toggle), BASELINE, "ci")
        self.assertEqual(failed, [])
        self.assertIn("3 tries redone: another app was in the way or the window too small", "\n".join(lines))


class LongListTests(unittest.TestCase):
    """CI holds the long-list interactions of LongListScrollCostTests through the probe's `list.*`
    steps (#749), checked here against the real baseline file. The slow times are #683's "before"
    on my Mac mini, in an optimized build of the test."""

    with open(os.path.join(os.path.dirname(__file__), "..", "latency-baseline.json")) as file:
        REAL = json.load(file)
    LONG_LIST = ["list.scroll", "list.flick", "list.firstClick", "list.click", "list.shiftClick",
                 "list.shiftDown", "list.down", "list.clickAfterRange", "list.selectAll", "menu.song"]

    def judge(self, mode, *measurements):
        return latency_gate.judge(report(*measurements), self.REAL, mode)[1]

    def test_every_long_list_interaction_has_a_time_on_the_runner(self):
        for id in self.LONG_LIST:
            self.assertIsInstance(self.REAL["ci"].get(id), (int, float), id)

    def test_a_click_as_slow_as_before_683_fails_on_the_runner(self):
        # Clicking another song went from 48.2 to 21.5 ms with #683; the same step back, on the
        # runner's own time.
        slow = self.REAL["ci"]["list.click"] * 48.2 / 21.5
        failed = self.judge("ci", m("list.click", [slow] * 8))
        self.assertEqual(len(failed), 1)
        self.assertIn("every other one, over twice", failed[0])

    def test_a_click_over_50_ms_fails_on_a_mac(self):
        # 55.3 ms: the test's click on one song after a range, before #683.
        self.assertEqual(self.judge("mac", m("list.click", [55.3] * 8)), ["list.click"])

    def test_a_click_after_a_range_twice_as_slow_as_listed_fails_on_a_mac(self):
        # Listed with #837 at 49 ms; at twice that it's a new slowdown, not #837.
        failed = self.judge("mac", m("list.clickAfterRange", [150] * 8))
        self.assertEqual(failed, ["list.clickAfterRange (listed at 49 ms for #837)"])

    def test_select_all_and_shift_click_over_50_ms_fail_on_a_mac(self):
        # Off the known list since #1405: 63 and 57 ms, as they were on a busy Mac before it.
        # ⌘A that never shows within the probe's 3 s, as #694 found it (7.7 s), fails too.
        for id, slow in [("list.selectAll", [63] * 8), ("list.shiftClick", [57] * 8), ("list.selectAll", [])]:
            self.assertEqual(self.judge("mac", m(id, slow, 0 if slow else 8)), [id])


class FadeFrameTests(unittest.TestCase):
    """The slowest frame of the lyrics' fade after ⌥⌘L is held to one display refresh, not 50 ms
    (#752), checked here against the real baseline file. The times are my Mac mini's Release runs
    on 2026-12-03 at 60 Hz."""

    with open(os.path.join(os.path.dirname(__file__), "..", "latency-baseline.json")) as file:
        REAL = json.load(file)

    def frames(self, times):
        measurement = m("lyrics.toggle.frames", times)
        measurement["budgetMilliseconds"] = 16.7
        return measurement

    def judge(self, mode, measurement):
        return latency_gate.judge(report(measurement), self.REAL, mode)[1:]

    # A run at a load average of 8-14 before #933: checked 18.3 ms, over one refresh though far
    # under 50.
    BUSY = [12.5, 12.9, 17.0, 17.4, 17.4, 17.6, 18.3, 29.9]

    def test_a_frame_over_one_refresh_fails(self):
        self.assertEqual(self.judge("mac", self.frames(self.BUSY))[0],
                         ["lyrics.toggle.frames (over its 16.7 ms)"])

    # Counted per display refresh (#937), the fade was over one refresh again: a run on
    # 2026-12-07 at a load average of 5-8, checked 26.1 ms.
    PER_REFRESH = [15.0, 15.3, 15.5, 15.5, 15.6, 16.0, 26.1, 31.0]

    def test_the_fade_per_refresh_from_before_987_fails(self):
        self.assertEqual(self.judge("mac", self.frames(self.PER_REFRESH))[0],
                         ["lyrics.toggle.frames (over its 16.7 ms)"])

    def test_the_fade_since_987_passes(self):
        # A run on 2026-12-08 at a load average of 22, checked 10.9 ms. The slowest try is the
        # first open, where the song's lyrics are laid out for the first time.
        after = [36.1, 5.4, 10.6, 4.3, 10.7, 4.3, 10.9, 6.5]
        self.assertEqual(self.judge("mac", self.frames(after)), ([], []))

    def test_the_fade_since_933_passes(self):
        # A run on 2026-12-07 at a load average of 5: checked 12.8 ms. The slowest try is the
        # first open, where the song's lyrics are laid out for the first time. Those were run loop
        # passes, before #937 counted them per refresh.
        after = [25.5, 7.6, 8.4, 8.0, 12.8, 7.4, 7.7, 7.0]
        self.assertEqual(self.judge("mac", self.frames(after)), ([], []))

class LaunchTests(unittest.TestCase):
    """The launch's times are reported, never judged (#1236)."""

    def test_the_launch_is_printed_and_judges_nothing(self):
        r = report(m("playback.toggle.key", [31, 32, 30, 33, 31, 32, 30, 31]))
        r["launch"] = {"firstWindowMilliseconds": 412.3, "libraryMilliseconds": 980.4}
        lines, failed, _ = latency_gate.judge(r, BASELINE, "mac")
        self.assertIn("launch: first window 412.3 ms, library 980.4 ms after the process started", lines)
        self.assertEqual(failed, [])

    def test_a_library_that_never_showed_says_so(self):
        r = report(m("playback.toggle.key", [31, 32, 30, 33, 31, 32, 30, 31]))
        r["launch"] = {"firstWindowMilliseconds": 412.3, "libraryMilliseconds": None}
        lines, _, _ = latency_gate.judge(r, BASELINE, "mac")
        self.assertIn("launch: first window 412.3 ms, library never after the process started", lines)

    def test_a_report_from_before_1236_has_no_launch_line(self):
        lines, _, _ = latency_gate.judge(report(m("playback.toggle.key", [31, 32, 30])), BASELINE, "mac")
        self.assertFalse(any(line.startswith("launch:") for line in lines))


if __name__ == "__main__":
    unittest.main()
