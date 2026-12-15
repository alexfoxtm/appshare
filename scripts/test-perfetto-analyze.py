import importlib.util
import io
import json
import shutil
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

spec = importlib.util.spec_from_file_location(
    "perfetto_analyze", Path(__file__).with_name("perfetto-analyze.py")
)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

FIXTURES = Path(__file__).with_name("fixtures") / "perfetto"
APPSHARE = FIXTURES / "appshare_pinch.csv"
TWIN = FIXTURES / "twindesk_pinch.csv"
EXPECTED = FIXTURES / "appshare_expected.csv"
EMPTY = FIXTURES / "empty.csv"


def run_main(argv):
    buf = io.StringIO()
    with redirect_stdout(buf):
        rc = mod.main(argv)
    return rc, buf.getvalue()


APPSHARE_LAYER = "dev.appshare.android.debug/dev.appshare.android.debug.MainActivity#1"


def expected_timeline_csv(count=12):
    """Synthetic expected_frame_timeline_slice export: same schema as actual rows."""
    rows = ["layer_name,ts,dur,jank_type"]
    rows += [
        f"{APPSHARE_LAYER},{1000000000 + i * 8330000},8330000,None" for i in range(count)
    ]
    return "\n".join(rows) + "\n"


class PerfettoAnalyze(unittest.TestCase):
    def test_appshare_stats(self):
        report = mod.analyze(mod.load_csv(APPSHARE), mod.load_csv(EXPECTED))
        entry = report["appshare"]
        self.assertEqual(entry["frames"], 10)
        # lowercase "none" in row 10 counts as clean
        self.assertEqual(entry["jank"], 3)
        self.assertAlmostEqual(entry["jank_pct"], 30.0)
        self.assertAlmostEqual(entry["p50_ms"], 8.40)
        self.assertAlmostEqual(entry["p95_ms"], 29.665, places=2)
        self.assertAlmostEqual(entry["max_ms"], 33.40)
        self.assertEqual(entry["dropped"], 2)
        self.assertEqual(
            entry["top_jank_types"],
            [("App Deadline Missed", 2), ("Prediction Error", 1)],
        )

    def test_twindesk_stats(self):
        report = mod.analyze(mod.load_csv(TWIN))
        entry = report["twindesk"]
        self.assertEqual(entry["frames"], 8)
        self.assertEqual(entry["jank"], 1)
        self.assertAlmostEqual(entry["jank_pct"], 12.5)
        self.assertAlmostEqual(entry["p50_ms"], 8.40)
        self.assertAlmostEqual(entry["p95_ms"], 35.475, places=2)
        self.assertAlmostEqual(entry["max_ms"], 50.0)
        self.assertIsNone(entry["dropped"])
        self.assertEqual(entry["top_jank_types"], [("SurfaceFlinger Deadline Missed", 1)])

    def test_both_apps_grouped_separately(self):
        rows = mod.load_csv(APPSHARE) + mod.load_csv(TWIN)
        report = mod.analyze(rows)
        self.assertEqual(sorted(report), ["appshare", "twindesk"])
        self.assertEqual(report["appshare"]["frames"], 10)
        self.assertEqual(report["twindesk"]["frames"], 8)

    def test_match_filter(self):
        report = mod.analyze(mod.load_csv(APPSHARE), matches=("twindesk",))
        self.assertEqual(report, {})

    def test_empty_csv_matches_nothing(self):
        self.assertEqual(mod.load_csv(EMPTY), [])
        rc, out = run_main([str(EMPTY)])
        self.assertEqual(rc, 1)
        self.assertIn("no frames matched", out)

    def test_missing_column_is_an_error(self):
        with tempfile.NamedTemporaryFile("w", suffix=".csv", delete=False) as handle:
            handle.write("layer_name,ts\nfoo,1\n")
            tmp = handle.name
        try:
            with self.assertRaises(ValueError):
                mod.load_csv(tmp)
        finally:
            Path(tmp).unlink()

    def test_text_output_contents(self):
        rc, out = run_main([str(APPSHARE), "--expected-csv", str(EXPECTED)])
        self.assertEqual(rc, 0)
        self.assertIn("== appshare", out)
        self.assertIn("jank: 3/10 (30.0%)", out)
        self.assertIn("dropped frames (expected - actual): 2", out)
        self.assertIn("App Deadline Missed: 2", out)

    def test_json_output_parses(self):
        rc, out = run_main(
            [str(APPSHARE), "--expected-csv", str(EXPECTED), "--json"]
        )
        self.assertEqual(rc, 0)
        parsed = json.loads(out)
        self.assertEqual(parsed["appshare"]["frames"], 10)
        self.assertEqual(parsed["appshare"]["dropped"], 2)

    def test_missing_input_is_an_error(self):
        rc, _ = run_main([str(FIXTURES / "does-not-exist.csv")])
        self.assertEqual(rc, 2)

    def test_expected_timeline_rows_parse_like_actual(self):
        # The expected timeline export carries ts/dur/jank_type, not a frame count.
        expected_rows = mod.load_csv_text(expected_timeline_csv())
        report = mod.analyze(mod.load_csv(APPSHARE), expected_rows)
        self.assertEqual(report["appshare"]["frames"], 10)
        self.assertEqual(report["appshare"]["dropped"], 2)

    def test_trace_mode_parses_expected_query(self):
        actual_text = APPSHARE.read_text()
        sqls = []

        def fake_query(_tp_bin, _trace, sql):
            sqls.append(sql)
            if "expected_frame_timeline_slice" in sql:
                return expected_timeline_csv()
            return actual_text

        with tempfile.NamedTemporaryFile("w", suffix=".pftrace", delete=False) as handle:
            handle.write("x")
            tmp = handle.name
        try:
            with mock.patch.object(mod.shutil, "which", return_value="/bin/tp"), \
                    mock.patch.object(mod, "run_trace_processor_query", side_effect=fake_query):
                rc, out = run_main([tmp])
        finally:
            Path(tmp).unlink()
        self.assertEqual(rc, 0)
        self.assertIn("dropped frames (expected - actual): 2", out)
        expected_sql = next(sql for sql in sqls if "expected_frame_timeline_slice" in sql)
        selected = {
            col.strip()
            for col in expected_sql.split("FROM")[0].replace("SELECT", "").split(",")
        }
        self.assertTrue({"layer_name", "ts", "dur", "jank_type"} <= selected)

    def test_trace_with_zero_frames_is_graceful(self):
        # Header-only CSV and empty stdout both mean zero rows, never a traceback.
        for output in ("layer_name,ts,dur,jank_type,present_type\n", ""):
            with self.subTest(output=output):
                with tempfile.NamedTemporaryFile("w", suffix=".pftrace", delete=False) as handle:
                    handle.write("x")
                    tmp = handle.name
                try:
                    with mock.patch.object(mod.shutil, "which", return_value="/bin/tp"), \
                            mock.patch.object(
                                mod, "run_trace_processor_query", return_value=output
                            ):
                        rc, out = run_main([tmp])
                finally:
                    Path(tmp).unlink()
                self.assertEqual(rc, 1)
                self.assertIn("no frames matched", out)
                self.assertIn("no frame rows", out)

    @unittest.skipIf(
        shutil.which("trace_processor_shell") is not None,
        "trace_processor_shell is installed; fallback path not exercised",
    )
    def test_trace_without_backend_explains(self):
        with tempfile.NamedTemporaryFile("w", suffix=".pftrace", delete=False) as handle:
            handle.write("x")
            tmp = handle.name
        try:
            rc, out = run_main([tmp])
        finally:
            Path(tmp).unlink()
        self.assertEqual(rc, 2)
        self.assertIn("trace_processor_shell", out)


if __name__ == "__main__":
    unittest.main()
