import contextlib
import dataclasses
import importlib.util
import io
import json
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "release_version_matrix", Path(__file__).with_name("check-release-version-matrix.py")
)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

FIXTURES = Path(__file__).with_name("fixtures") / "release-version-matrix"


class ReleaseVersionMatrix(unittest.TestCase):
    def report(self, name):
        return mod.evaluate(mod.load_matrix([FIXTURES / name]))

    def test_valid_matrix_passes_with_distinct_counters(self):
        report = self.report("valid.json")
        self.assertTrue(report.ok, report.failures)
        counters = [(target.platform, target.native_counter) for target in report.matrix.targets]
        self.assertEqual(counters, [("ios", 412), ("android", 87)])
        self.assertEqual(len({counter for _, counter in counters}), len(counters))

    def test_counters_are_distinct_per_platform_not_globally(self):
        matrix = mod.load_matrix([FIXTURES / "valid.json"])
        targets = tuple(
            dataclasses.replace(target, native_counter=412)
            if target.platform == "android"
            else target
            for target in matrix.targets
        )
        report = mod.evaluate(dataclasses.replace(matrix, targets=targets))
        self.assertTrue(report.ok, report.failures)

    def test_missing_platform_fails_the_whole_release(self):
        report = self.report("missing-platform.json")
        self.assertFalse(report.ok)
        self.assertEqual(
            report.failures[0],
            "android: missing shipped platform (no partial rollout)",
        )

    def test_mismatched_public_version_fails(self):
        report = self.report("mismatched-public-version.json")
        self.assertFalse(report.ok)
        self.assertIn("public version '3.2.1'", report.failures[0])
        self.assertIn("3.2.0", report.failures[0])

    def test_duplicate_counter_fails(self):
        report = self.report("duplicate-counter.json")
        self.assertFalse(report.ok)
        self.assertEqual(
            report.failures[0],
            "android/android-internal: duplicate native counter 87 for platform android",
        )

    def test_digest_mismatch_fails(self):
        report = self.report("digest-mismatch.json")
        self.assertFalse(report.ok)
        self.assertIn("android/android-play: artifact digest", report.failures[0])
        self.assertIn("does not match expected", report.failures[0])

    def test_wrong_signer_fails(self):
        report = self.report("wrong-signer.json")
        self.assertFalse(report.ok)
        self.assertIn("ios/ios-appstore: signing identity", report.failures[0])
        self.assertIn("Apple Distribution: AppShare Inc. (5H4D7574Z4)", report.failures[0])

    def test_regressed_counter_fails(self):
        report = self.report("regressed-counter.json")
        self.assertFalse(report.ok)
        self.assertEqual(
            report.failures[0],
            "android/android-play: native counter 87 is not greater than 90 for platform android",
        )

    def test_cli_prints_the_matrix_and_first_failure(self):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            code = mod.main([str(FIXTURES / "wrong-signer.json")])
        text = output.getvalue()
        self.assertEqual(code, mod.EXIT_GATE_FAILED)
        self.assertIn("Dry run: metadata only", text)
        self.assertIn("ios-appstore", text)
        self.assertIn("android-play", text)
        self.assertIn("Result: FAIL", text)
        self.assertIn("First failure: ios/ios-appstore: signing identity", text)

    def test_malformed_metadata_is_a_usage_error(self):
        with tempfile.TemporaryDirectory() as base:
            path = Path(base) / "bad.json"
            path.write_text(json.dumps({"targets": []}))
            error = io.StringIO()
            with contextlib.redirect_stderr(error):
                code = mod.main([str(path)])
        self.assertEqual(code, mod.EXIT_METADATA_ERROR)
        self.assertIn("Metadata error:", error.getvalue())


class ReleaseVersionSourceFile(unittest.TestCase):
    def run_cli(self, args):
        output, error = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(error):
            code = mod.main(args)
        return code, output.getvalue(), error.getvalue()

    def test_matching_version_file_passes(self):
        with tempfile.TemporaryDirectory() as base:
            version = Path(base) / "VERSION"
            version.write_text("3.2.0\n")
            code, text, _ = self.run_cli(
                [
                    str(FIXTURES / "valid.json"),
                    "--source-file",
                    f"ios/ios-appstore={version}",
                ]
            )
        self.assertEqual(code, mod.EXIT_OK)
        self.assertIn("Result: PASS", text)

    def test_mismatched_version_file_fails_naming_the_target(self):
        with tempfile.TemporaryDirectory() as base:
            version = Path(base) / "VERSION"
            version.write_text("9.9.9\n")
            code, text, _ = self.run_cli(
                [
                    str(FIXTURES / "valid.json"),
                    "--source-file",
                    f"ios/ios-appstore={version}",
                ]
            )
        self.assertEqual(code, mod.EXIT_GATE_FAILED)
        self.assertIn("Result: FAIL", text)
        self.assertIn("ios/ios-appstore", text)
        self.assertIn("9.9.9", text)

    def test_app_config_ts_version_is_checked(self):
        with tempfile.TemporaryDirectory() as base:
            config = Path(base) / "app.config.ts"
            config.write_text('const config = { version: "3.2.0" };\n')
            code, text, _ = self.run_cli(
                [
                    str(FIXTURES / "valid.json"),
                    "--source-file",
                    f"android/android-play={config}",
                ]
            )
        self.assertEqual(code, mod.EXIT_OK)
        self.assertIn("Result: PASS", text)

    def test_missing_source_file_is_a_usage_error_not_a_silent_pass(self):
        with tempfile.TemporaryDirectory() as base:
            missing = Path(base) / "VERSION"
            code, _, error = self.run_cli(
                [
                    str(FIXTURES / "valid.json"),
                    "--source-file",
                    f"ios/ios-appstore={missing}",
                ]
            )
        self.assertEqual(code, mod.EXIT_METADATA_ERROR)
        self.assertIn("Metadata error:", error)


if __name__ == "__main__":
    unittest.main()
