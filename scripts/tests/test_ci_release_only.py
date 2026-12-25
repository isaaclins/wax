"""A release push skips the latency job, nothing else does (issue #1264).

Merging #1222 (e3221b1ca) ran "Time every interaction" for 24 minutes. The
release commit pushed right after it (991dd65, 0.8.269) changed only the
version and build numbers in project.pbxproj, CHANGELOG.md, the release notes
and the appcast, and ran the same job on the same code for another 25 minutes.

These tests replay both pushes in a scratch repository with the same files
and the same project.pbxproj lines, then check that a code or project change
mixed into a release, a release title on a code change, and every case the
check can't be sure about still get the full run. A release push also needs
the CI run of the commit before it to have passed the latency job: on
2026-12-19 the merge runs of #1210 and #1217 were cancelled with no jobs when
their release pushes arrived, so the release run was the only one that timed
that code. The last class checks the workflow keeps the latency job wired to
the check, and only to it.
"""

import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import ci_release_only  # noqa: E402

SCRIPT = ROOT / "scripts" / "ci_release_only.py"
CI = ROOT / ".github" / "workflows" / "ci.yml"

PROJECT = "Spotiglass.xcodeproj/project.pbxproj"
# The shape of the build settings the release script edits: three targets'
# build numbers, and the app's marketing version in Debug and Release.
PROJECT_TEXT = """// !$*UTF8*$!
{
\tobjects = {
\t\tF0000001 /* Debug */ = {
\t\t\tbuildSettings = {
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tCURRENT_PROJECT_VERSION = @BUILD@;
\t\t\t\tDEVELOPMENT_TEAM = BHAF4L4726;
\t\t\t\tMARKETING_VERSION = @VERSION@;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.isaaclins.spotiglass;
\t\t\t};
\t\t};
\t\tF0000002 /* Release */ = {
\t\t\tbuildSettings = {
\t\t\t\tCURRENT_PROJECT_VERSION = @BUILD@;
\t\t\t\tMARKETING_VERSION = @VERSION@;
\t\t\t\tSWIFT_VERSION = 6.0;
\t\t\t};
\t\t};
\t\tF0000003 /* Helper */ = {
\t\t\tbuildSettings = {
\t\t\t\tCURRENT_PROJECT_VERSION = @BUILD@;
\t\t\t};
\t\t};
\t};
}
"""


def project(version="0.8.268", build=279, extra=""):
    text = PROJECT_TEXT.replace("@BUILD@", str(build)).replace("@VERSION@", version)
    return text.replace("\t\t\t\tSWIFT_VERSION = 6.0;\n", "\t\t\t\tSWIFT_VERSION = 6.0;\n" + extra)


class Repo:
    def __init__(self, path):
        self.path = Path(path)
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.email", "ci@example.com")
        self.git("config", "user.name", "CI")
        self.git("config", "commit.gpgsign", "false")

    def git(self, *args):
        return subprocess.run(
            ["git", *args], cwd=self.path, check=True, capture_output=True, text=True
        ).stdout.strip()

    def write(self, path, text):
        full = self.path / path
        full.parent.mkdir(parents=True, exist_ok=True)
        full.write_text(text)

    def commit(self, message, files=None, remove=()):
        for path, text in (files or {}).items():
            self.write(path, text)
        for path in remove:
            self.git("rm", "-q", path)
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", message)
        return self.git("rev-parse", "HEAD")


LATENCY = "Interaction latency (Release)"


def jobs(*rows):
    """The `jobs` answer of the GitHub API for one run, as (name, status, conclusion) rows."""
    return {
        "total_count": len(rows),
        "jobs": [{"name": name, "status": status, "conclusion": conclusion} for name, status, conclusion in rows],
    }


# The real runs on main (actions/runs/<id>/jobs, trimmed to the fields the script reads).
# e3221b1ca, the merge of #1222 (run 50522717598): latency passed.
MERGE_1222_RUN = jobs(
    ("Static audits", "completed", "success"),
    ("Unit tests and coverage gate", "completed", "success"),
    ("Format check", "completed", "success"),
    (LATENCY, "completed", "success"),
)
# 08cf320b5, the merge of #1210 (run 50487833321): cancelled while it waited
# behind the run before it, when the release push of 0.8.266 arrived.
MERGE_1210_RUN = jobs()
# 9586e3a09, the merge of #1208 (run 50484000046): the unit tests failed, latency passed.
MERGE_1208_RUN = jobs(
    ("Format check", "completed", "success"),
    ("Unit tests and coverage gate", "completed", "failure"),
    ("Static audits", "completed", "success"),
    (LATENCY, "completed", "success"),
)


def release_files(version="0.8.269", build=280, changelog="- Helper fix (#1222)\n"):
    return {
        PROJECT: project(version, build),
        "CHANGELOG.md": f"# Changelog\n\n## {version}\n{changelog}\n## 0.8.268\n- Earlier\n",
        "docs/appcast.xml": f"<rss><item><title>{version}</title><build>{build}</build></item></rss>\n",
        f"docs/release-notes/v{version}.md": f"## Fixed and changed\n{changelog}",
    }


class ReleasePushes(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = Repo(self.tmp.name)
        # Outside the repository, so `git add -A` never picks it up.
        self.run_dir = tempfile.TemporaryDirectory()
        self.start = self.repo.commit(
            "release: 0.8.268",
            {
                PROJECT: project(),
                "CHANGELOG.md": "# Changelog\n\n## 0.8.268\n- Earlier\n",
                "docs/appcast.xml": "<rss><item><title>0.8.268</title><build>279</build></item></rss>\n",
                "docs/release-notes/v0.8.268.md": "## Fixed and changed\n- Earlier\n",
                "Spotiglass/Playback/EqualizerPrivilegedHelperIdentity.swift": "let identity = 1\n",
                "SpotiglassEQPrivilegedHelper/main.swift": "print(1)\n",
            },
        )
        # e3221b1ca: the merge of #1222, code and tests only.
        self.merge = self.repo.commit(
            "Merge pull request #1222 from isaaclins/fix/eq-helper-finds-its-app",
            {
                "Spotiglass/Playback/EqualizerPrivilegedHelperIdentity.swift": "let identity = 2\n",
                "SpotiglassEQPrivilegedHelper/main.swift": "print(2)\n",
                "SpotiglassTests/LegacyEqualizerDriverTests.swift": "// test\n",
            },
        )

    def tearDown(self):
        self.tmp.cleanup()
        self.run_dir.cleanup()

    def classify(self, before, after):
        cwd = os.getcwd()
        os.chdir(self.repo.path)
        try:
            return ci_release_only.classify(before, after)
        finally:
            os.chdir(cwd)

    def run_script(self, before, after, before_run=MERGE_1222_RUN):
        """The script's answer, given the job list of the CI run on `before` (None: no file)."""
        jobs_file = Path(self.run_dir.name) / "before-jobs.json"
        jobs_file.unlink(missing_ok=True)
        if isinstance(before_run, str):
            jobs_file.write_text(before_run)
        elif before_run is not None:
            jobs_file.write_text(json.dumps(before_run))
        result = subprocess.run(
            [sys.executable, str(SCRIPT), before, after, str(jobs_file)],
            cwd=self.repo.path,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def test_release_commit_991dd65_skips_the_latency_job(self):
        release = self.repo.commit("release: 0.8.269", release_files())
        self.assertEqual(self.run_script(self.merge, release), "release_only=true")

    def test_a_release_after_a_cancelled_merge_run_runs_everything(self):
        # 0.8.266 after #1210: the merge's run never started, so the release
        # run is the only one that times this code.
        release = self.repo.commit("release: 0.8.269", release_files())
        self.assertEqual(self.run_script(self.merge, release, MERGE_1210_RUN), "release_only=false")

    def test_a_release_after_a_failed_latency_job_runs_everything(self):
        release = self.repo.commit("release: 0.8.269", release_files())
        failed = jobs(("Static audits", "completed", "success"), (LATENCY, "completed", "failure"))
        self.assertEqual(self.run_script(self.merge, release, failed), "release_only=false")

    def test_a_release_needs_the_latency_job_itself_to_have_passed(self):
        release = self.repo.commit("release: 0.8.269", release_files())
        # Another job failing on the merge (#1208's unit tests) is that job's
        # own red run; it doesn't stop the release skipping latency.
        self.assertEqual(self.run_script(self.merge, release, MERGE_1208_RUN), "release_only=true")
        others = {
            "skipped (a release before it)": jobs((LATENCY, "completed", "skipped")),
            "cancelled": jobs((LATENCY, "completed", "cancelled")),
            "timed out": jobs((LATENCY, "completed", "timed_out")),
            "still running": jobs((LATENCY, "in_progress", None)),
            "two latency jobs, one failed": jobs((LATENCY, "completed", "success"), (LATENCY, "completed", "failure")),
            "only other jobs": jobs(("Static audits", "completed", "success")),
        }
        for name, before_run in others.items():
            with self.subTest(name):
                self.assertEqual(self.run_script(self.merge, release, before_run), "release_only=false")

    def test_a_release_without_a_readable_run_runs_everything(self):
        release = self.repo.commit("release: 0.8.269", release_files())
        for name, before_run in {
            "no file (no run, API error)": None,
            "empty file": "",
            "not JSON": "<html>rate limited</html>",
            "no jobs key": json.dumps({"message": "Not Found"}),
            "jobs not a list": json.dumps({"jobs": "none"}),
            "a job that isn't an object": json.dumps({"jobs": ["Interaction latency (Release)"]}),
        }.items():
            with self.subTest(name):
                self.assertEqual(self.run_script(self.merge, release, before_run), "release_only=false")

    def test_merge_e3221b1_still_runs_everything(self):
        self.assertEqual(self.run_script(self.start, self.merge), "release_only=false")

    def test_merge_and_release_in_one_push_runs_everything(self):
        release = self.repo.commit("release: 0.8.269", release_files())
        self.assertEqual(self.run_script(self.start, release), "release_only=false")

    def test_release_with_a_swift_change_mixed_in_runs_everything(self):
        files = release_files()
        files["Spotiglass/Views/PlayerBar.swift"] = "struct PlayerBar {}\n"
        release = self.repo.commit("release: 0.8.269", files)
        release_only, reason = self.classify(self.merge, release)
        self.assertFalse(release_only)
        self.assertIn("Spotiglass/Views/PlayerBar.swift", reason)

    def test_release_title_on_a_code_change_runs_everything(self):
        code = self.repo.commit(
            "release: 0.8.269",
            {"Spotiglass/Playback/EqualizerPrivilegedHelperIdentity.swift": "let identity = 3\n"},
        )
        self.assertEqual(self.run_script(self.merge, code), "release_only=false")

    def test_project_setting_mixed_into_a_release_runs_everything(self):
        files = release_files()
        files[PROJECT] = project("0.8.269", 280, extra="\t\t\t\tSWIFT_STRICT_CONCURRENCY = complete;\n")
        release = self.repo.commit("release: 0.8.269", files)
        release_only, reason = self.classify(self.merge, release)
        self.assertFalse(release_only)
        self.assertIn(PROJECT, reason)

    def test_dropping_a_version_setting_runs_everything(self):
        files = release_files()
        # The helper target's build number goes away; the other lines still look like a release.
        files[PROJECT] = project("0.8.269", 280).replace(
            "\t\t\t\tCURRENT_PROJECT_VERSION = 280;\n\t\t\t};\n\t\t};\n\t};", "\t\t\t};\n\t\t};\n\t};"
        )
        self.assertNotEqual(files[PROJECT], project("0.8.269", 280))
        release = self.repo.commit("release: 0.8.269", files)
        self.assertEqual(self.run_script(self.merge, release), "release_only=false")

    def test_a_version_setting_moved_to_another_target_runs_everything(self):
        # Same keys and counts as a real bump, but the app Debug config's
        # MARKETING_VERSION now sits in the helper target.
        files = release_files()
        text = project("0.8.269", 280)
        text = text.replace("\t\t\t\tMARKETING_VERSION = 0.8.269;\n", "", 1)
        text = text.replace(
            "\t\t\t\tCURRENT_PROJECT_VERSION = 280;\n\t\t\t};\n\t\t};\n\t};",
            "\t\t\t\tCURRENT_PROJECT_VERSION = 280;\n\t\t\t\tMARKETING_VERSION = 0.8.269;\n\t\t\t};\n\t\t};\n\t};",
        )
        self.assertEqual(text.count("MARKETING_VERSION"), project().count("MARKETING_VERSION"))
        files[PROJECT] = text
        release = self.repo.commit("release: 0.8.269", files)
        self.assertEqual(self.run_script(self.merge, release), "release_only=false")

    def test_a_malformed_version_runs_everything(self):
        for version, build in (("0..270", 280), ("0.8.269-beta", 280), ("0.8.269", "280a"), ("", 280), ("#", 280), ("0.8.269", "#")):
            with self.subTest(version=version, build=build):
                files = release_files()
                files[PROJECT] = project(version, build)
                release = self.repo.commit("release: 0.8.269", files)
                self.assertEqual(self.run_script(self.merge, release), "release_only=false")
                self.repo.git("reset", "-q", "--hard", self.merge)

    def test_a_script_or_workflow_change_runs_everything(self):
        for path in ("scripts/latency-test.sh", ".github/workflows/ci.yml", "Makefile", "docs/latency.md"):
            with self.subTest(path=path):
                files = release_files()
                files[path] = f"changed {path}\n"
                release = self.repo.commit("release: 0.8.269", files)
                self.assertEqual(self.run_script(self.merge, release), "release_only=false")
                self.repo.git("reset", "-q", "--hard", self.merge)

    def test_a_file_moved_out_of_the_release_notes_runs_everything(self):
        (self.repo.path / "Spotiglass/Resources").mkdir(parents=True)
        self.repo.git("mv", "docs/release-notes/v0.8.268.md", "Spotiglass/Resources/notes.md")
        moved = self.repo.commit("release: 0.8.269")
        self.assertEqual(self.run_script(self.merge, moved), "release_only=false")

    def test_deleting_the_appcast_runs_everything(self):
        gone = self.repo.commit("release: 0.8.269", remove=["docs/appcast.xml"])
        self.assertEqual(self.run_script(self.merge, gone), "release_only=false")

    def test_a_push_that_changes_nothing_runs_everything(self):
        empty = self.repo.commit("release: 0.8.269")
        self.assertEqual(self.run_script(self.merge, empty), "release_only=false")

    def test_cases_it_cannot_be_sure_about_run_everything(self):
        release = self.repo.commit("release: 0.8.269", release_files())
        cases = {
            "new branch": ("0" * 40, release),
            "no before": ("", release),
            "unknown commit": ("1234567890abcdef1234567890abcdef12345678", release),
            "force push": (release, self.merge),
        }
        for name, (before, after) in cases.items():
            with self.subTest(name):
                self.assertEqual(self.run_script(before, after), "release_only=false")

    def test_outside_a_repository_it_runs_everything(self):
        with tempfile.TemporaryDirectory() as empty:
            jobs_file = Path(self.run_dir.name) / "before-jobs.json"
            jobs_file.write_text(json.dumps(MERGE_1222_RUN))
            result = subprocess.run(
                [sys.executable, str(SCRIPT), self.merge, self.start, str(jobs_file)],
                cwd=empty,
                capture_output=True,
                text=True,
            )
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout.strip(), "release_only=false")
        self.assertIn("can't read", result.stderr)

    def test_wrong_arguments_run_everything(self):
        self.assertEqual(self.run_script(self.merge, "").splitlines()[-1], "release_only=false")
        release = self.repo.commit("release: 0.8.269", release_files())
        # Without the job list, even a real release push gets the full run.
        result = subprocess.run(
            [sys.executable, str(SCRIPT), self.merge, release], cwd=self.repo.path, capture_output=True, text=True
        )
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout.strip(), "release_only=false")


class RealHistory(unittest.TestCase):
    """The real pair, when this checkout has it (the static audits' shallow one doesn't)."""

    RELEASE = "991dd656947c18f280f00d04d281cc2c9823d1ba"

    def setUp(self):
        for sha in (self.RELEASE, f"{self.RELEASE}^"):
            present = subprocess.run(
                ["git", "cat-file", "-e", f"{sha}^{{commit}}"], cwd=ROOT, capture_output=True
            )
            if present.returncode != 0:
                self.skipTest("this checkout doesn't have the history of 0.8.269")

    def classify(self, before, after):
        cwd = os.getcwd()
        os.chdir(ROOT)
        try:
            return ci_release_only.classify(before, after)
        finally:
            os.chdir(cwd)

    def test_the_real_release_push_is_release_only(self):
        self.assertEqual(self.classify(f"{self.RELEASE}^", self.RELEASE)[0], True)

    def test_the_real_merge_push_is_not(self):
        self.assertEqual(self.classify(f"{self.RELEASE}^^", f"{self.RELEASE}^")[0], False)

    def test_the_real_project_with_a_moved_version_setting_is_not_version_only(self):
        # From 0.8.269, bump every value to 0.8.270 (281), then move the app
        # Debug config's MARKETING_VERSION into the helper's Debug config.
        before = subprocess.run(
            ["git", "show", f"{self.RELEASE}:{PROJECT}"], cwd=ROOT, check=True, capture_output=True, text=True
        ).stdout
        bumped = before.replace("MARKETING_VERSION = 0.8.269;", "MARKETING_VERSION = 0.8.270;")
        bumped = bumped.replace("CURRENT_PROJECT_VERSION = 280;", "CURRENT_PROJECT_VERSION = 281;")
        self.assertTrue(ci_release_only.project_change_is_version_only(before, bumped))
        lines = bumped.split("\n")
        marketing = next(i for i, line in enumerate(lines) if line.strip().startswith("MARKETING_VERSION ="))
        helper = next(i for i, line in enumerate(lines) if line.strip().startswith("CURRENT_PROJECT_VERSION ="))
        self.assertLess(helper, marketing)
        moved_line = lines.pop(marketing)
        lines.insert(helper + 1, moved_line)
        moved = "\n".join(lines)
        self.assertFalse(ci_release_only.project_change_is_version_only(before, moved))
        self.assertFalse(
            ci_release_only.project_change_is_version_only(
                before, bumped.replace("MARKETING_VERSION = 0.8.270;", "MARKETING_VERSION = 0..270;", 1)
            )
        )
        # A value set to the placeholder an earlier version of this check blanked values to.
        for setting, value in (("MARKETING_VERSION", "0.8.270"), ("CURRENT_PROJECT_VERSION", "281")):
            with self.subTest(setting=setting):
                self.assertFalse(
                    ci_release_only.project_change_is_version_only(
                        before, bumped.replace(f"{setting} = {value};", f"{setting} = #;", 1)
                    )
                )


def job_block(text, job):
    match = re.search(rf"^  {re.escape(job)}:\n(.*?)(?=^  [\w-]+:\n|\Z)", text, re.S | re.M)
    if not match:
        raise AssertionError(f"ci.yml has no `{job}` job")
    return match.group(1)


class Workflow(unittest.TestCase):
    def setUp(self):
        self.text = CI.read_text()

    def test_the_check_runs_on_pushes_only_and_reads_the_push_range(self):
        block = job_block(self.text, "release-check")
        self.assertIn("if: github.event_name == 'push'", block)
        self.assertIn("fetch-depth: 0", block)
        self.assertIn("${{ github.event.before }}", block)
        self.assertIn("scripts/ci_release_only.py", block)
        self.assertIn('>> "$GITHUB_OUTPUT"', block)

    def test_the_check_reads_the_run_on_the_commit_before_the_push(self):
        block = job_block(self.text, "release-check")
        self.assertIn("actions: read", block)
        self.assertIn("contents: read", block)
        self.assertIn("actions/workflows/ci.yml/runs?head_sha=$BEFORE&event=push", block)
        self.assertIn('"$RUNNER_TEMP/before-jobs.json"', block)
        self.assertIn(
            'scripts/ci_release_only.py "$BEFORE" "$AFTER" "$RUNNER_TEMP/before-jobs.json"', block
        )
        # The job's name in ci.yml is the one the script looks for.
        self.assertEqual(ci_release_only.LATENCY_JOB, LATENCY)
        self.assertIn(f"name: {LATENCY}", job_block(self.text, "latency"))

    def test_runs_on_main_wait_for_each_other(self):
        # The check reads the run on the commit before the push as finished:
        # that holds only while runs on main share a group and aren't cancelled.
        self.assertIn("group: ci-${{ github.ref }}", self.text)
        self.assertIn("cancel-in-progress: ${{ github.ref != 'refs/heads/main' }}", self.text)

    def test_the_latency_jobs_skip_only_on_a_proved_release(self):
        for job in ("latency-probe", "release-test-bundle", "latency"):
            with self.subTest(job=job):
                block = job_block(self.text, job)
                self.assertRegex(block, r"needs: (release-check\n|\[release-check, )")
                condition = re.search(r"if: >-\n((?:\s{6}.*\n)+)", block)
                self.assertIsNotNone(condition, f"the {job} job lost its condition")
                condition = " ".join(condition.group(1).split())
                # A skipped or failed check must not skip latency: without !cancelled()
                # the job would be skipped with it on pull requests and manual runs.
                self.assertTrue(condition.startswith("!cancelled()"), condition)
                self.assertIn("needs.release-check.outputs.release_only != 'true'", condition)
                self.assertIn(
                    "github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name != github.repository",
                    condition,
                )

    def test_the_latency_result_needs_the_probe_and_the_release_bundle(self):
        # The release check trusts the job named LATENCY alone, so that one may be
        # green only when both parts passed: not failed, cancelled or skipped.
        self.assertIn("./scripts/latency-test.sh --ci", job_block(self.text, "latency-probe"))
        self.assertIn(
            "make test-speed SPEED_ACTION=build-for-testing", job_block(self.text, "release-test-bundle")
        )
        block = job_block(self.text, "latency")
        self.assertIn("needs: [release-check, latency-probe, release-test-bundle]", block)
        self.assertIn("PROBE: ${{ needs.latency-probe.result }}", block)
        self.assertIn("BUNDLE: ${{ needs.release-test-bundle.result }}", block)
        script = block.split("run: |\n", 1)[1]
        for probe in ("success", "failure", "cancelled", "skipped", ""):
            for bundle in ("success", "failure", "cancelled", "skipped", ""):
                with self.subTest(probe=probe, bundle=bundle):
                    result = subprocess.run(
                        ["bash", "-e", "-c", script],
                        env={**os.environ, "PROBE": probe, "BUNDLE": bundle},
                        capture_output=True,
                    )
                    self.assertEqual(result.returncode == 0, probe == bundle == "success")

    def test_no_other_job_depends_on_the_check(self):
        for job in ("static-checks", "format", "test"):
            with self.subTest(job=job):
                block = job_block(self.text, job)
                self.assertNotIn("release-check", block)
                self.assertNotIn("release_only", block)

    def test_no_job_reads_the_commit_title(self):
        self.assertNotIn("head_commit.message", self.text)
        self.assertNotIn("[skip", self.text)


if __name__ == "__main__":
    unittest.main()
