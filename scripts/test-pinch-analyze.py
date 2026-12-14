import importlib.util
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "pinch_analyze", Path(__file__).with_name("pinch-analyze.py")
)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

FIXTURES = Path(__file__).with_name("fixtures") / "pinch-analyze"
ANALYZER = Path(__file__).with_name("pinch-analyze.py")


def check(report, name):
    return next(item for item in report.checks if item.name == name)


class PinchAnalyze(unittest.TestCase):
    def analyze(self, fixture, **kwargs):
        return mod.analyze_capture(FIXTURES / fixture, **kwargs)

    def test_good_capture_passes(self):
        report = self.analyze("good")
        self.assertTrue(report.passed, [item for item in report.checks if item.ok is not True])
        self.assertEqual(check(report, "p95 frame cost").value, "6.40 ms")
        self.assertEqual(check(report, "panel refresh").value, "120.0 Hz")
        self.assertEqual(check(report, "stream fps").value, "120.0 (median cadence)")
        self.assertTrue(check(report, "pinch log").ok)

    def test_janky_capture_fails_the_three_smoothness_rows(self):
        report = self.analyze("janky")
        for name in ("p95 frame cost", "flagged frames", "max frame cost"):
            self.assertFalse(check(report, name).ok, name)
        self.assertTrue(check(report, "panel refresh").ok)
        self.assertIs(check(report, "pinch log").ok, True)
        self.assertFalse(report.passed)

    def test_60hz_panel_fails_panel_row_but_still_streams_60(self):
        report = self.analyze("60hz")
        panel = check(report, "panel refresh")
        self.assertFalse(panel.ok)
        self.assertIn("60.0 Hz", panel.value)
        self.assertTrue(check(report, "stream fps").ok)
        self.assertFalse(report.passed)

    def test_panel_row_accepts_60hz_when_that_is_the_maximum(self):
        report = self.analyze("60hz", refresh_hz=60)
        self.assertTrue(check(report, "panel refresh").ok)

    def test_old_30hz_coalescing_fails_the_stream_row(self):
        report = self.analyze("old-30hz")
        stream = check(report, "stream fps")
        self.assertFalse(stream.ok)
        self.assertIn("30.0", stream.value)
        self.assertFalse(report.passed)

        frames = mod.parse_framestats(
            (FIXTURES / "old-30hz" / "framestats-after.txt").read_text()
        )
        run = mod.cadence(frames, 1e9 / 120)
        self.assertEqual(run.mode_slot, 4)
        self.assertAlmostEqual(run.fps_median, 30.0, places=1)

    def test_stale_pinch_log_fails_validity(self):
        report = self.analyze("stale-log")
        pinch = check(report, "pinch log")
        self.assertFalse(pinch.ok)
        self.assertIn("before capture", pinch.value)
        self.assertFalse(report.passed)

    def test_frames_before_the_pre_pinch_dump_are_excluded(self):
        report = self.analyze("stale-buffer")
        self.assertTrue(report.passed, [item for item in report.checks if item.ok is not True])
        self.assertIn("90 in window, 100 in buffer", report.details[0])
        # The 10 stale frames are flagged and slow: without the window they fail.
        with tempfile.TemporaryDirectory() as base:
            copied = Path(base) / "framestats-after.txt"
            copied.write_text((FIXTURES / "stale-buffer" / "framestats-after.txt").read_text())
            plain = mod.analyze_capture(copied)
        self.assertFalse(check(plain, "flagged frames").ok)
        self.assertFalse(check(plain, "p95 frame cost").ok)

    def test_pre_pinch_detail_is_a_draw_cadence_not_the_mac_stream(self):
        report = self.analyze("good")
        detail = next(
            line for line in report.details if line.startswith("pre-pinch draw cadence")
        )
        self.assertIn("60.0 fps", detail)
        self.assertNotIn("mac", detail.lower())
        self.assertNotIn("stream", detail.lower())
        # The verdict itself stays the in-window median cadence.
        self.assertEqual(check(report, "stream fps").value, "120.0 (median cadence)")

    def test_percentile_is_nearest_rank(self):
        self.assertEqual(mod.percentile([1, 2, 3, 4, 5], 50), 3)
        self.assertEqual(mod.percentile(list(range(1, 101)), 95), 95)
        self.assertEqual(mod.percentile([7.0], 95), 7.0)
        with self.assertRaises(mod.CaptureError):
            mod.percentile([], 50)

    def test_parses_by_header_name_with_a_trailing_comma(self):
        text = (
            "---PROFILEDATA---\n"
            "FrameCompleted,Flags,IntendedVsync,FrameInterval,\n"
            "10000000,0,4000000,8333444,\n"
            "3000000,0,4000000,8333444,\n"
            "---PROFILEDATA---\n"
        )
        frames = mod.parse_framestats(text)
        self.assertEqual(len(frames), 1)
        self.assertEqual(frames[0].cost_ns, 6_000_000)
        self.assertEqual(frames[0].interval_ns, 8_333_444)

    def test_logcat_without_a_cap_pinch_line_fails(self):
        with tempfile.TemporaryDirectory() as base:
            log = Path(base) / "logcat-after.txt"
            log.write_text("12-14 16:05:00.000  1  2 I OtherTag: hello\n")
            report = mod.analyze_capture(FIXTURES / "good", logcat=log)
        self.assertFalse(check(report, "pinch log").ok)

    def test_uncaptured_log_is_not_measured(self):
        with tempfile.TemporaryDirectory() as base:
            copied = Path(base) / "framestats-after.txt"
            copied.write_text((FIXTURES / "good" / "framestats-after.txt").read_text())
            report = mod.analyze_capture(copied)
        self.assertIsNone(check(report, "pinch log").ok)
        self.assertFalse(report.passed)

    def test_empty_framestats_is_an_error(self):
        with tempfile.TemporaryDirectory() as base:
            empty = Path(base) / "framestats-after.txt"
            empty.write_text("no csv here\n")
            with self.assertRaises(mod.CaptureError):
                mod.analyze_capture(empty)

    def run_cli(self, *arguments):
        return subprocess.run(
            [sys.executable, str(ANALYZER), *map(str, arguments)],
            capture_output=True,
            text=True,
        )

    def test_cli_exit_codes(self):
        good = self.run_cli(FIXTURES / "good")
        self.assertEqual(good.returncode, 0, good.stderr)
        self.assertIn("Verdict: PASS", good.stdout)
        self.assertIn("Smoothness thresholds", good.stdout)
        self.assertIn("Capture validity", good.stdout)

        janky = self.run_cli(FIXTURES / "janky")
        self.assertEqual(janky.returncode, 1, janky.stderr)
        self.assertIn("Verdict: FAIL", janky.stdout)

        garbage = self.run_cli(FIXTURES / "does-not-exist")
        self.assertEqual(garbage.returncode, 2)
        self.assertIn("error:", garbage.stderr)


if __name__ == "__main__":
    unittest.main()
