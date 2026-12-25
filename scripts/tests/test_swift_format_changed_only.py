"""scripts/swift-format.sh skips only files that already passed `lint --strict`.

A stand-in for swift-format writes down the files it was given and fails on any
file that contains BAD, so these tests need no Xcode.
"""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "swift-format.sh"
STAND_IN = """#!/bin/bash
[ "$1" = --version ] && { echo 1; exit 0; }
status=0
for f in "$@"; do
  case "$f" in *.swift) echo "$f" >>"$SEEN"; ! grep -q BAD "$f" || { echo "$f: bad" >&2; status=1; } ;; esac
done
exit $status
"""


class SwiftFormatChangedOnlyTests(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.dir)
        (self.dir / "scripts").mkdir()
        (self.dir / "tmp").mkdir()
        shutil.copy(SCRIPT, self.dir / "scripts")
        self.tool = self.dir / "swift-format"
        self.tool.write_text(STAND_IN)
        self.tool.chmod(0o755)
        self.write(".swift-format", "{}")
        self.write("Spotiglass/A.swift", "a")
        self.write("Spotiglass/With space.swift", "b")
        self.write("SpotiglassTests/C.swift", "c")
        self.all = ["Spotiglass/A.swift", "Spotiglass/With space.swift", "SpotiglassTests/C.swift"]

    def write(self, name, text):
        path = self.dir / name
        path.parent.mkdir(exist_ok=True)
        path.write_text(text)

    def run_script(self, mode="lint"):
        """(exit code, the files swift-format was given)"""
        seen = self.dir / "seen"
        seen.write_text("")
        env = {**os.environ, "SWIFT_FORMAT": str(self.tool), "SEEN": str(seen), "TMPDIR": str(self.dir / "tmp")}
        run = subprocess.run([self.dir / "scripts/swift-format.sh", mode], env=env, capture_output=True, text=True)
        return run.returncode, sorted(seen.read_text().splitlines())

    def test_only_a_changed_file_is_linted_again(self):
        self.assertEqual(self.run_script(), (0, self.all))
        self.assertEqual(self.run_script(), (0, []))
        self.write("Spotiglass/With space.swift", "b2")
        self.assertEqual(self.run_script("format"), (0, ["Spotiglass/With space.swift"]))
        self.assertEqual(self.run_script(), (0, ["Spotiglass/With space.swift"]))

    def test_a_violation_is_reported_every_time(self):
        self.assertEqual(self.run_script(), (0, self.all))
        self.write("Spotiglass/A.swift", "BAD")
        for _ in range(2):
            code, files = self.run_script()
            self.assertNotEqual(code, 0)
            self.assertEqual(files, ["Spotiglass/A.swift"])

    def test_a_new_configuration_or_tool_checks_everything(self):
        self.run_script()
        self.write(".swift-format", '{"lineLength": 80}')
        self.assertEqual(self.run_script(), (0, self.all))
        self.tool.write_text(STAND_IN + "# newer\n")
        self.assertEqual(self.run_script(), (0, self.all))

    def test_renamed_and_new_files_are_checked(self):
        self.run_script()
        (self.dir / "Spotiglass/A.swift").rename(self.dir / "Spotiglass/B.swift")
        self.write("SpotiglassTests/D.swift", "d")
        self.assertEqual(self.run_script(), (0, ["Spotiglass/B.swift", "SpotiglassTests/D.swift"]))


if __name__ == "__main__":
    unittest.main()
