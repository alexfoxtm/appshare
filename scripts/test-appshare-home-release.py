import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("appshare-home-release.sh")
ROOT = Path(__file__).resolve().parent.parent
EXAMPLE = ROOT / "scripts/fixtures/appshare-home/version-matrix.example.json"


class HomeReleasePreflight(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.base = Path(self.temp.name)
        self.commit = self.git("rev-parse", "HEAD")
        package = json.loads(self.git("show", f"{self.commit}:package.json"))
        self.bin = self.base / "bin"
        self.bin.mkdir()
        self.stub("node", f"printf 'v{package['engines']['node']}\\n'\n")
        self.stub("pnpm", f"printf '{package['packageManager'].split('@', 1)[1]}\\n'\n")
        self.vp = self.base / "vp"
        self.vp.write_text("#!/bin/sh\nexit 0\n")
        self.vp.chmod(0o755)
        self.engine = self.base / "engine"
        (self.engine / "android").mkdir(parents=True)
        self.sdk = self.base / "sdk"
        for name in (
            "build-tools/37.0.0/aapt2",
            "platforms/android-36/android.jar",
            "ndk/29.0.14206865/source.properties",
            "cmake/3.22.1/bin/cmake",
        ):
            path = self.sdk / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("")
        self.artifacts = self.base / "artifacts"
        self.env = dict(os.environ)
        self.env.pop("APPSHARE_VERSION_MATRIX", None)
        self.env.update(
            PATH=f"{self.bin}:{os.environ['PATH']}",
            APPSHARE_VP=str(self.vp),
            APPSHARE_ENGINE=str(self.engine),
            ANDROID_SDK_ROOT=str(self.sdk),
            APPSHARE_ARTIFACTS_DIR=str(self.artifacts),
        )

    def tearDown(self):
        self.temp.cleanup()

    def git(self, *args):
        return subprocess.run(
            ["git", *args], cwd=ROOT, text=True, capture_output=True, check=True
        ).stdout.strip()

    def stub(self, name, body):
        path = self.bin / name
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(0o755)

    def require_macos_toolchain(self):
        if sys.platform != "darwin":
            self.skipTest("AppShare Home preflight is macOS-only")
        if subprocess.run(["/usr/libexec/java_home", "-v", "17"], capture_output=True).returncode:
            self.skipTest("JDK 17 is not installed")

    def matrix(self, name, mutate):
        data = json.loads(EXAMPLE.read_text())
        mutate(data)
        path = self.base / name
        path.write_text(json.dumps(data))
        return path

    def release(self, action, metadata=None):
        env = dict(self.env)
        if metadata is not None:
            env["APPSHARE_VERSION_MATRIX"] = str(metadata)
        return subprocess.run(
            [str(SCRIPT), "android", action, self.commit, "87"],
            cwd=ROOT,
            env=env,
            text=True,
            capture_output=True,
        )

    def assert_no_artifacts(self):
        self.assertFalse(self.artifacts.exists(), "preflight must not reserve or stage an artifact")

    def test_preflight_passes_without_metadata(self):
        self.require_macos_toolchain()
        result = self.release("--preflight")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Local prerequisites found", result.stdout)
        self.assertNotIn("Result:", result.stdout)
        self.assert_no_artifacts()

    def test_preflight_passes_with_valid_matrix(self):
        self.require_macos_toolchain()
        result = self.release("--preflight", EXAMPLE)
        self.assertEqual(result.returncode, 0, result.stderr)
        for target in ("mac", "ipad", "iphone", "galaxy"):
            self.assertIn(target, result.stdout)
        self.assertIn("Result: PASS", result.stdout)
        self.assertIn("Local prerequisites found", result.stdout)
        self.assert_no_artifacts()

    def test_preflight_refuses_mismatched_public_version(self):
        metadata = self.matrix(
            "mismatched.json", lambda data: data["targets"][2].update(publicVersion="3.2.1")
        )
        result = self.release("--preflight", metadata)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Result: FAIL", result.stdout)
        self.assertIn("First failure:", result.stdout)
        self.assertIn("public version '3.2.1'", result.stdout)
        self.assertNotIn("Local prerequisites found", result.stdout)
        self.assert_no_artifacts()

    def test_preflight_refuses_missing_platform(self):
        metadata = self.matrix(
            "missing-platform.json",
            lambda data: data.update(
                targets=[target for target in data["targets"] if target["target"] != "galaxy"]
            ),
        )
        result = self.release("--preflight", metadata)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Result: FAIL", result.stdout)
        self.assertIn(
            "First failure: android: missing shipped platform (no partial rollout)",
            result.stdout,
        )
        self.assertNotIn("Local prerequisites found", result.stdout)
        self.assert_no_artifacts()

    def test_plan_ignores_the_matrix(self):
        metadata = self.matrix(
            "plan.json", lambda data: data["targets"][2].update(publicVersion="3.2.1")
        )
        result = self.release("--plan", metadata)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Plan only", result.stdout)
        self.assertNotIn("Result: FAIL", result.stdout)
        self.assert_no_artifacts()

    def test_preflight_requires_an_existing_metadata_file(self):
        result = self.release("--preflight", self.base / "missing.json")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("APPSHARE_VERSION_MATRIX must be an absolute path", result.stderr)
        self.assert_no_artifacts()


if __name__ == "__main__":
    unittest.main()
