import importlib.util
import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "jank_gate", Path(__file__).with_name("jank-gate.py")
)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

FIXTURES = Path(__file__).with_name("fixtures") / "perfetto"
SMOOTH = FIXTURES / "smooth_pinch.csv"
REGRESSED = FIXTURES / "regressed_pinch.csv"
FRAMESTATS = FIXTURES / "smooth_framestats.txt"
JANKY = FIXTURES / "appshare_pinch.csv"
EXPECTED = FIXTURES / "appshare_expected.csv"
EMPTY = FIXTURES / "empty.csv"
BASELINE = FIXTURES / "smooth_baseline.json"


def run_main(argv):
    buf = io.StringIO()
    with redirect_stdout(buf):
        rc = mod.main(argv)
    return rc, buf.getvalue()


class JankGate(unittest.TestCase):
    def test_smooth_timeline_passes(self):
        rc, out = run_main([str(SMOOTH)])
        self.assertEqual(rc, 0)
        self.assertIn("Result: PASS", out)
        self.assertIn("p95 frame time", out)
        self.assertNotIn("FAIL", out)

    def test_janky_existing_fixture_fails_all_absolute_budgets(self):
        # appshare_pinch.csv is the shared harness fixture: p95 29.7 ms,
        # 30% jank, max 33.4 ms -- over every documented budget.
        rc, out = run_main([str(JANKY)])
        self.assertEqual(rc, 1)
        self.assertIn("Result: FAIL", out)
        for check in ("p95 frame time", "flagged share", "max frame time"):
            self.assertIn(check, out)
        self.assertGreater(out.count("FAIL"), 2)

    def test_framestats_dump_passes(self):
        rc, out = run_main([str(FRAMESTATS)])
        self.assertEqual(rc, 0)
        self.assertIn("input: framestats csv (20 frames)", out)
        self.assertIn("Result: PASS", out)

    def test_dropped_budget_fails_when_expected_exceeds_actual(self):
        rc, out = run_main([str(JANKY), "--expected-csv", str(EXPECTED)])
        self.assertEqual(rc, 1)
        self.assertIn("dropped frames", out)
        self.assertIn("Result: FAIL", out)

    def test_dropped_check_skipped_without_expected_csv(self):
        rc, out = run_main([str(SMOOTH)])
        self.assertEqual(rc, 0)
        self.assertIn("SKIP", out)

    def test_regression_against_baseline_fails(self):
        # The regressed run passes every absolute budget (p95 8.33 ms,
        # no jank, max 12 ms) but its 12 ms hitch exceeds the smooth
        # baseline max + tolerance.
        rc, out = run_main([str(REGRESSED)])
        self.assertEqual(rc, 0, out)
        rc, out = run_main([str(REGRESSED), "--baseline", str(BASELINE)])
        self.assertEqual(rc, 1)
        self.assertIn("regression", out)
        self.assertIn("Result: FAIL", out)

    def test_baseline_source_passes_against_itself(self):
        rc, out = run_main([str(SMOOTH), "--baseline", str(BASELINE)])
        self.assertEqual(rc, 0, out)
        self.assertIn("Result: PASS", out)

    def test_baseline_within_tolerance_passes(self):
        # A hitch inside the max tolerance is not a regression.
        with tempfile.TemporaryDirectory() as tmp:
            near = Path(tmp) / "near.csv"
            near.write_text(
                (SMOOTH.read_text().rstrip("\n") + "\n").replace(
                    ",8330000,None,Present",
                    ",9000000,None,Present",
                    1,
                )
            )
            rc, out = run_main([str(near), "--baseline", str(BASELINE)])
        self.assertEqual(rc, 0, out)

    def test_save_baseline_round_trip(self):
        with tempfile.TemporaryDirectory() as tmp:
            saved = Path(tmp) / "base.json"
            rc, _ = run_main([str(SMOOTH), "--save-baseline", str(saved)])
            self.assertEqual(rc, 0)
            payload = json.loads(saved.read_text())
            self.assertAlmostEqual(payload["metrics"]["p95_ms"], 8.33)
            rc, out = run_main([str(SMOOTH), "--baseline", str(saved)])
            self.assertEqual(rc, 0, out)

    def test_json_output_parses(self):
        rc, out = run_main([str(SMOOTH), "--json"])
        self.assertEqual(rc, 0)
        parsed = json.loads(out)
        self.assertEqual(parsed["result"], "PASS")
        self.assertAlmostEqual(parsed["metrics"]["p95_ms"], 8.33)

    def test_empty_csv_fails_closed(self):
        rc, out = run_main([str(EMPTY)])
        self.assertEqual(rc, 1)
        self.assertIn("Result: FAIL", out)

    def test_missing_input_is_a_usage_error(self):
        rc, _ = run_main([str(FIXTURES / "does-not-exist.csv")])
        self.assertEqual(rc, 2)

    def test_expected_csv_with_framestats_is_a_usage_error(self):
        rc, _ = run_main([str(FRAMESTATS), "--expected-csv", str(EXPECTED)])
        self.assertEqual(rc, 2)


if __name__ == "__main__":
    unittest.main()
