#!/usr/bin/env python3
"""Tell CI whether a push to main only records a release (issue #1264).

`scripts/sparkle-release.sh` publishes a release from code main already
checked, then pushes one commit that changes nothing but the version and
build numbers in project.pbxproj, CHANGELOG.md, the release notes and the
appcast. That push used to repeat the 25 minute latency job on the same code.

Usage: ci_release_only.py <before-sha> <after-sha> <jobs-of-before.json>

The third argument is the GitHub API's job list of the CI run on <before>
(`actions/runs/<id>/jobs`). Skipping is only safe when that run really timed
the code: on main a waiting run is cancelled when a newer push arrives (the
merges of #1210 and #1217 were, with no jobs at all), and a failed latency
job there must not turn green behind a release push.

Prints `release_only=true` only when that run's latency job passed, every
file the push changes is one of those, and every line project.pbxproj changes is a well-formed MARKETING_VERSION
(X.Y.Z) or CURRENT_PROJECT_VERSION (a number) on both sides, in place: a version setting that moves to another target,
appears, disappears or gets a malformed value is a project change. The
commit message is never looked at, so a release title can't hide a change.
Anything else, and anything this can't tell for sure (a new branch, a force
push, a commit it can't read, a git error), prints `release_only=false`, so
the full check runs. A missing or unreadable job list, a run with no latency
job, or one that didn't pass (failed, cancelled, skipped) also prints false.
It always exits 0: a failure here must never skip a check.
"""

import json
import re
import subprocess
import sys

PROJECT = "Spotiglass.xcodeproj/project.pbxproj"
# Changed by the release script and read by nothing that is built or tested.
RELEASE_FILES = {"CHANGELOG.md", "docs/appcast.xml"}
RELEASE_NOTES = re.compile(r"^docs/release-notes/v\d+\.\d+\.\d+\.md$")
# A line the release script may change: a well-formed version or build number.
VERSION_LINE = re.compile(r"^(\t*MARKETING_VERSION = )\d+\.\d+\.\d+;$|^(\t*CURRENT_PROJECT_VERSION = )\d+;$")
NO_COMMIT = re.compile(r"^0+$")
# The job in ci.yml a release push may skip.
LATENCY_JOB = "Interaction latency (Release)"


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout


def changed_files(before, after):
    """(status, path) per changed file, renames split into a delete and an add."""
    out = git("diff", "--name-status", "--no-renames", "-z", before, after)
    parts = out.split("\0")
    return [(parts[i], parts[i + 1]) for i in range(0, len(parts) - 1, 2)]


def project_change_is_version_only(before_text, after_text):
    """The files differ only in lines that are a well-formed version or build number on both
    sides, with the same setting at the same place, so a setting that moves, appears,
    disappears or gets a malformed value is a project change."""
    if before_text == after_text:
        return False
    before_lines, after_lines = before_text.split("\n"), after_text.split("\n")
    if len(before_lines) != len(after_lines):
        return False
    for old, new in zip(before_lines, after_lines):
        if old == new:
            continue
        old_match, new_match = VERSION_LINE.match(old), VERSION_LINE.match(new)
        if not (old_match and new_match):
            return False
        if (old_match.group(1) or old_match.group(2)) != (new_match.group(1) or new_match.group(2)):
            return False
    return True


def latency_passed(jobs_path):
    """(passed, reason) from the job list of the CI run on the commit before the push."""
    try:
        with open(jobs_path, encoding="utf-8") as handle:
            jobs = json.load(handle)["jobs"]
    except (OSError, ValueError, KeyError, TypeError) as error:
        return False, f"can't read the CI run of the commit before the push ({error})"
    latency = [job for job in jobs if isinstance(job, dict) and job.get("name") == LATENCY_JOB]
    if not latency:
        return False, f"the CI run of the commit before the push has no '{LATENCY_JOB}' job (cancelled?)"
    if any(job.get("status") != "completed" or job.get("conclusion") != "success" for job in latency):
        states = ", ".join(f"{job.get('status')}/{job.get('conclusion')}" for job in latency)
        return False, f"'{LATENCY_JOB}' didn't pass on the commit before the push ({states})"
    return True, "the CI run of the commit before the push passed the latency job"


def classify(before, after):
    """(release_only, reason)."""
    if not before or NO_COMMIT.match(before):
        return False, "no earlier commit to compare with (new branch)"
    try:
        git("cat-file", "-e", f"{before}^{{commit}}")
        git("cat-file", "-e", f"{after}^{{commit}}")
    except subprocess.CalledProcessError:
        return False, f"can't read {before} or {after}"
    if subprocess.run(["git", "merge-base", "--is-ancestor", before, after]).returncode != 0:
        return False, f"{after} doesn't build on {before} (force push)"
    try:
        files = changed_files(before, after)
    except subprocess.CalledProcessError as error:
        return False, f"git diff failed: {error.stderr.strip()}"
    if not files:
        return False, "the push changes no files"
    for status, path in files:
        if path in RELEASE_FILES and status == "M":
            continue
        if RELEASE_NOTES.match(path) and status in ("A", "M"):
            continue
        if path == PROJECT and status == "M":
            try:
                old_project = git("show", f"{before}:{PROJECT}")
                new_project = git("show", f"{after}:{PROJECT}")
            except subprocess.CalledProcessError as error:
                return False, f"git show failed: {error.stderr.strip()}"
            if project_change_is_version_only(old_project, new_project):
                continue
            return False, f"{PROJECT} changes more than the version and build numbers"
        return False, f"{path} ({status}) is not a release file"
    return True, "only the version, build numbers, release notes, changelog and appcast changed"


def main(argv):
    if len(argv) != 4:
        print("usage: ci_release_only.py <before-sha> <after-sha> <jobs-of-before.json>", file=sys.stderr)
        print("release_only=false")
        return 0
    try:
        release_only, reason = classify(argv[1], argv[2])
        if release_only:
            release_only, timed = latency_passed(argv[3])
            reason = f"{reason}, and {timed}" if release_only else timed
    except Exception as error:  # noqa: BLE001 - anything unexpected means run everything
        release_only, reason = False, f"couldn't tell: {error}"
    print(f"{'Release only' if release_only else 'Full check'}: {reason}", file=sys.stderr)
    print(f"release_only={'true' if release_only else 'false'}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
