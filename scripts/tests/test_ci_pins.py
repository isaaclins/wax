"""CI pins stay checkable (issue #659).

Since #649 every action in .github/workflows is pinned to a commit SHA, and
nothing told me when those pins went stale: there was no
.github/dependabot.yml, and Dependabot alerts only covered the Swift packages.
These tests fail when the update check goes missing again, when a pin is
written in a form Dependabot can't update (a tag, or a SHA without its
`# vX.Y.Z` comment), and when the hand-bumped Xcode pin drifts between the
workflows or from the step names and docs that state it.
"""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = sorted((ROOT / ".github" / "workflows").glob("*.yml"))
DEPENDABOT = ROOT / ".github" / "dependabot.yml"
CI_DOC = ROOT / "docs" / "ci-and-releases.md"

USES = re.compile(r"^\s*(?:-\s*)?uses:\s*(\S+)(.*)$")
PINNED = re.compile(r"^[\w.-]+/[\w./-]+@[0-9a-f]{40}$")
VERSION_COMMENT = re.compile(r"^\s*#\s*v\d+(\.\d+)*\s*$")
# Any value in either quote style, so a bump written as "26.7" or a switch to
# latest-stable still counts as a version that has to agree with the others.
XCODE_VERSION = re.compile(r"""xcode-version:\s*['"]?([^'"\s#]+)""")
XCODE_STEP = re.compile(r"name:\s*Select Xcode\s+([\d.]+)")


def uses_lines():
    for path in WORKFLOWS:
        for number, line in enumerate(path.read_text().splitlines(), 1):
            match = USES.match(line)
            if match:
                yield f"{path.name}:{number}", match.group(1), match.group(2)


def dependabot_updates(text):
    """The `updates:` entries as dicts of their scalar keys plus nested lines.

    Parsed by hand so the static audits need nothing beyond the standard
    library on the Linux runner.
    """
    entries, current = [], None
    for raw in text.splitlines():
        line = raw.split("#", 1)[0].rstrip()
        if not line.strip():
            continue
        stripped = line.strip()
        if stripped.startswith("- package-ecosystem:"):
            current = {"package-ecosystem": stripped.split(":", 1)[1].strip(), "_lines": []}
            entries.append(current)
        elif current is not None:
            current["_lines"].append(stripped)
    return entries


class DependabotCoversActions(unittest.TestCase):
    def test_config_exists(self):
        self.assertTrue(DEPENDABOT.is_file(), "the pinned actions have no update check: .github/dependabot.yml is missing")

    def test_github_actions_monthly_and_grouped(self):
        entries = [e for e in dependabot_updates(DEPENDABOT.read_text()) if e["package-ecosystem"] == "github-actions"]
        self.assertEqual(len(entries), 1, "expected one github-actions entry in .github/dependabot.yml")
        lines = entries[0]["_lines"]
        self.assertIn("directory: /", lines)
        self.assertIn("interval: monthly", lines)
        # One grouped pull request for every action, not one per action.
        self.assertIn("groups:", lines)
        self.assertIn('- "*"', lines)


class PinsAreUpdatable(unittest.TestCase):
    def test_workflows_found(self):
        self.assertTrue(WORKFLOWS)

    def test_every_action_is_a_sha_with_its_version(self):
        problems = []
        for where, ref, rest in uses_lines():
            if ref.startswith("./") or ref.startswith("docker://"):
                continue
            if not PINNED.match(ref):
                problems.append(f"{where}: {ref} is not pinned to a full commit SHA")
            elif not VERSION_COMMENT.match(rest):
                problems.append(f"{where}: {ref} has no `# vX.Y.Z` comment, so Dependabot can't tell its version")
        self.assertEqual(problems, [], "\n".join(problems))

    def test_rejects_the_forms_dependabot_cannot_follow(self):
        self.assertIsNone(PINNED.match("actions/checkout@v4"))
        self.assertIsNone(VERSION_COMMENT.match(""))
        self.assertIsNotNone(PINNED.match("actions/checkout@11d5960a326750d5838078e36cf38b85af677262"))
        self.assertIsNotNone(VERSION_COMMENT.match(" # v4.4.0"))


class XcodePinAgrees(unittest.TestCase):
    def test_one_xcode_version_everywhere(self):
        versions, step_names = set(), set()
        for path in WORKFLOWS:
            text = path.read_text()
            versions.update(XCODE_VERSION.findall(text))
            step_names.update(XCODE_STEP.findall(text))
        self.assertEqual(len(versions), 1, f"workflows select different Xcode versions: {sorted(versions)}")
        version = versions.pop()
        # setup-xcode reads 27.3 as any 27.3.x and would move to a newer patch by itself (#1484).
        self.assertRegex(version, r"^\d+\.\d+\.\d+$", "pin all three parts of the Xcode version")
        self.assertEqual(step_names, {version}, "a 'Select Xcode' step name disagrees with its xcode-version")
        doc = CI_DOC.read_text()
        self.assertIn(f"Xcode {version}", doc, "docs/ci-and-releases.md still names the old Xcode version")
        self.assertIn(f"xcode-version: '{version}'", doc)
        self.assertIn("### Keeping the pins current", doc)

    def test_reads_every_way_of_writing_the_version(self):
        for line in ("xcode-version: '26.7'", 'xcode-version: "26.7"', "xcode-version: 26.7"):
            self.assertEqual(XCODE_VERSION.findall(line), ["26.7"], line)
        self.assertEqual(XCODE_VERSION.findall("xcode-version: latest-stable"), ["latest-stable"])


if __name__ == "__main__":
    unittest.main()
