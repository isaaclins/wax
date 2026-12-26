"""scripts/latency-wait.sh: how long scripts/latency-test.sh waits for the probe's report (#680)."""
import os
import signal
import shutil
import subprocess
import tempfile
import threading
import time
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
SCRIPT = SCRIPTS / "latency-wait.sh"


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

    def wait(self, limit, launch_limit=120):
        env = dict(os.environ, LATENCY_STEP_LIMIT=str(limit), LATENCY_LAUNCH_LIMIT=str(launch_limit))
        return subprocess.run(
            [str(SCRIPT), str(self.report), str(self.app.pid)], env=env, capture_output=True, text=True, timeout=60
        )

    def write_progress(self, text):
        # Whole, as the app writes it (atomically): the wait never reads half a file.
        part = self.progress.with_name(self.progress.name + ".part")
        part.write_text(text)
        os.replace(part, self.progress)

    def run_steps(self, steps, seconds_each, then_report=True):
        def app():
            for step in steps:
                self.write_progress(step)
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

    def test_an_app_that_quits_without_a_report_fails_at_once(self):
        self.progress.write_text("palette.pin")
        self.app.kill()
        self.app.wait()
        started = time.monotonic()
        result = self.wait(limit=30)
        self.assertEqual(result.returncode, 1)
        self.assertIn("quit during palette.pin", result.stderr)
        self.assertLess(time.monotonic() - started, 5)

    def test_an_app_gone_before_its_process_was_looked_up_fails_at_once(self):
        # #1251: the lookup in latency-test.sh found no process and handed the wait an empty pid,
        # which switched off its check for a gone app. The real latency-test.sh runs here, from a
        # copy, with a screenshot mode whose app has quit by the time its start returns.
        scripts = Path(self.dir.name) / "checkout" / "scripts"
        scripts.mkdir(parents=True)
        for name in ("latency-test.sh", "latency-wait.sh"):
            shutil.copy2(SCRIPTS / name, scripts / name)
        (scripts / "screenshots.sh").write_text("#!/bin/sh\nexit 0\n")
        (scripts / "screenshots.sh").chmod(0o755)
        env = dict(os.environ, TMPDIR=self.dir.name, WAX_LATENCY_LOCK=self.dir.name + "/lock",
                   LATENCY_STEP_LIMIT="20", LATENCY_LAUNCH_LIMIT="20")
        started = time.monotonic()
        result = subprocess.run(
            [str(scripts / "latency-test.sh")], env=env, capture_output=True, text=True, timeout=60
        )
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("the app quit during the launch", result.stderr)
        self.assertLess(time.monotonic() - started, 15)

    def test_an_app_gone_before_the_lookup_that_left_its_report_is_a_finished_run(self):
        self.report.write_text("{}")
        result = subprocess.run([str(SCRIPT), str(self.report), ""], capture_output=True, text=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stderr)

    @unittest.skipUnless(shutil.which("sample"), "needs macOS's sample")
    def test_an_app_stuck_before_its_window_fails_at_the_launch_limit_and_says_where(self):
        # #1230: a macOS prompt held the app's first file write at launch. Nothing was written to
        # the progress file and the run sat silent for the whole 300 s step limit. Here the app
        # (sleep) writes nothing: the launch limit ends it and names the main thread's calls.
        started = time.monotonic()
        result = self.wait(limit=30, launch_limit=2)
        self.assertEqual(result.returncode, 1)
        self.assertIn("showed no window in 2 s", result.stderr)
        self.assertIn("its main thread is in:", result.stderr)
        self.assertRegex(result.stderr, r"(?m)^    \S")
        self.assertLess(time.monotonic() - started, 20)

    def test_the_main_thread_of_a_long_sample_is_printed_without_failing_the_pipe(self):
        # A real app's sample runs to thousands of lines over many threads. Stopping to read after
        # the main thread broke the pipe, and the script ended with 141 instead of its message.
        tools = Path(self.dir.name) / "bin"
        tools.mkdir()
        graph = Path(self.dir.name) / "graph.txt"
        lines = ["Call graph:", "    792 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)"]
        lines += [f"    {'+ ' * (n + 1)}792 frame{n}  (in Wax) + 4  [0x1]" for n in range(8)]
        lines += ["    792 Thread_2"] + [f"      792 worker{n}  (in libsystem) + 8  [0x2]" for n in range(20000)]
        graph.write_text("\n".join(lines) + "\n")
        (tools / "sample").write_text(f'#!/bin/sh\ncat "{graph}"\n')
        (tools / "sample").chmod(0o755)
        env = dict(os.environ, PATH=f"{tools}:{os.environ['PATH']}", LATENCY_STEP_LIMIT="30", LATENCY_LAUNCH_LIMIT="1")
        result = subprocess.run(
            [str(SCRIPT), str(self.report), str(self.app.pid)], env=env, capture_output=True, text=True, timeout=60
        )
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("    frame7\n", result.stderr)
        self.assertNotIn("worker", result.stderr)

    def test_a_launch_that_waits_on_a_condition_is_named_with_it(self):
        # The probe writes what it waits for while it launches (#1230); a launch past the step
        # limit names it instead of a bare "the launch".
        thread = self.run_steps(["the launch (waiting for: window)"], 6, then_report=False)
        result = self.wait(limit=2, launch_limit=1)
        thread.join()
        self.assertEqual(result.returncode, 1)
        self.assertIn("the launch (waiting for: window) took over 2 s", result.stderr)

    def test_steps_that_keep_starting_while_no_try_gets_through_fail_at_the_step_limit(self):
        # #1305: the app stopped pressing anything at 07:48, yet steps kept starting, each under the
        # 300 s step limit, and the wait sat silent until the whole test run was killed at 40
        # minutes. Here a new step starts every 0.5 s for 60 s while the tries through stay at 40:
        # the wait has to stop it on its own while steps still come, not after the last one. Steps
        # far inside the 3 s limit keep a slow turn of the wait from ending it on the step limit.
        problem = "list.scroll: couldn't get ready (key window main, player not playing)"
        steps = [f"step.{n}\ntries through: 40\nlast problem: {problem}" for n in range(120)]
        steps.append("step.last\ntries through: 40")
        stop = threading.Event()

        def app():
            for step in steps:
                if stop.is_set():
                    return
                self.write_progress(step)
                time.sleep(0.5)

        thread = threading.Thread(target=app)
        thread.start()
        result = self.wait(limit=3)
        stop.set()
        thread.join()
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertRegex(result.stderr, r"no try got through in 3 s, now on step\.[0-9]+")
        self.assertIn("last problem: " + problem, result.stderr)

    def test_steps_whose_tries_keep_getting_through_run_past_the_limit(self):
        steps = [f"step.{n}\ntries through: {n * 8}" for n in range(6)]
        thread = self.run_steps(steps, 1.5)
        result = self.wait(limit=3)
        thread.join()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_a_slow_machine_does_not_stretch_the_limit(self):
        # Counting turns of the loop as seconds, a turn that takes 5 s made a 5 s limit 25 s.
        tools = Path(self.dir.name) / "bin"
        tools.mkdir()
        (tools / "sleep").write_text("#!/bin/sh\nexec /bin/sleep 5\n")
        (tools / "sleep").chmod(0o755)
        # Where the main thread is takes `sample` a second at rest and far longer on a loaded Mac:
        # only the wait's own clock is timed here.
        (tools / "sample").write_text("#!/bin/sh\nexit 0\n")
        (tools / "sample").chmod(0o755)
        self.progress.write_text("menu.song\ntries through: 3")
        env = dict(os.environ, PATH=f"{tools}:{os.environ['PATH']}", LATENCY_STEP_LIMIT="5")
        started = time.monotonic()
        result = subprocess.run(
            [str(SCRIPT), str(self.report), str(self.app.pid)], env=env, capture_output=True, text=True, timeout=60
        )
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("menu.song took over 5 s", result.stderr)
        self.assertLess(time.monotonic() - started, 18)

    def test_stopped_from_outside_it_says_where_the_run_was(self):
        # The test run's own time limit ended it with nothing after "measuring".
        self.progress.write_text("page.sidebarClick\ntries through: 12\nlast problem: page.sidebarClick: not shown after 3 s")
        env = dict(os.environ, LATENCY_STEP_LIMIT="60")
        wait = subprocess.Popen(
            [str(SCRIPT), str(self.report), str(self.app.pid)], env=env, stderr=subprocess.PIPE, text=True
        )
        # Its loop has begun (the trap is set before it) once it sleeps between looks.
        deadline = time.monotonic() + 30
        while subprocess.run(["pgrep", "-P", str(wait.pid), "sleep"], capture_output=True).returncode != 0:
            self.assertLess(time.monotonic(), deadline, "the wait never reached its loop")
            time.sleep(0.05)
        wait.send_signal(signal.SIGTERM)
        _, stderr = wait.communicate(timeout=10)
        self.assertNotEqual(wait.returncode, 0)
        self.assertRegex(stderr, r"stopped from outside during page\.sidebarClick \([0-9]+ s on it, [0-9]+ s since a try")
        self.assertIn("last problem: page.sidebarClick: not shown after 3 s", stderr)


if __name__ == "__main__":
    unittest.main()
