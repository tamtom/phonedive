import unittest

from benchmark import summarize


class BenchmarkTests(unittest.TestCase):
    def test_summary_separates_failures_and_ignores_unrecognized_content(self):
        values = [f"PD_METRIC dispatch_ms={i} ok=1" for i in range(1, 21)]
        values += ["PD_METRIC dispatch_ms=600 ok=0", "PD_METRIC dispatch_ms=42",
                   "PD_METRIC unknown=3", "SECRET PD_METRIC first_frame_ms=13 PRIVATE"]
        self.assertEqual(summarize(values), {
            "dispatch_ms": {"samples": 21, "failed": 1, "median_ms": 10.5, "p95_ms": 19}
        })

    def test_failed_attempt_does_not_count_as_fast_success(self):
        report = summarize(["PD: PD_METRIC test_tap_ms=2 ok=0", "PD_METRIC channel_ms=312"])
        self.assertIsNone(report["test_tap_ms"]["median_ms"])
        self.assertEqual(report["channel_ms"]["p95_ms"], 312)
