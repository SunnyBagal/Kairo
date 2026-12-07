"""Installer regressions. Only temporary homes and bundles are written."""

import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[2]
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
# Set INSTALL_REVIEW_VERSIONS=v0.1.1,v0.1.2 to reproduce the tagged review.
VERSIONS = os.environ.get("INSTALL_REVIEW_VERSIONS", "current").split(",")


class InstallReview(unittest.TestCase):
    def make_case(self, version):
        scratch = tempfile.TemporaryDirectory(prefix="agentpet-install-review-")
        self.addCleanup(scratch.cleanup)
        root = Path(scratch.name)
        home = root / "home"
        scripts = root / "checkout" / "scripts"
        bin_path = root / "mocks"
        for directory in (home, scripts, bin_path):
            directory.mkdir(parents=True)
        if version == "current":
            content = (REPO / "scripts/install-app").read_text()
        else:
            content = subprocess.run(["git", "show", f"{version}:scripts/install-app"], cwd=REPO,
                                     check=True, capture_output=True, text=True).stdout
        if version == "v0.1.1":
            app, app_exe, links = "AgentPet", "PetApp", ("pet",)
        else:
            app, app_exe, links = "Kairo", "KairoApp", ("kairo", "pet")

        # Keep the tested control flow and paths. Replace only the absolute LaunchServices command
        # in the scratch copy, so the test cannot register an app with the user's desktop.
        installer = scripts / "install-app"
        installer.write_text(content.replace(LSREGISTER, str(bin_path / "lsregister")))
        for name in ("lsregister", "open", "osascript", "pkill"):
            self.executable(bin_path / name, "#!/bin/sh\nexit 0\n")
        self.executable(bin_path / "pgrep", "#!/bin/sh\nexit 1\n")
        self.executable(bin_path / "sudo", '#!/bin/sh\n: > "$HOME/sudo-called"\nexit 99\n')
        self.executable(bin_path / "ditto", '#!/bin/sh\n[ "${FAIL_COPY:-}" = 1 ] && exit 92\nexec /usr/bin/ditto "$@"\n')
        self.executable(bin_path / "codesign", '#!/bin/sh\n[ "${FAIL_VERIFY:-}" = 1 ] && exit 93\nexit 0\n')
        plist = plistlib.dumps({"CFBundleShortVersionString": "0.0.0"}).decode()
        self.executable(scripts / "make-app", f'''#!/bin/sh
set -eu
checkout=$(cd "$(dirname "$0")/.." && pwd)
bundle="$checkout/dist/{app}.app/Contents"
mkdir -p "$bundle/MacOS"
printf '#!/bin/sh\\nexit 0\\n' > "$bundle/MacOS/{app_exe}"
cp "$bundle/MacOS/{app_exe}" "$bundle/MacOS/{links[0]}"
chmod 700 "$bundle/MacOS/"*
printf '%s' "$INSTALL_GENERATION" > "$bundle/generation"
cat > "$bundle/Info.plist" <<'PLIST'
{plist}PLIST
''')
        return root, home, installer, bin_path, app, links

    @staticmethod
    def executable(path, contents):
        path.write_text(contents)
        path.chmod(0o700)

    @staticmethod
    def run_install(case, generation, **overrides):
        _, home, installer, bin_path, _, _ = case
        env = {"HOME": str(home), "PATH": f"{bin_path}:/usr/bin:/bin:/usr/sbin:/sbin",
               "INSTALL_GENERATION": generation, **overrides}
        return subprocess.run(["/bin/sh", str(installer)], env=env, capture_output=True, text=True, timeout=12)

    def test_clean_install_upgrade_and_alias_scope(self):
        for version in VERSIONS:
            with self.subTest(version=version):
                case = self.make_case(version)
                _, home, _, _, app, links = case
                apps = home / "Applications"
                bin_path = home / ".local/bin"
                legacy_data = home / "Library/Application Support/AgentPet/state.json"
                for directory in (apps, bin_path, legacy_data.parent):
                    directory.mkdir(parents=True)
                sentinel = apps / "Unrelated.app"
                sentinel.write_text("unrelated")
                (bin_path / "unrelated").write_text("unrelated")
                legacy_data.write_text("legacy")
                if app == "Kairo":
                    (apps / "AgentPet.app").mkdir()
                    (apps / "AgentPet.app/old-build").write_text("old app")

                bundle = apps / f"{app}.app"
                for name in ("first", "second"):
                    result = self.run_install(case, name)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertEqual((bundle / "Contents/generation").read_text(), name)
                self.assertFalse((home / "sudo-called").exists())
                self.assertEqual(sentinel.read_text(), "unrelated")
                self.assertEqual((bin_path / "unrelated").read_text(), "unrelated")
                self.assertEqual(legacy_data.read_text(), "legacy")
                if app == "Kairo":
                    self.assertFalse((apps / "AgentPet.app").exists())
                for name in links:
                    link = bin_path / name
                    self.assertTrue(link.is_symlink())
                    self.assertEqual(link.resolve(), (bundle / f"Contents/MacOS/{links[0]}").resolve())

    def test_preserves_an_existing_regular_cli_file(self):
        for version in VERSIONS:
            with self.subTest(version=version):
                case = self.make_case(version)
                _, home, _, _, _, links = case
                directory = home / ".local/bin"
                directory.mkdir(parents=True)
                for name in links:
                    (directory / name).write_text("preexisting command")
                result = self.run_install(case, "first")
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                for name in links:
                    self.assertFalse((directory / name).is_symlink())
                    self.assertEqual((directory / name).read_text(), "preexisting command")

    def test_resolved_install_paths_stay_inside_the_home(self):
        for version in VERSIONS:
            with self.subTest(version=version):
                case = self.make_case(version)
                root, home, _, _, app, _ = case
                outside = root / "outside"
                outside_apps = outside / "apps"
                outside_bin = outside / "bin"
                outside_apps.mkdir(parents=True)
                outside_bin.mkdir()
                for name in {app, "AgentPet"}:
                    (outside_apps / f"{name}.app").mkdir()
                    (outside_apps / f"{name}.app/original").write_text("untouched")
                before = sorted(p.relative_to(outside) for p in outside.rglob("*"))
                (home / "Applications").symlink_to(outside_apps, target_is_directory=True)
                (home / ".local").mkdir()
                (home / ".local/bin").symlink_to(outside_bin, target_is_directory=True)
                self.run_install(case, "attempt")
                after = sorted(p.relative_to(outside) for p in outside.rglob("*"))
                self.assertEqual(after, before)

    def test_failed_upgrade_preserves_previous_bundle(self):
        for version in VERSIONS:
            for fault in ("FAIL_COPY", "FAIL_VERIFY"):
                with self.subTest(version=version, fault=fault):
                    case = self.make_case(version)
                    _, home, _, _, app, _ = case
                    self.assertEqual(self.run_install(case, "working").returncode, 0)
                    result = self.run_install(case, "candidate", **{fault: "1"})
                    self.assertNotEqual(result.returncode, 0)
                    installed = home / f"Applications/{app}.app/Contents/generation"
                    previous = installed.read_text() if installed.exists() else None
                    self.assertEqual(previous, "working")

    def test_linked_local_parent_is_rejected_before_creating_a_bin_or_replacing_apps(self):
        for version in VERSIONS:
            with self.subTest(version=version):
                case = self.make_case(version)
                root, home, _, _, app, _ = case
                installed = home / f"Applications/{app}.app"
                installed.mkdir(parents=True)
                previous = installed / "previous"
                previous.write_text("working")
                if app == "Kairo":
                    legacy = installed.parent / "AgentPet.app"
                    legacy.mkdir()
                    (legacy / "previous").write_text("legacy")
                outside = root / "outside"
                outside.mkdir()
                (home / ".local").symlink_to(outside, target_is_directory=True)

                result = self.run_install(case, "candidate")

                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                files = list(outside.iterdir())
                working = previous.read_text() if previous.exists() else None
                legacy_preserved = app != "Kairo" or (legacy / "previous").exists()
                self.assertEqual((files, working, legacy_preserved), ([], "working", True))


if __name__ == "__main__":
    unittest.main()
