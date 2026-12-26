"""scripts/run-script-tests.py runs every test it finds and fails when one fails, doesn't load,
takes its process down or goes missing."""
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "run-script-tests.py"
CI = ROOT / ".github" / "workflows" / "ci.yml"


class RunScriptTests(unittest.TestCase):
    def run_on(self, *options, **files):
        with tempfile.TemporaryDirectory() as folder:
            for name, text in files.items():
                (Path(folder) / f"{name}.py").write_text("import os, unittest\n" + textwrap.dedent(text))
            result = subprocess.run(
                [sys.executable, str(SCRIPT), "--jobs", "2", "--directory", folder, *options],
                capture_output=True, text=True, timeout=60,
            )
        return result.returncode, result.stdout + result.stderr

    PASSING = """
        class A(unittest.TestCase):
            def test_one(self): pass
            def test_two(self): pass
            @unittest.skip("not here")
            def test_three(self): pass
    """

    def test_every_test_runs_and_skips_are_counted(self):
        code, output = self.run_on(test_a=self.PASSING, test_b=self.PASSING)
        self.assertEqual(code, 0, output)
        self.assertIn("ran 6 of 6 tests (2 skipped)", output)

    def test_one_failing_test_fails_the_run_and_is_named(self):
        code, output = self.run_on(test_a=self.PASSING, test_b="""
            class B(unittest.TestCase):
                def test_wrong(self): self.assertEqual(1, 2)
        """)
        self.assertEqual(code, 1, output)
        self.assertIn("test_wrong", output)
        self.assertIn("1 != 2", output)

    def test_a_file_that_does_not_load_fails_the_run(self):
        code, output = self.run_on(test_a=self.PASSING, test_b="import no_such_module_here\n")
        self.assertEqual(code, 1, output)
        self.assertIn("no_such_module_here", output)

    def test_a_test_that_ends_its_process_fails_the_run(self):
        code, output = self.run_on(test_a="""
            class A(unittest.TestCase):
                def test_exit(self): os._exit(0)
        """)
        self.assertEqual(code, 1, output)
        self.assertIn("a test process died", output)
        self.assertIn("test_a.A.test_exit", output)

    def test_a_test_that_hangs_fails_the_run_and_is_named(self):
        code, output = self.run_on("--limit", "3", test_a=self.PASSING, test_b="""
            import time
            class B(unittest.TestCase):
                def test_stuck(self): time.sleep(300)
        """)
        self.assertEqual(code, 1, output)
        self.assertIn("not done after 3 s", output)
        self.assertIn("test_b.B.test_stuck", output)

    def test_no_tests_at_all_fails_the_run(self):
        code, output = self.run_on(helper="")
        self.assertEqual(code, 1, output)

    def test_tests_that_share_a_class_setup_stay_together_and_in_order(self):
        code, output = self.run_on(test_a="""
            class Shared(unittest.TestCase):
                @classmethod
                def setUpClass(cls): cls.seen = []
                def test_1(self): self.seen.append(1)
                def test_2(self): self.assertEqual(self.seen, [1])
        """)
        self.assertEqual(code, 0, output)

    def test_ci_runs_the_script_tests_through_it(self):
        self.assertIn("run: python3 scripts/run-script-tests.py\n", CI.read_text())


if __name__ == "__main__":
    unittest.main()
