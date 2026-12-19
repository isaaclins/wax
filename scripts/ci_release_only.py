#!/usr/bin/env python3
"""Tell CI whether a push to main only records a release (issue #1264).

`scripts/sparkle-release.sh` publishes a release from code main already
checked, then pushes one commit that changes nothing but the version and
build numbers in project.pbxproj, CHANGELOG.md, the release notes and the
appcast. That push used to repeat the 25 minute latency job on the same code.

Usage: ci_release_only.py <before-sha> <after-sha>

Prints `release_only=true` only when every file the push changes is one of
those, and every changed line of project.pbxproj is a MARKETING_VERSION or
CURRENT_PROJECT_VERSION value that was replaced, not added or dropped. The
commit message is never looked at, so a release title can't hide a change.
Anything else, and anything this can't tell for sure (a new branch, a force
push, a commit it can't read, a git error), prints `release_only=false`, so
the full check runs. It always exits 0: a failure here must never skip a check.
"""

import re
import subprocess
import sys

PROJECT = "Spotiglass.xcodeproj/project.pbxproj"
# Changed by the release script and read by nothing that is built or tested.
RELEASE_FILES = {"CHANGELOG.md", "docs/appcast.xml"}
RELEASE_NOTES = re.compile(r"^docs/release-notes/v\d+\.\d+\.\d+\.md$")
VERSION_LINE = re.compile(r"^[+-]\t*(MARKETING_VERSION|CURRENT_PROJECT_VERSION) = [0-9][0-9.]*;$")
NO_COMMIT = re.compile(r"^0+$")


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout


def changed_files(before, after):
    """(status, path) per changed file, renames split into a delete and an add."""
    out = git("diff", "--name-status", "--no-renames", "-z", before, after)
    parts = out.split("\0")
    return [(parts[i], parts[i + 1]) for i in range(0, len(parts) - 1, 2)]


def project_change_is_version_only(diff_text):
    """Each changed line sets a version, and each key is replaced, never added or dropped."""
    removed, added = {}, {}
    for line in diff_text.splitlines():
        if line.startswith(("+++", "---")) or not line.startswith(("+", "-")):
            continue
        match = VERSION_LINE.match(line)
        if not match:
            return False
        side = added if line.startswith("+") else removed
        side[match.group(1)] = side.get(match.group(1), 0) + 1
    return bool(added) and added == removed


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
                project_diff = git("diff", "-U0", before, after, "--", PROJECT)
            except subprocess.CalledProcessError as error:
                return False, f"git diff failed: {error.stderr.strip()}"
            if project_change_is_version_only(project_diff):
                continue
            return False, f"{PROJECT} changes more than the version and build numbers"
        return False, f"{path} ({status}) is not a release file"
    return True, "only the version, build numbers, release notes, changelog and appcast changed"


def main(argv):
    if len(argv) != 3:
        print("usage: ci_release_only.py <before-sha> <after-sha>", file=sys.stderr)
        print("release_only=false")
        return 0
    try:
        release_only, reason = classify(argv[1], argv[2])
    except Exception as error:  # noqa: BLE001 - anything unexpected means run everything
        release_only, reason = False, f"couldn't tell: {error}"
    print(f"{'Release only' if release_only else 'Full check'}: {reason}", file=sys.stderr)
    print(f"release_only={'true' if release_only else 'false'}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
