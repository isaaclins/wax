"""
Tests for the one signing identity local builds use (scripts/signing.sh, the Makefile, screenshot
mode; #1272).

Building from a checkout on an external drive, macOS asked "Wax would like to access files on a
removable volume" after every build: 129 times in three hours, and test runs waited on the prompt.
Debug, test and screenshot-mode builds were signed ad hoc,

    Signature=adhoc
    # designated => cdhash H"94d1..."

so every build was a different app to macOS and the permission was never remembered. The Mac had a
Developer ID identity, but `make test UNSIGNED=1`, screenshot mode's `make build UNSIGNED=1` and
its Release build with CODE_SIGNING_ALLOWED=NO built without it, and screenshot mode signed its
copy ad hoc.

The Makefile and screenshot-mode tests run with a stand-in `security` that lists identities, so
they need only bash and make and run on Linux too. The last test signs for real and needs a
signing identity in an unlocked keychain; it skips without one.

Run from the repository root:  python3 -m unittest discover -s scripts/tests -p 'test_local_signing.py'
"""
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
IDENTITY = 'E8CC0A8A8993C923E899E00037F18639DA9A35FD'
LOGIN = '/Users/someone/Library/Keychains/login.keychain-db'
DEVELOPER_ID_KEYCHAIN = '/Users/someone/.config/apple-developer-id/developer-id.keychain-db'
ON_MACOS = sys.platform == 'darwin'


def fake_security(folder, with_identity=True, more_identities=0):
    """A `security` that lists a Developer ID identity, held by the second keychain in the search
    list (as on a Mac that keeps it in a keychain of its own), or no identity at all.
    `more_identities` adds that many others after it."""
    listing = (f'  1) {IDENTITY} "Developer ID Application: Someone (TEAM123456)"\n'
               + ''.join(f'  {n}) DEF{n} "Apple Development: Someone ({n})"\n' for n in range(2, more_identities + 2))
               + f'     {more_identities + 1} valid identities found' if with_identity else '     0 valid identities found')
    tool = folder / 'security'
    tool.write_text(f'''#!/bin/sh
case "$1" in
    list-keychains) printf '    "%s"\\n    "%s"\\n' "{LOGIN}" "{DEVELOPER_ID_KEYCHAIN}" ;;
    find-identity)
        last=""; for a in "$@"; do last="$a"; done
        case "$last" in
            {LOGIN}) echo "     0 valid identities found" ;;
            *) cat <<'EOF'
{listing}
EOF
            ;;
        esac ;;
esac
''')
    tool.chmod(0o755)


class Scratch(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.bin = self.tmp / 'bin'
        self.bin.mkdir()

    def env(self, **extra):
        # An empty environment, as in scripts/test-make-clean.sh: under `make test` the parent's
        # variables would reach the nested make through MAKEFLAGS.
        env = {'PATH': f'{self.bin}:/usr/bin:/bin:/usr/sbin:/sbin', 'HOME': str(self.tmp)}
        env.update(extra)
        return env


class MakefileSigning(Scratch):
    """What `make build` and `make test` hand xcodebuild (`make -n` prints it, runs nothing)."""

    def make(self, target, *args, with_identity=True, **env):
        fake_security(self.bin, with_identity)
        result = subprocess.run(['make', '-n', '-C', str(REPO), target, *args], capture_output=True, text=True,
                                env=self.env(**env))
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def assert_signed_with_the_identity(self, out):
        self.assertIn(f'CODE_SIGN_IDENTITY="{IDENTITY}"', out)
        self.assertIn(f'--keychain="{DEVELOPER_ID_KEYCHAIN}"', out,
                      'codesign would look for the private key in the wrong keychain')
        self.assertNotIn('CODE_SIGNING_ALLOWED=NO', out)

    def test_unsigned_test_run_is_signed_when_an_identity_is_configured(self):
        # The merge test ran `make test UNSIGNED=1` on a Mac with Developer ID: an ad hoc test host.
        for target in ('build', 'test', 'test-speed'):
            with self.subTest(target=target):
                out = self.make(target, 'UNSIGNED=1')
                self.assert_signed_with_the_identity(out)
                self.assertIn('UNSIGNED=1 ignored', out)

    def test_a_plain_build_is_signed_with_the_identity(self):
        self.assert_signed_with_the_identity(self.make('build'))

    def test_without_an_identity_the_build_stays_as_before(self):
        self.assertNotIn('CODE_SIGN_IDENTITY', self.make('build', with_identity=False))
        out = self.make('build', 'UNSIGNED=1', with_identity=False)
        self.assertIn('CODE_SIGNING_ALLOWED=NO', out)
        self.assertNotIn('ignored', out)

    def test_a_keychain_path_with_a_space_stays_one_argument(self):
        # Xcode splits OTHER_CODE_SIGN_FLAGS at spaces: unquoted, codesign got `--keychain=/Users/me/Local`
        # and `Signing.keychain-db` and failed, after the check had signed with the same path fine.
        keychain = '/Users/someone/Library/Keychains/Local Signing.keychain-db'
        out = self.make('build', LOCAL_SIGN_KEYCHAIN=keychain)
        self.assertIn(f"OTHER_CODE_SIGN_FLAGS='--keychain=\"{keychain}\"'", out)

    def test_ad_hoc_on_purpose_is_still_possible(self):
        out = self.make('build', 'UNSIGNED=1', LOCAL_SIGN_IDENTITY='-')
        self.assertIn('CODE_SIGN_IDENTITY="-"', out)
        self.assertNotIn('--keychain', out)


class SigningScript(Scratch):
    def run_script(self, *args, with_identity=True, **env):
        fake_security(self.bin, with_identity)
        return subprocess.run([str(REPO / 'scripts/signing.sh'), *args], capture_output=True, text=True,
                              env=self.env(**env))

    def test_xcode_flags_sign_with_the_identity_from_its_own_keychain(self):
        out = self.run_script('xcode-flags').stdout.splitlines()
        self.assertEqual(out, ['CODE_SIGN_STYLE=Manual', f'CODE_SIGN_IDENTITY={IDENTITY}',
                               f'OTHER_CODE_SIGN_FLAGS=--keychain="{DEVELOPER_ID_KEYCHAIN}"'])

    def test_xcode_flags_keep_a_keychain_path_with_a_space_one_argument(self):
        keychain = '/Users/someone/Library/Keychains/Local Signing.keychain-db'
        out = self.run_script('xcode-flags', LOCAL_SIGN_KEYCHAIN=keychain).stdout.splitlines()
        self.assertEqual(out[-1], f'OTHER_CODE_SIGN_FLAGS=--keychain="{keychain}"')

    def test_xcode_flags_without_an_identity_build_without_a_certificate(self):
        self.assertEqual(self.run_script('xcode-flags', with_identity=False).stdout.splitlines(),
                         ['CODE_SIGNING_ALLOWED=NO'])

    def test_the_keychain_is_found_when_the_listing_outgrows_a_pipe(self):
        # `security find-identity ... | grep -q` under pipefail: grep stopped at the match, the rest
        # of the listing hit a closed pipe, and the keychain that holds the identity read as one
        # that doesn't. Screenshot mode's test with a 1 MB listing then hung on it.
        fake_security(self.bin, more_identities=20000)
        result = subprocess.run([str(REPO / 'scripts/signing.sh'), 'keychain'], capture_output=True, text=True,
                                env=self.env(), timeout=30)
        self.assertEqual(result.stdout.strip(), DEVELOPER_ID_KEYCHAIN, result.stderr)

    def test_a_locked_keychain_stops_the_build_and_says_how_to_go_on(self):
        (self.bin / 'codesign').write_text('#!/bin/sh\necho "errSecInternalComponent" >&2\nexit 1\n')
        (self.bin / 'codesign').chmod(0o755)
        result = self.run_script('check')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('unlock-keychain', result.stderr)


class ScreenshotModeSigning(Scratch):
    """`scripts/screenshots.sh start` builds and stages its app with the identity, Debug and Release.

    The script runs from a copy of the checkout with make, xcodebuild and codesign replaced by tools
    that write down how they were called. It stops after staging (there is no Spotify stand-in in the
    copy), so the app is never launched."""

    def setUp(self):
        super().setUp()
        self.checkout = self.tmp / 'checkout'
        for script in ('scripts/screenshots.sh', 'scripts/screenshot-mode/stage-app.sh', 'scripts/signing.sh'):
            (self.checkout / script).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(REPO / script, self.checkout / script)
        self.calls = self.tmp / 'calls.log'
        for config in ('Debug', 'Release'):
            app = self.checkout / 'build/DerivedData/Build/Products' / config / 'Wax.app' / 'Contents'
            app.mkdir(parents=True)
            with open(app / 'Info.plist', 'wb') as f:
                plistlib.dump({'CFBundleIdentifier': 'com.isaaclins.spotiglass'}, f)
        for tool in ('make', 'xcodebuild', 'codesign'):
            (self.bin / tool).write_text(f'#!/bin/sh\necho "{tool} $*" >>"{self.calls}"\n')
            (self.bin / tool).chmod(0o755)
        self.home = self.tmp / 'home'
        self.home.mkdir()

    def start(self, *args):
        fake_security(self.bin)
        subprocess.run([str(self.checkout / 'scripts/screenshots.sh'), 'start', *args], cwd=self.checkout,
                       capture_output=True, text=True,
                       env=self.env(HOME=str(self.home), SPOTIGLASS_MOCK_PORT='43981', LSREGISTER='/usr/bin/true'))
        return self.calls.read_text() if self.calls.exists() else ''

    @unittest.skipUnless(ON_MACOS, 'stages with PlistBuddy')
    def test_debug_build_and_its_copy_are_signed_with_the_identity(self):
        calls = self.start()
        self.assertIn('make build', calls)
        self.assertNotIn('UNSIGNED', calls)
        staged = [line for line in calls.splitlines() if line.startswith('codesign') and 'screenshot-mode' in line]
        self.assertTrue(staged, f'the copy was never signed:\n{calls}')
        self.assertIn(f'--sign {IDENTITY}', staged[-1])
        self.assertIn(f'--keychain {DEVELOPER_ID_KEYCHAIN}', staged[-1])

    @unittest.skipUnless(ON_MACOS, 'stages with PlistBuddy')
    def test_release_build_is_signed_with_the_identity(self):
        calls = self.start('--release')
        build = next(line for line in calls.splitlines() if line.startswith('xcodebuild'))
        self.assertIn(f'CODE_SIGN_IDENTITY={IDENTITY}', build)
        self.assertNotIn('CODE_SIGNING_ALLOWED=NO', build)


def real_identity():
    out = subprocess.run([str(REPO / 'scripts/signing.sh'), 'identity'], capture_output=True, text=True).stdout.strip()
    if not out or out == '-':
        return None
    return out if subprocess.run([str(REPO / 'scripts/signing.sh'), 'check'], capture_output=True).returncode == 0 else None


@unittest.skipUnless(ON_MACOS, 'needs codesign')
class StableRequirement(Scratch):
    """Two stagings in a row carry the same designated requirement, and it names a certificate rather
    than one build's hash: what macOS remembers a permission by."""

    def test_two_copies_in_a_row_have_the_same_designated_requirement(self):
        if real_identity() is None:
            self.skipTest('needs a signing identity in an unlocked keychain')
        requirements = []
        for n in range(2):
            app = self.tmp / f'build{n}' / 'Wax.app'
            macos = app / 'Contents' / 'MacOS'
            macos.mkdir(parents=True)
            # Each build differs, as two real builds do.
            subprocess.run(['cc', '-x', 'c', '-', '-o', str(macos / 'Wax')],
                           input=f'int main(void) {{ return {n}; }}', text=True, check=True)
            with open(app / 'Contents' / 'Info.plist', 'wb') as f:
                plistlib.dump({'CFBundleIdentifier': 'com.isaaclins.spotiglass.screenshots',
                               'CFBundleExecutable': 'Wax', 'CFBundlePackageType': 'APPL'}, f)
            staged = self.tmp / f'staged{n}' / 'Wax.app'
            staged.parent.mkdir()
            result = subprocess.run([str(REPO / 'scripts/screenshot-mode/stage-app.sh'), str(app), str(staged),
                                     'com.isaaclins.spotiglass.screenshots', 'com.isaaclins.spotiglass'],
                                    capture_output=True, text=True, env={**os.environ, 'LSREGISTER': '/usr/bin/true'})
            self.assertEqual(result.returncode, 0, result.stderr)
            info = subprocess.run(['codesign', '-dvv', '-r-', str(staged)], capture_output=True, text=True)
            self.assertNotIn('Signature=adhoc', info.stderr)
            requirements.append(next(line for line in (info.stdout + info.stderr).splitlines()
                                     if line.startswith('designated =>')))
        self.assertNotIn('cdhash', requirements[0])
        self.assertEqual(requirements[0], requirements[1])


if __name__ == '__main__':
    unittest.main()
