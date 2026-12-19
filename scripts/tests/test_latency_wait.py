"""scripts/latency-wait.sh: how long scripts/latency-test.sh waits for the probe's report (#680)."""
import os
import subprocess
import tempfile
import threading
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "latency-wait.sh"


class LatencyWaitTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.report = Path(self.dir.name) / "report.json"
        self.progress = Path(str(self.report) + ".progress")
        # Stands in for the app: alive until the test ends.
        self.app = subprocess.Popen(["sleep", "60"])

    def tearDown(self):
        self.app.kill()
        self.app.wait()
        self.dir.cleanup()

    def wait(self, limit, pid=None, pattern=None):
        env = dict(os.environ, LATENCY_STEP_LIMIT=str(limit))
        args = [str(SCRIPT), str(self.report), str(self.app.pid) if pid is None else pid]
        if pattern is not None:
            env["LATENCY_APP"] = pattern
        return subprocess.run(args, env=env, capture_output=True, text=True, timeout=60)

    def run_steps(self, steps, seconds_each, then_report=True):
        def app():
            for step in steps:
                self.progress.write_text(step)
                time.sleep(seconds_each)
            if then_report:
                self.report.write_text("{}")
        thread = threading.Thread(target=app)
        thread.start()
        return thread

    def test_a_run_longer_than_any_fixed_limit_gets_its_report_while_steps_keep_coming(self):
        # With a fixed 600 s, 30 steps of up to 25 s each ended in "the app wrote no report". Here
        # 6 steps of 1.5 s run 9 s against a 3 s limit per step.
        thread = self.run_steps([f"step.{n}" for n in range(6)], 1.5)
        result = self.wait(limit=3)
        thread.join()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_a_stuck_step_is_named(self):
        thread = self.run_steps(["menu.song"], 6, then_report=False)
        result = self.wait(limit=2)
        thread.join()
        self.assertEqual(result.returncode, 1)
        self.assertIn("menu.song took over 2 s", result.stderr)

    def test_a_launch_on_a_busy_mac_gets_through_while_its_stages_keep_coming(self):
        # #1229: on a Mac at load 37 the launch alone ran past the limit and the run stopped
        # before the first step. Each launch stage the app reports starts the limit over: four
        # stages of 1.5 s take 6 s, twice a 3 s limit, and the steps follow.
        stages = [f"the launch (waiting for {what})" for what in
                  ("the main window", "the library", "the player", "the window to come to the front")]
        thread = self.run_steps(stages + ["menu.firstShortcut"], 1.5)
        result = self.wait(limit=3)
        thread.join()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_a_stuck_launch_names_the_stage_it_waits_on(self):
        # #1229: "the launch took over 300 s" said nothing about what the app was waiting for.
        thread = self.run_steps(["the launch (waiting for the library)"], 6, then_report=False)
        result = self.wait(limit=2)
        thread.join()
        self.assertEqual(result.returncode, 1)
        self.assertIn("latency: the launch (waiting for the library) took over 2 s", result.stderr)

    def test_an_app_that_never_got_to_write_anything_is_still_starting(self):
        # #1229 for real: a macOS prompt held the process before the app's first line, so the app
        # never wrote a stage. The line says it's still starting and where to look.
        result = self.wait(limit=2)
        self.assertEqual(result.returncode, 1)
        self.assertIn(
            "the launch (waiting for the app to start; is a macOS permission prompt open?) took over 2 s",
            result.stderr)

    def test_a_short_run_that_is_over_before_its_process_is_looked_up_passes(self):
        # The app wrote its report and quit while the launch script was still placing the window:
        # no process to find any more, and the report is what counts.
        self.report.write_text("{}")
        result = self.wait(limit=2, pid="", pattern="no-such-process-for-1229")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_a_process_that_shows_up_late_is_found_and_its_quitting_noticed(self):
        # On a busy Mac `open` returned before the process was there. The wait finds it later and
        # still tells a quit app from a slow one.
        app = Path(self.dir.name) / f"latency-wait-1229-{os.getpid()}"
        app.write_text("#!/bin/sh\nsleep 3\n")
        app.chmod(0o755)
        def start_late():
            time.sleep(1)
            # Reaped as it ends: launched by `open`, the real app is never the script's child, so
            # it never lingers as a zombie that still answers kill -0.
            subprocess.run([str(app)])
        thread = threading.Thread(target=start_late)
        thread.start()
        self.progress.write_text("menu.song")
        started = time.monotonic()
        result = self.wait(limit=30, pid="", pattern=str(app))
        thread.join()
        self.assertEqual(result.returncode, 1)
        self.assertIn("quit during menu.song", result.stderr)
        self.assertLess(time.monotonic() - started, 15)

    def test_an_app_that_quits_without_a_report_fails_at_once(self):
        self.progress.write_text("palette.pin")
        self.app.kill()
        self.app.wait()
        started = time.monotonic()
        result = self.wait(limit=30)
        self.assertEqual(result.returncode, 1)
        self.assertIn("quit during palette.pin", result.stderr)
        self.assertLess(time.monotonic() - started, 5)


if __name__ == "__main__":
    unittest.main()
