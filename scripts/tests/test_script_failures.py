"""Build, release and screenshot scripts fail when a step fails, and leave nothing behind (#600).

Each test injects one failure by putting a stub of the failing tool in front of the real one and
checks the script stops, says so, and cleans up after itself.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[2]
ON_MACOS = sys.platform == 'darwin'


def write_tool(folder, name, body):
    tool = folder / name
    tool.write_text(f'#!/bin/sh\n{body}\n')
    tool.chmod(0o755)


class Scratch(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.bin = self.tmp / 'bin'
        self.bin.mkdir()

    def env(self, **extra):
        env = dict(os.environ, PATH=f'{self.bin}:{os.environ["PATH"]}')
        env.update(extra)
        return env


@unittest.skipUnless(ON_MACOS, 'release script uses BSD tools')
class ReleaseTempFolders(Scratch):
    """`scripts/sparkle-release.sh` from a scratch checkout, with the build and Apple's tools stubbed.

    The script puts /usr/bin first on PATH, so the Apple tools are stubbed as exported shell
    functions, which bash prefers over any PATH lookup. TMPDIR points at an empty folder that has
    to be empty again after the failed run.
    """

    def setUp(self):
        super().setUp()
        self.checkout = self.tmp / 'checkout'
        (self.checkout / 'scripts').mkdir(parents=True)
        shutil.copy2(REPO / 'scripts/sparkle-release.sh', self.checkout / 'scripts/sparkle-release.sh')
        project = self.checkout / 'Spotiglass.xcodeproj'
        project.mkdir()
        (project / 'project.pbxproj').write_text(
            '\t\t\t\tCURRENT_PROJECT_VERSION = 5;\n\t\t\t\tMARKETING_VERSION = 1.0.0;\n')
        tools = self.checkout / 'build/dmg-tools/bin'
        tools.mkdir(parents=True)
        write_tool(tools, 'python', 'exit 0')
        # dmgbuild makes a scratch image in TMPDIR before it fails.
        write_tool(tools, 'dmgbuild', 'mkdir -p "$TMPDIR/dmgbuild-scratch"; touch "$TMPDIR/dmgbuild-scratch/Wax.dmg"; exit 1')
        self.tmpdir = self.tmp / 'tmpdir'
        self.tmpdir.mkdir()

    def release(self, functions, **extra):
        env = self.env(TMPDIR=str(self.tmpdir), GENERATE_APPCAST='/usr/bin/false', **extra)
        env['BASH_FUNC_xcodebuild%%'] = '() { mkdir -p "$APP_SOURCE/Contents/MacOS"; }'
        for name, body in functions.items():
            env[f'BASH_FUNC_{name}%%'] = f'() {{ {body}\n}}'
        return subprocess.run(['/bin/bash', str(self.checkout / 'scripts/sparkle-release.sh'), '1.0.1', '6'],
                              capture_output=True, text=True, env=env, cwd=self.checkout)

    def assert_temp_folder_empty(self, result):
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(sorted(p.name for p in self.tmpdir.rglob('*')), [], result.stdout + result.stderr)

    def test_a_failed_installer_step_leaves_no_temp_files(self):
        result = self.release({'security': 'return 0'}, ALLOW_UNSIGNED_RELEASE='1')
        self.assertIn('ad-hoc signed', result.stderr)
        self.assert_temp_folder_empty(result)

    def test_a_failed_notarization_leaves_no_app_copy(self):
        result = self.release({
            'security': 'echo "  1) ABC \\"Developer ID Application: Someone (TEAM123456)\\""',
            'codesign': 'case "$1" in -dv) echo "TeamIdentifier=TEAM123456" >&2 ;; esac; return 0',
            'xcrun': 'case "$1 $2" in "notarytool history") return 0 ;; "notarytool submit") echo "Invalid" >&2; return 1 ;; esac',
        })
        self.assertIn('Submitting to Apple', result.stdout)
        self.assert_temp_folder_empty(result)


@unittest.skipUnless(ON_MACOS, 'needs the macOS defaults tool layout')
class ScreenshotMode(Scratch):
    """`scripts/screenshots.sh` from a scratch checkout with HOME, make, defaults and signing stubbed."""

    def setUp(self):
        super().setUp()
        self.checkout = self.tmp / 'checkout'
        for script in ('scripts/screenshots.sh', 'scripts/screenshot-mode/stage-app.sh', 'scripts/signing.sh'):
            (self.checkout / script).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(REPO / script, self.checkout / script)
        self.home = self.tmp / 'home'
        self.home.mkdir()
        self.tmpdir = self.tmp / 'startup-disk-tmp'
        self.tmpdir.mkdir()
        self.made = self.tmp / 'make-ran'
        self.defaults_log = self.tmp / 'defaults.log'
        write_tool(self.bin, 'make', f'touch "{self.made}"; exit 1')

    def run_script(self, *args, **extra):
        env = self.env(**{'HOME': str(self.home), 'SPOTIGLASS_MOCK_PORT': '43979', 'TMPDIR': str(self.tmpdir),
                          'LSREGISTER': '/usr/bin/true', **extra})   # keeps the copy out of this Mac's list of apps
        env.pop('LOCAL_SIGN_IDENTITY', None)
        return subprocess.run([str(self.checkout / 'scripts/screenshots.sh'), *args],
                              capture_output=True, text=True, env=env)

    def stub_defaults(self, export_status=0, read_status=0, domains='domains) echo "com.apple.finder, com.isaaclins.spotiglass" ;;'):
        write_tool(self.bin, 'defaults', f'echo "$*" >>"{self.defaults_log}"\n'
                   f'case "$1" in read) exit {read_status} ;; export) exit {export_status} ;; {domains} esac\nexit 0')

    def defaults_calls(self):
        return self.defaults_log.read_text().splitlines() if self.defaults_log.exists() else []

    def test_a_bad_window_frame_is_refused_before_anything_starts(self):
        result = self.run_script('start', WINDOW_FRAME='1,2')
        self.assertEqual(result.returncode, 1)
        self.assertIn('WINDOW_FRAME', result.stderr)
        self.assertFalse(self.made.exists(), 'it built the app before checking WINDOW_FRAME')

    def test_a_bad_key_code_is_refused_with_a_message(self):
        result = self.run_script('key', 'nope')
        self.assertEqual(result.returncode, 1)
        self.assertIn('key code', result.stderr)
        self.assertFalse((self.checkout / 'build/screenshot-mode/key').exists())

    def test_a_key_goes_to_this_checkouts_app_only(self):
        (self.checkout / 'build/screenshot-mode').mkdir(parents=True)   # `start` makes it
        write_tool(self.bin, 'pgrep', 'echo 12345')
        write_tool(self.bin, 'swiftc', 'for out; do :; done; printf \'#!/bin/sh\\necho "$*"\\n\' >"$out"; chmod +x "$out"')
        result = self.run_script('key', '40', 'cmd')
        self.assertEqual(result.stdout, '40 12345 cmd\n', result.stderr)
        source = (self.checkout / 'build/screenshot-mode/key.swift').read_text()
        self.assertIn('postToPid(pid)', source)
        self.assertNotIn('post(tap:', source)

    def test_stop_ends_its_own_app_and_touches_no_other(self):
        # It brought the app to the front and pressed ⌘Q there: whatever came forward in between quit.
        app = subprocess.Popen(['sleep', '60'])
        self.addCleanup(app.wait)
        self.addCleanup(app.kill)
        write_tool(self.bin, 'pgrep', f'echo {app.pid}')
        write_tool(self.bin, 'osascript', f'echo "$@" >>"{self.tmp}/osascript.log"')
        self.stub_defaults()
        result = self.run_script('stop')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertLess(app.wait(timeout=10), 0)   # ended by a signal
        self.assertFalse((self.tmp / 'osascript.log').exists())

    def test_a_checkout_entered_through_a_link_finds_its_app(self):
        # macOS lists a process under its real path. Through a link the script looked for another
        # one: `start` said the app shows no window, and `stop` left it running.
        link = self.tmp / 'link'
        link.symlink_to(self.checkout)
        real = (self.checkout / 'build/screenshot-mode/Wax.app/Contents/MacOS/Wax').resolve()
        write_tool(self.bin, 'pgrep', f'[ "$2" = "{real}" ] && echo 12345')
        write_tool(self.bin, 'swift', 'echo "7 Home"')
        (self.checkout / 'build/screenshot-mode').mkdir(parents=True)
        self.checkout = link
        result = self.run_script('windows')
        self.assertEqual((result.returncode, result.stdout), (0, '7 Home\n'), result.stderr)

    def test_two_checkouts_share_no_bundle_id_and_no_port(self):
        ids, ports = set(), set()
        for name in ('one', 'two'):
            other = self.tmp / name
            shutil.copytree(self.checkout, other)
            self.checkout, self.defaults_log = other, self.tmp / f'{name}.log'
            self.stub_defaults()
            self.run_script('stop')
            ids.update(call for call in self.defaults_calls() if '.screenshots.' in call and not call.endswith('.services'))
            self.run_script('start', SPOTIGLASS_MOCK_PORT='')   # stops at the build
            ports.add((other / 'build/screenshot-mode/mock.port').read_text())
        self.assertEqual((len(ids), len(ports)), (2, 2), (ids, ports))

    def test_an_unknown_modifier_is_refused_with_a_message(self):
        result = self.run_script('key', '40', 'command')
        self.assertEqual(result.returncode, 1)
        self.assertIn('modifier', result.stderr)

    def test_stop_never_deletes_the_real_defaults_without_a_backup(self):
        # A run whose backup is missing (the old script marked it saved after a failed export).
        state = self.home / 'Library/Application Support/Spotiglass Screenshot Mode'
        state.mkdir(parents=True)
        (state / 'owner').write_text(str(self.checkout) + '\n')
        (state / 'real-defaults.saved').write_text('')
        self.stub_defaults(export_status=0)
        result = self.run_script('stop')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn('delete com.isaaclins.spotiglass', self.defaults_calls())
        self.assertIn('left them as they are', result.stderr)

    def test_stop_puts_a_saved_backup_back(self):
        state = self.home / 'Library/Application Support/Spotiglass Screenshot Mode'
        state.mkdir(parents=True)
        (state / 'owner').write_text(str(self.checkout) + '\n')
        (state / 'real-defaults.saved').write_text('saved\n')
        (state / 'real-defaults.plist').write_text('<plist/>')
        self.stub_defaults(export_status=0)
        result = self.run_script('stop')
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.defaults_calls()
        self.assertIn('delete com.isaaclins.spotiglass', calls)
        self.assertIn(f'import com.isaaclins.spotiglass {state}/real-defaults.plist', calls)
        self.assertFalse(state.exists())

    def seeded_settings(self):
        homes = list(self.tmpdir.glob('wax-screenshot-mode-*/home'))
        self.assertEqual(len(homes), 1, homes)
        return json.loads((homes[0] / 'Library/Application Support/Spotiglass/settings.json').read_text())

    def test_the_apps_home_is_on_the_startup_disk_not_in_the_checkout(self):
        # #1230: from a checkout on an external drive, macOS held the app's first write into the
        # home in build/ until someone allowed access to a removable volume, for every new build.
        self.stage_a_build()
        self.run_script('start')
        self.seeded_settings()
        self.assertFalse((self.checkout / 'build/screenshot-mode/home').exists())
        self.run_script('stop')
        self.assertEqual(list(self.tmpdir.glob('wax-screenshot-mode-*')), [], 'stop left the home behind')

    def test_a_look_is_seeded_as_readable_json(self):
        # The first --look wrote `look:` without quotes, so the app found the file unreadable and
        # started with every setting at its default: the "saved look" runs had no look at all.
        look = {'colors': [{'hue': 0.11, 'reach': 0.75}], 'transparency': 0.6, 'grain': 0.45}
        self.stage_a_build()
        self.run_script('start', '--look', json.dumps(look))
        self.assertEqual(self.seeded_settings()['appearance']['look'], look)

    def test_without_a_look_the_settings_have_none(self):
        self.stage_a_build()
        self.run_script('start')
        self.assertNotIn('look', self.seeded_settings()['appearance'])

    def test_a_look_that_is_not_json_is_refused_before_the_build(self):
        result = self.run_script('start', '--look', '{colors: []}')
        self.assertEqual(result.returncode, 1)
        self.assertIn('--look', result.stderr)
        self.assertFalse(self.made.exists(), 'it built the app before checking --look')

    def stage_a_build(self):
        """Build and staging succeed; whatever is stubbed next decides how `start` goes on."""
        built = self.checkout / 'build/DerivedData/Build/Products/Debug/Wax.app/Contents/MacOS'
        built.mkdir(parents=True)
        (built.parent / 'Info.plist').write_text(
            '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>'
            '<key>CFBundleIdentifier</key><string>com.isaaclins.spotiglass</string>'
            '<key>CFBundleExecutable</key><string>Wax</string></dict></plist>\n')
        (built / 'Wax').write_text('')
        write_tool(self.bin, 'make', f'touch "{self.made}"; exit 0')
        write_tool(self.bin, 'security', 'echo \'  1) ABC "Developer ID Application: Someone (TEAM123456)"\'; '
                   'echo "     1 valid identities found"')
        write_tool(self.bin, 'codesign', 'case "$*" in *-d*) echo "TeamIdentifier=TEAM123456" >&2 ;; esac; exit 0')
        write_tool(self.bin, 'open', f'touch "{self.tmp}/launched"; exit 0')

    def launch_with(self, windows):
        """`start` up to and past the launch, with a stand-in for Spotify and the app's windows.

        `open` writes down each call. `windows` is what the window listing prints."""
        self.stage_a_build()
        mock = self.checkout / 'scripts/screenshot-mode/mock_spotify.py'
        mock.write_text('import time\ntime.sleep(60)\n')
        self.opens = self.tmp / 'open.log'
        write_tool(self.bin, 'open', f'printf "%s\\n" "$*" >>"{self.opens}"')
        # The stand-in answers once it was started; before that the port is free.
        write_tool(self.bin, 'curl', f'[ -f "{self.checkout}/build/screenshot-mode/mock.pid" ]')
        # Running only once it was launched: before that, `start` would stop at "already running".
        write_tool(self.bin, 'pgrep', f'[ -f "{self.opens}" ] && echo 12345 || exit 1')
        write_tool(self.bin, 'swift', f'printf "{windows}"')
        self.osascripts = self.tmp / 'osascript.log'
        write_tool(self.bin, 'osascript', f'printf "%s\\n" "$*" >>"{self.osascripts}"')
        write_tool(self.bin, 'sleep', 'exit 0')
        result = self.run_script('start')
        pid = self.checkout / 'build/screenshot-mode/mock.pid'
        self.mock_pid = pid.read_text().strip() if pid.exists() else None
        self.found_mock_pid = self.run_script('mock-pid').stdout.strip()
        if pid.exists():
            subprocess.run(['kill', pid.read_text().strip()], capture_output=True)
        return result, self.opens.read_text().splitlines() if self.opens.exists() else []

    def test_a_launch_does_not_restore_the_windows_an_earlier_run_left(self):
        # #1273: `stop` ends the app with a signal, and a run whose window was moved or resized
        # leaves it saved. A launch behind another app (`open -g`) then spent its open event on
        # restoring that window, got none back from Wax, and ran with no window at all: 0 of 33
        # such launches showed one, against 9 of 9 with the saved state ignored.
        result, opens = self.launch_with('7 Wax\\n')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(len(opens), 1, opens)
        self.assertTrue(opens[0].endswith('--args -spotify.clientID screenshot-mode -ApplePersistenceIgnoreState YES'),
                        opens[0])

    def test_the_mock_a_launch_started_is_recognised_as_this_checkouts(self):
        # #1327: `stop` ends only a process it recognises by the command line `start` gave it.
        self.launch_with('7 Wax\\n')
        self.assertTrue(self.mock_pid)
        self.assertEqual(self.found_mock_pid, self.mock_pid)

    def placed_the_window(self):
        return self.osascripts.exists() and 'set position of window 1' in self.osascripts.read_text()

    def test_a_launch_with_its_window_places_it(self):
        result, _ = self.launch_with('7 Wax\\n')
        self.assertTrue(self.placed_the_window(), result.stdout + result.stderr)

    def test_a_launch_without_a_window_says_so_and_reopens_it_once(self):
        # With the saved state ignored a windowless launch isn't expected any more. If one still
        # happens, the Dock-click reopen (#1260) keeps a latency run from waiting on a window that
        # never comes, and the line says it shouldn't have been needed.
        result, opens = self.launch_with('')
        self.assertIn('the app shows no window after 30 s; reopening it as a Dock click does', result.stderr)
        self.assertIn('the app still shows no window', result.stderr)
        self.assertEqual(len(opens), 2, opens)
        self.assertTrue(opens[1].startswith('-a '), opens)
        # With no window there is nothing to place, so no second, misleading Accessibility line.
        self.assertNotIn('could not place the window', result.stderr)
        self.assertFalse(self.placed_the_window(), 'it tried to place a window that is not there')

    def assert_refused_before_launch(self, result):
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn('could not back up', result.stderr)
        self.assertTrue(self.made.exists(), 'the failure has to come after the build to replay #600')
        self.assertFalse((self.tmp / 'launched').exists(), 'it launched the app without a backup')
        self.assertNotIn('delete com.isaaclins.spotiglass', self.defaults_calls())
        self.assertFalse((self.home / 'Library/Application Support/Spotiglass Screenshot Mode').exists(),
                         'it kept owning the backups after refusing')
        self.assertFalse((self.checkout / 'build/screenshot-mode/Wax.app').exists())

    def test_start_stops_when_the_backup_fails(self):
        # Only `defaults export` fails, for a domain that exists.
        self.stage_a_build()
        self.stub_defaults(export_status=1)
        self.assert_refused_before_launch(self.run_script('start', '--with-apple-music'))

    def test_start_stops_when_the_backup_fails_with_a_long_identity_listing(self):
        # #1023: `security` is still writing when the identity lookup has its match. A reader that
        # stops early closes the pipe, `security` dies of SIGPIPE, and under pipefail `start` ended
        # with 141 before it got to the backup. The listing is far bigger than a pipe's buffer, so
        # an early close always hits a write.
        listing = self.tmp / 'identities.txt'
        listing.write_text('  1) ABC "Developer ID Application: Someone (TEAM123456)"\n'
                           + ''.join(f'  {n}) DEF{n} "Apple Development: Someone ({n})"\n' for n in range(2, 20000))
                           + '     19999 valid identities found\n')
        self.stage_a_build()
        write_tool(self.bin, 'security', f'cat "{listing}"')
        self.stub_defaults(export_status=1)
        self.assert_refused_before_launch(self.run_script('start', '--with-apple-music'))

    def test_a_failed_read_of_existing_defaults_is_not_taken_for_none(self):
        # The read fails, but the domain list still names the real app: stopping later would
        # delete defaults that were never backed up.
        self.stage_a_build()
        self.stub_defaults(read_status=1, export_status=1)
        self.assert_refused_before_launch(self.run_script('start', '--with-apple-music'))

    def test_a_failed_read_and_domain_list_is_not_taken_for_none(self):
        self.stage_a_build()
        self.stub_defaults(read_status=1, export_status=1, domains='domains) exit 1 ;;')
        self.assert_refused_before_launch(self.run_script('start', '--with-apple-music'))

    def test_defaults_that_did_not_exist_are_deleted_again_at_stop(self):
        self.stage_a_build()
        self.stub_defaults(read_status=1, domains='domains) echo "com.apple.finder" ;;')
        # The checkout has no Spotify stand-in, so start stops at the mock, after the backup step.
        self.run_script('start', '--with-apple-music')
        state = self.home / 'Library/Application Support/Spotiglass Screenshot Mode'
        self.assertEqual((state / 'real-defaults.saved').read_text().strip(), 'absent')
        self.assertNotIn('export', ' '.join(self.defaults_calls()))
        result = self.run_script('stop')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('delete com.isaaclins.spotiglass', self.defaults_calls())
        self.assertFalse(state.exists())

    def test_shot_with_no_matching_window_shows_a_message(self):
        write_tool(self.bin, 'pgrep', 'echo "12345"')
        write_tool(self.bin, 'swift', 'echo "12345 Some Other Window"')
        write_tool(self.bin, 'screencapture', 'exit 0')
        result = self.run_script('shot', 'x', 'no such title')
        self.assertEqual(result.returncode, 1)
        self.assertIn('no matching window', result.stderr)

    def test_shot_by_title_without_the_app_says_only_that_it_is_not_running(self):
        write_tool(self.bin, 'pgrep', 'exit 1')
        result = self.run_script('shot', 'x', 'some title')
        self.assertEqual(result.returncode, 1)
        self.assertIn('app is not running', result.stderr)
        self.assertNotIn('no matching window', result.stderr)

    def test_a_failed_delete_of_the_run_defaults_keeps_the_marker_for_a_retry(self):
        state = self.home / 'Library/Application Support/Spotiglass Screenshot Mode'
        state.mkdir(parents=True)
        (state / 'owner').write_text(str(self.checkout) + '\n')
        (state / 'real-defaults.saved').write_text('absent\n')
        # The delete fails and the domain list still names the run's defaults.
        write_tool(self.bin, 'defaults', f'echo "$*" >>"{self.defaults_log}"\n'
                   'case "$1" in delete) exit 1 ;; domains) echo "com.isaaclins.spotiglass" ;; esac\nexit 0')
        result = self.run_script('stop')
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn('could not delete', result.stderr)
        self.assertEqual((state / 'real-defaults.saved').read_text().strip(), 'absent')
        # Once the delete works, the retry finishes the job.
        self.stub_defaults(domains='domains) echo "com.apple.finder" ;;')
        result = self.run_script('stop')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(state.exists())


if __name__ == '__main__':
    unittest.main()
