from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = ROOT / ".github/workflows"
SCRIPTS = ROOT / "Scripts"


class CIWorkflowTests(unittest.TestCase):
    def setUp(self):
        self.ci = (WORKFLOWS / "ci.yml").read_text()
        self.website = (WORKFLOWS / "website.yml").read_text()

    def test_upstream_only_workflows_removed(self):
        for filename in (
            "canary.yml",
            "release.yml",
            "draft-pr.yml",
            "greetings.yml",
            "approval.yml",
            "approval-events.yml",
            "approval-signal.yml",
            "approved-ci.yml",
            "approved-website.yml",
        ):
            self.assertFalse((WORKFLOWS / filename).exists(), filename)

    def test_no_blacksmith_runners_or_upstream_identities(self):
        for directory in (WORKFLOWS, SCRIPTS):
            for path in sorted(directory.rglob("*")):
                if not path.is_file() or "__pycache__" in path.parts or path.suffix == ".cer":
                    continue
                content = path.read_text(errors="ignore")
                self.assertNotIn("blacksmith", content.lower(), str(path))
                self.assertNotIn("Oliver Nikolic", content, str(path))
                self.assertNotIn("VF8LDJRGFM", content, str(path))
        self.assertNotIn("OmniNull/OmniWM", self.ci)
        self.assertNotIn("OmniNull/OmniWM", self.website)

    def test_ci_workflow_runs_standard_ubuntu_checks(self):
        triggers = self.ci.split("\non:\n", 1)[1].split("\npermissions:", 1)[0]
        self.assertIn("  push:\n    branches: [pomni]\n", triggers)
        self.assertIn("  pull_request:\n", triggers)
        self.assertIn("  workflow_dispatch:\n", triggers)
        self.assertIn("permissions:\n  contents: read\n", self.ci)
        self.assertIn("runs-on: ubuntu-latest", self.ci)
        self.assertNotIn("macos-", self.ci)
        self.assertNotIn("secrets:", self.ci)
        self.assertNotIn("pull_request_target", self.ci)
        self.assertNotIn("GhosttyKit", self.ci)
        for command in (
            "python3 Scripts/check-pinned-downloads.py",
            "python3 Scripts/check-native-config.py -v",
            "make test-dev-tools",
        ):
            self.assertIn(command, self.ci)
        self.assertIn("persist-credentials: false", self.ci)

    def test_website_workflow_runs_standard_ubuntu_checks(self):
        triggers = self.website.split("\non:\n", 1)[1].split("\npermissions:", 1)[0]
        for event in ("push", "pull_request"):
            block = re.findall(rf"^  {event}:\n(.*?)(?=^  \w+:|\Z)", triggers, re.MULTILINE | re.DOTALL)[0]
            for path in ("website/**", ".github/workflows/website.yml"):
                self.assertIn(f"      - {path}\n", block)
        self.assertIn("branches:\n      - pomni\n", triggers)
        self.assertIn("permissions:\n  contents: read\n", self.website)
        self.assertIn("runs-on: ubuntu-latest", self.website)
        self.assertIn("node-version: 24", self.website)
        self.assertIn("persist-credentials: false", self.website)
        self.assertNotIn("secrets:", self.website)
        self.assertNotIn("pull_request_target", self.website)
        for command in ("npm ci", "npm test", "npm run check", "npm run build"):
            self.assertIn(f"      - run: {command}", self.website)


if __name__ == "__main__":
    unittest.main()
