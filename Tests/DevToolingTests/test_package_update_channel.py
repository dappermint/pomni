import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest


SOURCE = Path(__file__).resolve().parents[2]
CANARY_TAG = "canary-20261025-0415-100-2"


@unittest.skipUnless(sys.platform == "darwin", "App packaging uses macOS plist tools")
class PackageUpdateChannelTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="pomni-package-channel-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        scripts = self.root / "Scripts"
        scripts.mkdir()
        shutil.copy2(SOURCE / "Scripts/package-app.sh", scripts / "package-app.sh")
        self.command(scripts / "ghostty-preflight.sh", 'printf "%s\\n" "$POMNI_TEST_ROOT/lib"\n')
        tools = self.root / "tools"
        tools.mkdir()
        for name in ("make", "lipo", "spctl", "syspolicy_check"):
            self.command(tools / name, "exit 0\n")
        self.command(tools / "xcrun", 'if [[ "$1" == strip ]]; then printf "%s\\n" "$@" >> "$POMNI_TEST_ROOT/strip-args"; fi\n')
        self.command(tools / "swift", 'for arg in "$@"; do\n'
                     '  if [[ "$arg" == --show-bin-path ]]; then printf "%s\\n" "$POMNI_TEST_ROOT/build"; fi\n'
                     'done\n')
        self.command(tools / "ditto", 'for output in "$@"; do :; done\ntouch "$output"\n')
        self.command(tools / "codesign", 'if [[ -n "${POMNI_CANARY_TAG:-}" ]]; then\n'
                     '  plutil -extract POMNICanaryTag raw "$POMNI_TEST_ROOT/dist/Pomni.app/Contents/Info.plist" '
                     '>> "$POMNI_TEST_ROOT/signed-tags"\nfi\n')
        build = self.root / "build"
        build.mkdir()
        for name in ("Pomni", "pomnictl"):
            (build / name).touch()
        bundle = build / "Pomni_Pomni.bundle/Contents"
        (bundle / "Resources").mkdir(parents=True)
        (bundle / "Info.plist").touch()
        for file in ("PomniStatusTemplate.pdf", "kitty-quake-control.py", "stale.pdf"):
            (bundle / "Resources" / file).touch()
        resources = self.root / "Resources"
        (resources / "Licenses").mkdir(parents=True)
        (resources / "Licenses/Test.txt").touch()
        (resources / "AppIcon.icns").touch()
        with (self.root / "Info.plist").open("wb") as handle:
            plistlib.dump({"CFBundleShortVersionString": "0.7.6", "CFBundleVersion": "88"}, handle)
        self.environment = {**os.environ, "PATH": f"{tools}:{os.environ['PATH']}", "POMNI_TEST_ROOT": str(self.root)}
        for key in ("POMNI_CANARY_TAG", "POMNI_APP_NAME", "POMNI_BUNDLE_ID"):
            self.environment.pop(key, None)

    @staticmethod
    def command(path, source):
        path.write_text("#!/bin/bash\nset -eu\n" + source)
        path.chmod(0o755)

    def package(self, tag=None, config="release"):
        environment = dict(self.environment)
        if tag is not None:
            environment["POMNI_CANARY_TAG"] = tag
        return subprocess.run(
            ["bash", str(self.root / "Scripts/package-app.sh"), config, "true"],
            cwd=self.root, env=environment, text=True, capture_output=True,
        )

    def packaged_info(self):
        with (self.root / "dist/Pomni.app/Contents/Info.plist").open("rb") as handle:
            return plistlib.load(handle)

    def test_canary_identity_is_embedded_before_signing_without_changing_stable_version(self):
        result = self.package(CANARY_TAG)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.packaged_info()["POMNICanaryTag"], CANARY_TAG)
        self.assertEqual(self.packaged_info()["CFBundleShortVersionString"], "0.7.6")
        self.assertEqual(set((self.root / "signed-tags").read_text().splitlines()), {CANARY_TAG})

    def test_only_release_copies_are_stripped(self):
        result = self.package(config="debug")
        self.assertEqual(result.returncode, 0, result.stderr)
        log = self.root / "strip-args"
        self.assertFalse(log.exists())
        result = self.package()
        self.assertEqual(result.returncode, 0, result.stderr)
        binaries = self.root / "dist/Pomni.app/Contents/MacOS"
        self.assertEqual(log.read_text().splitlines(), [
            "strip", "-S", "-x", str(binaries / "Pomni"), str(binaries / "pomnictl"),
        ])

    def test_stable_package_has_no_canary_identity(self):
        result = self.package()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("POMNICanaryTag", self.packaged_info())
        bundle = self.root / "dist/Pomni.app/Contents/Resources/Pomni_Pomni.bundle/Contents"
        self.assertTrue((bundle / "Info.plist").is_file())
        self.assertEqual({f.name for f in (bundle / "Resources").iterdir()},
                         {"PomniStatusTemplate.pdf", "kitty-quake-control.py"})

    def test_invalid_canary_identity_stops_before_building(self):
        result = self.package("v0.7.6")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("invalid Canary release tag", result.stderr)
        self.assertFalse((self.root / "dist").exists())


if __name__ == "__main__":
    unittest.main()
