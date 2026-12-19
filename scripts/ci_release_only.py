#!/usr/bin/env python3
"""Tell CI whether a push to main only records a release (issue #1264).

`scripts/sparkle-release.sh` publishes a release from code main already
checked, then pushes one commit that changes nothing but the version and
build numbers in project.pbxproj, CHANGELOG.md, the release notes and the
appcast. That push used to repeat the 25 minute latency job on the same code.

Usage: ci_release_only.py <before-sha> <after-sha>

Prints `release_only=true` only when every file the push changes is one of
those, and project.pbxproj reads the same before and after once each
well-formed MARKETING_VERSION (X.Y.Z) and CURRENT_PROJECT_VERSION (a number)
value is blanked in place: a version setting that moves to another target,
appears, disappears or gets a malformed value is a project change. The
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
# Only well-formed values are blanked, in place, so a key that moves, appears,
# disappears or gets a malformed value still differs.
VERSION_VALUE = re.compile(
    r"^(\t*MARKETING_VERSION = )\d+\.\d+\.\d+;$|^(\t*CURRENT_PROJECT_VERSION = )\d+;$", re.M
)
NO_COMMIT = re.compile(r"^0+$")


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout


def changed_files(before, after):
    """(status, path) per changed file, renames split into a delete and an add."""
    out = git("diff", "--name-status", "--no-renames", "-z", before, after)
    parts = out.split("\0")
    return [(parts[i], parts[i + 1]) for i in range(0, len(parts) - 1, 2)]


def without_versions(text):
    return VERSION_VALUE.sub(lambda m: (m.group(1) or m.group(2)) + "#;", text)


def project_change_is_version_only(before_text, after_text):
    """The files differ, and are the same once each well-formed version value is blanked."""
    return before_text != after_text and without_versions(before_text) == without_versions(after_text)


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
