"""The full tests before a merge build with CI's Xcode, not with a newer one (#1480).

main stopped building on GitHub after #1466: the Mac that had passed it was on a newer Xcode,
whose compiler accepted a line CI's rejected. scripts/ci-xcode.sh picks the Xcode those tests use.
"""

import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "ci-xcode.sh"


@unittest.skipUnless(sys.platform == "darwin", "reads app versions with PlistBuddy")
class PicksCIsXcode(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.apps = self.root / "Applications"
        self.apps.mkdir()
        (self.root / "scripts").mkdir()
        shutil.copy(SCRIPT, self.root / "scripts")

    def pin(self, *versions):
        workflows = self.root / ".github" / "workflows"
        workflows.mkdir(parents=True, exist_ok=True)
        (workflows / "ci.yml").write_text("".join(f"          xcode-version: '{v}'\n" for v in versions))

    def install(self, name, version):
        contents = self.apps / name / "Contents"
        contents.mkdir(parents=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": version}))

    def run_script(self):
        return subprocess.run(
            [str(self.root / "scripts" / SCRIPT.name)],
            env={"PATH": "/usr/bin:/bin", "XCODE_FOLDER": str(self.apps)},
            capture_output=True,
            text=True,
        )

    def test_a_newer_xcode_does_not_stand_in_for_cis(self):
        self.pin("26.6.0", "26.6.0")
        self.install("Xcode.app", "27.3")
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")
        self.assertIn("Xcode 26.6.0", result.stderr)
        self.assertIn("27.3", result.stderr)

    def test_finds_cis_next_to_a_newer_one(self):
        self.pin("26.6.0")
        self.install("Xcode.app", "27.3")
        self.install("Xcode_26.6.app", "26.6")
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), str(self.apps / "Xcode_26.6.app/Contents/Developer"))

    def test_workflow_that_disagrees_with_itself_is_an_error(self):
        self.pin("26.6.0", "27.3.0")
        self.install("Xcode.app", "27.3")
        self.assertNotEqual(self.run_script().returncode, 0)

    def test_a_patch_release_does_not_stand_in_for_cis(self):
        self.pin("27.3.0")
        self.install("Xcode.app", "27.3.1")
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("27.3.1", result.stderr)

    def test_a_pin_that_leaves_the_patch_open_is_an_error(self):
        # setup-xcode takes 27.3 as any 27.3.x, so CI could be on 27.3.1 already (#1484).
        self.pin("27.3")
        self.install("Xcode.app", "27.3")
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")

    def test_reads_the_real_workflow(self):
        real = SCRIPT.parents[1] / ".github" / "workflows" / "ci.yml"
        workflows = self.root / ".github" / "workflows"
        workflows.mkdir(parents=True)
        shutil.copy(real, workflows)
        result = self.run_script()
        self.assertRegex(result.stderr, r"CI builds with Xcode \d+\.\d+\.\d+")


if __name__ == "__main__":
    unittest.main()
