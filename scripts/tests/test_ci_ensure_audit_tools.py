"""scripts/ci-ensure-audit-tools.sh: ripgrep for the static audits when apt can't find it (#1142).

On ubuntu-latest `apt-get update` succeeded and `apt-get install ripgrep`
then said "E: Unable to locate package ripgrep" (exit 100), which failed
Static audits before any audit ran. These tests run the script against a
fake apt that behaves exactly like that, and a fake curl that serves a
release tarball, with nothing else on the PATH that could provide rg.
"""

import hashlib
import io
import os
import shutil
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "ci-ensure-audit-tools.sh"

# The real tools the script needs, linked into an otherwise empty PATH so a
# ripgrep installed on the machine running the tests can't hide a failure.
REAL_TOOLS = ["bash", "env", "cat", "cut", "head", "mkdir", "rm", "cp", "chmod", "tar", "gzip", "uname", "sha256sum", "shasum", "perl"]

APT_UNABLE_TO_LOCATE = """#!/bin/bash
echo "apt-get $*" >> "$CALLS"
case "$1" in
  update) exit 0 ;;
  install) echo "E: Unable to locate package ${@: -1}" >&2; exit 100 ;;
esac
"""

APT_WORKS = """#!/bin/bash
echo "apt-get $*" >> "$CALLS"
case "$1" in
  update) exit 0 ;;
  install)
    for pkg in "$@"; do
      [ "$pkg" = ripgrep ] && printf '#!/bin/bash\\necho "ripgrep 13.0.0"\\n' > "$FAKEBIN/rg" && chmod +x "$FAKEBIN/rg"
    done
    exit 0 ;;
esac
"""

SUDO = """#!/bin/bash
"$@"
"""

ADD_APT_REPOSITORY = """#!/bin/bash
echo "add-apt-repository $*" >> "$CALLS"
"""

JQ = """#!/bin/bash
echo "jq-1.7.1"
"""

CURL_SERVES = """#!/bin/bash
echo "curl $*" >> "$CALLS"
out=""
while [ $# -gt 0 ]; do
  if [ "$1" = -o ]; then out="$2"; shift; fi
  shift
done
cp "$TARBALL" "$out"
"""

CURL_FAILS = """#!/bin/bash
echo "curl $*" >> "$CALLS"
echo "curl: (22) The requested URL returned error: 503" >&2
exit 22
"""


def release_tarball(path, rg=b'#!/bin/bash\necho "ripgrep 14.1.1"\n'):
    """A tarball shaped like ripgrep's release: <name>/rg inside one folder."""
    with tarfile.open(path, "w:gz") as tar:
        # The script picks the folder name from uname, so add every target it knows.
        for target in ("x86_64-unknown-linux-musl", "aarch64-unknown-linux-gnu"):
            info = tarfile.TarInfo(f"ripgrep-14.1.1-{target}/rg")
            info.size = len(rg)
            info.mode = 0o755
            tar.addfile(info, io.BytesIO(rg))
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


class EnsureAuditToolsTests(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.dir)
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        for tool in REAL_TOOLS:
            found = shutil.which(tool)
            if found:
                (self.bin / tool).symlink_to(found)
        self.calls = self.dir / "calls"
        self.calls.touch()
        self.github_path = self.dir / "github_path"
        self.github_path.touch()
        self.tarball = self.dir / "served.tar.gz"
        self.sha = release_tarball(self.tarball)
        self.fake("sudo", SUDO)
        self.fake("jq", JQ)
        self.fake("add-apt-repository", ADD_APT_REPOSITORY)

    def fake(self, name, body):
        path = self.bin / name
        path.write_text(body)
        path.chmod(0o755)

    def run_script(self, sha=None):
        env = {
            "PATH": str(self.bin),
            "CALLS": str(self.calls),
            "FAKEBIN": str(self.bin),
            "TARBALL": str(self.tarball),
            "GITHUB_PATH": str(self.github_path),
            "RG_INSTALL_DIR": str(self.dir / "install"),
            "RG_RELEASE_SHA256_OVERRIDE": sha or self.sha,
            "GITHUB_ACTIONS": "true",
        }
        return subprocess.run(["bash", str(SCRIPT)], env=env, capture_output=True, text=True, timeout=60)

    def test_apt_that_cannot_locate_ripgrep_falls_back_to_the_release_binary(self):
        self.fake("apt-get", APT_UNABLE_TO_LOCATE)
        self.fake("curl", CURL_SERVES)
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("ripgrep from the pinned GitHub release 14.1.1", result.stdout)
        self.assertIn("checksum ok", result.stdout)
        self.assertIn("ripgrep 14.1.1", result.stdout)
        calls = self.calls.read_text()
        # apt was tried first, and again after enabling universe.
        self.assertEqual(calls.count("apt-get install"), 2, calls)
        self.assertIn("add-apt-repository -y universe", calls)
        self.assertIn("releases/download/14.1.1/", calls)
        # Later steps (the audits) find the downloaded rg.
        added = self.github_path.read_text().split()
        self.assertEqual(len(added), 1)
        self.assertTrue((Path(added[0]) / "rg").is_file())

    def test_a_tarball_with_the_wrong_checksum_is_not_used(self):
        self.fake("apt-get", APT_UNABLE_TO_LOCATE)
        self.fake("curl", CURL_SERVES)
        result = self.run_script(sha="0" * 64)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("checksum mismatch", result.stdout)
        self.assertIn("error: ripgrep is not available", result.stderr)
        self.assertEqual(self.github_path.read_text(), "")

    def test_a_downloaded_rg_that_does_not_run_is_not_handed_to_later_steps(self):
        # A checksum-valid binary for another platform, or a broken extract:
        # the step must fail and must not put that folder on later steps' PATH.
        self.sha = release_tarball(self.tarball, rg=b"#!/bin/bash\nexit 126\n")
        self.fake("apt-get", APT_UNABLE_TO_LOCATE)
        self.fake("curl", CURL_SERVES)
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("error: ripgrep is not available", result.stderr)
        self.assertEqual(self.github_path.read_text(), "")

    def test_it_fails_loudly_when_apt_and_the_download_both_fail(self):
        self.fake("apt-get", APT_UNABLE_TO_LOCATE)
        self.fake("curl", CURL_FAILS)
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("could not download", result.stdout)
        self.assertIn("error: ripgrep is not available", result.stderr)
        # Also shows as an error annotation on the run's summary page.
        self.assertIn("::error title=Static audits::ripgrep is not available", result.stdout)

    def test_working_apt_is_used_and_nothing_is_downloaded(self):
        self.fake("apt-get", APT_WORKS)
        self.fake("curl", CURL_FAILS)
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("ripgrep from apt: ripgrep 13.0.0", result.stdout)
        self.assertNotIn("curl", self.calls.read_text())

    def test_ripgrep_already_on_the_image_skips_apt(self):
        self.fake("rg", '#!/bin/bash\necho "ripgrep 14.0.0"\n')
        self.fake("apt-get", APT_UNABLE_TO_LOCATE)
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("ripgrep from the runner image: ripgrep 14.0.0", result.stdout)
        self.assertIn("jq from the runner image: jq-1.7.1", result.stdout)
        self.assertEqual(self.calls.read_text(), "")


if __name__ == "__main__":
    unittest.main()
