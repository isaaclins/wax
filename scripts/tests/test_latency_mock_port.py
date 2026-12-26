"""scripts/latency-test.sh gives the screenshot-mode mock a port of its own (#1274).

The latency step of a test run stopped with "screenshots: port 43900 is taken" whenever screenshot
mode ran in another checkout on the same Mac: `scripts/screenshots.sh start` uses 43900 unless
SPOTIGLASS_MOCK_PORT is set, and refuses when that port answers. Unit tests and the coverage gate
had passed; the run failed for a reason unrelated to the change under test.

These tests run the real latency-test.sh and screenshots.sh from a copy of the checkout, with a
stand-in answering the mock's health check on 43900 the way another checkout's mock does. The
signing check, the first step after the port check, is replaced by a stub that records the port the
run was given and stops it there, so nothing is built or launched.
"""
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

REPO = Path(__file__).resolve().parents[2]
DEFAULT_MOCK_PORT = 43900


class Health(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'ok')

    def log_message(self, *args):
        pass


class LatencyMockPortTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        try:
            cls.other_checkout = ThreadingHTTPServer(('127.0.0.1', DEFAULT_MOCK_PORT), Health)
        except OSError:
            cls.other_checkout = None  # Something already answers there: the same case.
            return
        threading.Thread(target=cls.other_checkout.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        if cls.other_checkout:
            cls.other_checkout.shutdown()
            cls.other_checkout.server_close()

    def setUp(self):
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp, ignore_errors=True)
        self.checkout = tmp / 'checkout'
        for script in ('scripts/latency-test.sh', 'scripts/screenshots.sh'):
            (self.checkout / script).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(REPO / script, self.checkout / script)
        self.port_file = tmp / 'port'
        signing = self.checkout / 'scripts' / 'signing.sh'
        signing.write_text(f'#!/bin/sh\necho "$SPOTIGLASS_MOCK_PORT" >"{self.port_file}"\nexit 1\n')
        signing.chmod(0o755)
        home = tmp / 'home'
        home.mkdir()
        run_tmp = tmp / 'tmp'
        run_tmp.mkdir()
        self.env = dict(os.environ, HOME=str(home), TMPDIR=str(run_tmp),
                        WAX_LATENCY_LOCK=str(run_tmp / 'wax-latency.lock'))
        self.env.pop('SPOTIGLASS_MOCK_PORT', None)

    def run_latency_test(self, *args, **env):
        return subprocess.run([str(self.checkout / 'scripts' / 'latency-test.sh'), *args],
                              capture_output=True, text=True, env=dict(self.env, **env), timeout=60)

    @unittest.skipUnless(shutil.which('lockf'), "needs macOS's lockf")
    def test_a_second_timing_run_on_this_mac_stops_before_it_starts_anything(self):
        # Two at once take the keyboard from each other and lose checks. The other run is any checkout's.
        other = self.start_process('bash', '-c', 'exec 9>>"$0"; lockf -s -t 0 9 && echo up; exec sleep 60',
                                   self.env['WAX_LATENCY_LOCK'])
        self.assertEqual(other.stdout.readline(), 'up\n')
        result = self.run_latency_test()
        self.assertEqual(result.returncode, 75, result.stderr)
        self.assertIn('another timing run', result.stderr)
        self.assertFalse(self.port_file.exists())
        # With --ci it waits its turn instead of stopping.
        waiting = subprocess.Popen([str(self.checkout / 'scripts' / 'latency-test.sh'), '--ci'], env=self.env,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.addCleanup(waiting.wait)
        self.addCleanup(waiting.kill)
        with self.assertRaises(subprocess.TimeoutExpired):
            waiting.wait(timeout=2)
        self.assertFalse(self.port_file.exists())
        other.kill()
        waiting.wait(timeout=30)
        self.assertTrue(self.port_file.exists())

    def start_process(self, *command):
        process = subprocess.Popen(command, stdout=subprocess.PIPE, text=True)
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        return process

    def start_mock_of(self, checkout):
        """A process with the command line `screenshots.sh start` gives that checkout's mock."""
        mock = checkout / 'scripts' / 'screenshot-mode' / 'mock_spotify.py'
        mock.parent.mkdir(parents=True, exist_ok=True)
        mock.write_text('import time\nprint("up", flush=True)\ntime.sleep(60)\n')
        work = checkout / 'build' / 'screenshot-mode'
        work.mkdir(parents=True, exist_ok=True)
        process = self.start_process(sys.executable, str(mock), '--port', '1',
                                     '--cache', str(work.resolve() / 'library-cache.json'))
        self.assertEqual(process.stdout.readline(), 'up\n')
        return process

    def write_mock_pid(self, pid):
        work = self.checkout / 'build' / 'screenshot-mode'
        work.mkdir(parents=True, exist_ok=True)
        (work / 'mock.pid').write_text(f'{pid}\n')
        return work / 'mock.pid'

    def stop_screenshot_mode(self):
        result = subprocess.run([str(self.checkout / 'scripts' / 'screenshots.sh'), 'stop'],
                                capture_output=True, text=True, env=self.env, timeout=60)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def assert_reached_the_build_on_its_own_port(self, result):
        output = result.stdout + result.stderr
        self.assertNotIn('is taken', output)
        self.assertTrue(self.port_file.exists(), f'it stopped before the build:\n{output}')
        port = int(self.port_file.read_text())
        self.assertNotEqual(port, DEFAULT_MOCK_PORT)
        self.assertGreater(port, 0)
        # Its cleanup left the other checkout's mock alone.
        with urllib.request.urlopen(f'http://127.0.0.1:{DEFAULT_MOCK_PORT}/health', timeout=5) as reply:
            self.assertEqual(reply.status, 200)

    def test_another_checkouts_mock_on_the_default_port_does_not_stop_the_run(self):
        self.assert_reached_the_build_on_its_own_port(self.run_latency_test())

    def test_the_ci_run_gets_its_own_port_too(self):
        self.assert_reached_the_build_on_its_own_port(self.run_latency_test('--ci'))

    def test_a_port_that_is_given_is_used(self):
        with socket.socket() as probe:  # A free one, so screenshots.sh's port check lets it through.
            probe.bind(('127.0.0.1', 0))
            given = str(probe.getsockname()[1])
        result = self.run_latency_test(SPOTIGLASS_MOCK_PORT=given)
        self.assertTrue(self.port_file.exists(), f'it stopped before the build:\n{result.stdout}{result.stderr}')
        self.assertEqual(self.port_file.read_text().strip(), given)

    def test_a_screenshot_session_open_in_this_checkout_is_refused_and_left_running(self):
        session = self.start_mock_of(self.checkout)
        pid_file = self.write_mock_pid(session.pid)

        result = self.run_latency_test()

        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn('screenshot mode is running in this checkout', result.stderr)
        self.assertIsNone(session.poll(), "the run's cleanup stopped the session it found")
        self.assertTrue(pid_file.exists())
        self.assertFalse(self.port_file.exists())

    def test_this_checkouts_screenshot_app_running_without_its_mock_is_refused_and_left_running(self):
        # The session's app, found the way screenshots.sh finds it: by its path in this checkout.
        app = self.checkout.resolve() / 'build' / 'screenshot-mode' / 'Wax.app' / 'Contents' / 'MacOS' / 'Wax'
        app.parent.mkdir(parents=True)
        # A script, not a copy of sleep: on Linux sleep is coreutils' multi-call program, which
        # exits at once under any other name.
        app.write_text('#!/usr/bin/env python3\nimport time\ntime.sleep(60)\n')
        app.chmod(0o755)
        session = subprocess.Popen([str(app)])
        self.addCleanup(session.wait)
        self.addCleanup(session.send_signal, signal.SIGTERM)

        result = self.run_latency_test()

        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn('screenshot mode is running in this checkout', result.stderr)
        self.assertIsNone(session.poll(), "the run's cleanup stopped the session it found")
        self.assertFalse(self.port_file.exists())

    def test_a_mock_pid_left_from_a_finished_session_does_not_block_the_run(self):
        gone = subprocess.Popen(['true'])
        gone.wait()
        self.write_mock_pid(gone.pid)
        self.assert_reached_the_build_on_its_own_port(self.run_latency_test())

    # #1327: the mock ended by itself and macOS gave its number to another process.

    def test_stop_leaves_an_unrelated_process_with_the_mocks_old_number_running(self):
        unrelated = self.start_process('sleep', '60')
        pid_file = self.write_mock_pid(unrelated.pid)
        self.stop_screenshot_mode()
        self.assert_still_running(unrelated)
        self.assertFalse(pid_file.exists(), 'the stale file stayed')

    def test_stop_leaves_another_checkouts_mock_running(self):
        other = self.start_mock_of(self.checkout.parent / 'other checkout')
        pid_file = self.write_mock_pid(other.pid)
        self.stop_screenshot_mode()
        self.assert_still_running(other)
        self.assertFalse(pid_file.exists(), 'the stale file stayed')

    def test_stop_ends_this_checkouts_mock(self):
        mock = self.start_mock_of(self.checkout)
        pid_file = self.write_mock_pid(mock.pid)
        self.stop_screenshot_mode()
        self.assertEqual(mock.wait(timeout=10), -signal.SIGTERM)
        self.assertFalse(pid_file.exists())

    @unittest.skipUnless(sys.platform == 'darwin', "macOS's ps and its locale")
    def test_stop_ends_the_mock_of_a_checkout_with_an_accent_in_its_path(self):
        renamed = self.checkout.with_name('café')
        self.checkout.rename(renamed)
        self.checkout = renamed
        self.env['LC_ALL'] = 'C'
        mock = self.start_mock_of(self.checkout)
        self.write_mock_pid(mock.pid)
        self.stop_screenshot_mode()
        self.assertEqual(mock.wait(timeout=10), -signal.SIGTERM)

    def test_an_unrelated_process_with_the_mocks_old_number_does_not_block_the_run(self):
        unrelated = self.start_process('sleep', '60')
        self.write_mock_pid(unrelated.pid)
        self.assert_reached_the_build_on_its_own_port(self.run_latency_test())
        self.assert_still_running(unrelated)

    def assert_still_running(self, process):
        # A signal that was sent ends it within this wait; one that never came lets it time out.
        with self.assertRaises(subprocess.TimeoutExpired, msg='stop killed a process that is not its mock'):
            process.wait(timeout=1)


if __name__ == '__main__':
    unittest.main()
