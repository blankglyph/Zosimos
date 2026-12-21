"""Replay host presentation events without a display server or VM."""
from pathlib import Path
import tempfile
import unittest

from presenter import analyze, replay


class Presenter(unittest.TestCase):
    first = ["F 1 10 8 0", "S 1 11 0", "C 1 12 0 0 100", "R 1 13 0"]
    last = ["F 2 20 9 1", "S 2 21 1", "R 2 22 1", "C 2 23 0 0 101"]

    def test_release_can_precede_or_follow_completion(self):
        report = analyze(self.first+self.last, 2, [(15, 1)], ["P 25 0 101 2 0"])
        self.assertEqual(report["completed"], 2)
        self.assertEqual(report["keys_completed"], 1)
        self.assertEqual(report["sample_confirmations"], 1)
        self.assertEqual(report["zero_ust"], 2)
        self.assertEqual(report["refresh_counter_gaps"], 0)

    def test_replacement_and_transport_loss_are_distinct(self):
        rows = self.first+["F 2 20 10 1", "F 3 30 11 0", "S 3 31 1", "C 3 32 0 0 103", "R 3 33 1"]
        report = analyze(rows, 4, [(15, 1)])
        self.assertEqual(report["missing_at_receiver"], [9])
        self.assertEqual(report["replaced"], [10])
        self.assertEqual(report["keys_completed"], 0)
        self.assertEqual(report["refresh_counter_gaps"], 1)

    def test_skip_is_not_a_displayed_image(self):
        report = analyze(self.first[:2]+["C 1 12 2 0 100", "R 1 13 0"]+self.last, 2, [])
        self.assertEqual(report["skipped_serials"], [1])
        self.assertEqual(report["without_completion"], [8])
        self.assertEqual(report["completed"], 1)

    def test_no_second_submission_or_early_reuse(self):
        # Neither signal substitutes for the other.
        for i in (2, 3):
            with self.assertRaisesRegex(AssertionError, "overlapping"):
                analyze(self.first[:2]+[self.first[i], "F 2 20 9 1", "S 2 21 0"], 2, [])
        with self.assertRaisesRegex(AssertionError, "overlapping"):
            analyze(self.first[:2]+self.last, 2, [])

    def test_stale_malformed_or_truncated(self):
        for bad in ("C 2 22 0 0 99", "R 2 22 0", "R 1 12 1", "S 1 11 2", "C 1 9 0 0 100", "F 1 10 8 0"):
            with self.assertRaises(AssertionError):
                analyze(self.first[:2]+[bad]+self.first[2:]+self.last, 2, [])
        for rows in (self.first[:-1], self.first[:2], self.first+["F 2 20 -1 1"]):
            with self.assertRaises(AssertionError):
                analyze(rows, 1, [])
        with self.assertRaisesRegex(AssertionError, "inconsistent X11"):
            analyze(self.first, 1, [], ["P 100 0 101 1 0"])

    def test_bounded_prefix(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/"test.present"
            raw = "\n".join(self.first)+"\n"
            path.write_text(raw+"F 2 100 -1 -1\n")
            report = dict(producer=dict(sent=1), presenter_end_bytes=len(raw))
            self.assertEqual(replay(path, report, [])["completed"], 1)
            for limit in (0, len(raw)-1, 100000, 1 << 26):
                report["presenter_end_bytes"] = limit
                with self.assertRaises(AssertionError):
                    replay(path, report, [])


class VulkanPresenter(unittest.TestCase):
    start = ["V 4 0 0 16666666 3", "F 1 10 8 0", "S 1 11 0", "R 1 12 0", "W 1 13"]
    end = ["F 2 20 9 1", "S 2 21 1", "R 2 22 1", "W 2 8000015"]
    times = ["T 1 1000000000", "T 2 1033333333"]

    def test_delayed_driver_reports_have_their_own_clock(self):
        report = analyze(self.start+self.end+self.times, 2, [(15, 1)], vulkan=True)
        self.assertEqual(report["timed_ids"], 2)
        self.assertEqual(report["long_intervals"], 1)
        self.assertEqual(report["stage_interval_ms"]["p99"], 33.333)
        self.assertEqual(report["keys_waited"], 1)
        self.assertEqual(report["input_to_wait_ms"]["max"], 8)

    def test_untimed_and_replaced_are_separate(self):
        rows = self.start[:2]+self.end+["T 2 0"]
        report = analyze(rows, 2, [], vulkan=True)
        self.assertEqual(report["timed_ids"], 0)
        self.assertEqual(report["replaced"], [8])
        self.assertEqual(report["untimed_ids"], [9])
        self.assertEqual(report["zero_timestamps"], 1)
        self.assertIsNone(report["stage_interval_ms"])

    def test_invalid_or_incomplete_feedback(self):
        for rows in (self.start[1:]+self.times[:1], self.start[:-1], self.start,
                     self.start[:-2]+["W 1 12", "R 1 13", self.times[0]],
                     self.start[:-1]+self.end+self.times,
                     self.start+self.times[:1]*2, self.start+self.times[1:],
                     self.start+self.end+[self.times[0], "T 2 100"],
                     self.start[:-1]+["W 1 11", self.times[0]],
                     self.start[:-1]+["W 1 24"]+self.end+self.times):
            with self.subTest(rows=rows), self.assertRaises(AssertionError):
                analyze(rows, 2 if self.end[0] in rows else 1, [], vulkan=True)

    def test_bad_setup_or_slot(self):
        for header in ("V 1 0 0 16666666 3", "V 4 0 0 0 3", "V 4 1 0 16666666 9"):
            with self.assertRaisesRegex(AssertionError, "configuration"):
                analyze([header]+self.start[1:]+self.times[:1], 1, [], vulkan=True)
        with self.assertRaisesRegex(AssertionError, "overlapping"):
            analyze(self.start[:2]+["S 1 11 2"], 1, [], vulkan=True)


class LatestReadyPresenter(unittest.TestCase):
    header = "L 4 0 0 16666666 4"
    first = ["F 1 1 7 0", "S 1 3 0 2", "R 1 5 0 4", "W 1 6", "T 1 1000000000"]
    two = ["F 2 7 8 1", "S 2 9 1 8", "R 2 11 1 10",
           "F 3 12 9 1", "S 3 14 2 13", "R 3 16 2 15"]
    done = ["W 2 18", "W 3 20", "T 2 0", "T 3 1016666666"]

    def replay(self, rows):
        return analyze([self.header]+self.first+rows, 2, [(7, 1)], vulkan=True, latest_ready=True)

    def test_replaced_wait_cannot_confirm_an_edit(self):
        stats = self.replay(self.two+self.done)
        self.assertEqual(stats["peak_outstanding"], 2)
        self.assertEqual(stats["queued_before_prior_wait"], 1)
        self.assertEqual(stats["submitted"], 2)
        self.assertEqual(stats["timed_ids"], 1)
        self.assertEqual(stats["untimed_ids"], [8])
        self.assertEqual(stats["replaced"], [])
        self.assertEqual(stats["keys_waited"], 1)
        # Cancellation of the first presentation cannot account for a key.
        changed = self.two.copy()
        changed[3] = "F 3 12 9 0"
        self.assertEqual(self.replay(changed+self.done)["keys_waited"], 0)

    def test_wait_during_upload_and_late_reports(self):
        rows = self.two[:-1]+["W 2 15", self.two[-1], "T 2 1016666666",
                              "T 3 1033333332", "W 3 20"]
        stats = self.replay(rows)
        self.assertEqual(stats["timed_ids"], 2)
        self.assertEqual(stats["queued_before_prior_wait"], 0)

    def test_multiple_reports_are_not_extra_distinct_updates(self):
        rows = self.two.copy()
        rows[0] = "F 2 7 9 1"
        stats = self.replay(rows+self.done[:2]+["T 2 1016666666", "T 3 1018000000"])
        self.assertEqual(stats["active_stage_reports"], 2)
        self.assertEqual(stats["intervals_below_half_period"], 1)
        self.assertEqual(stats["timed_ids"], 1)
        self.assertIsNone(stats["stage_interval_ms"])

    def test_refuse_third_request_and_invalid_lifetimes(self):
        for rows in (self.two+["F 4 17 9 1", "S 4 19 1 18"]+self.done,
                     self.two[:2]+self.two[3:]+self.done,
                     self.two+["W 3 18", "W 2 20"]+self.done[2:],
                     self.two+["W 2 9"]+self.done[1:],
                     self.two+self.done[:-1], self.two+self.done+[self.done[-1]],
                     self.two[:2]+["R 2 11 1 12"]+self.two[3:]+self.done,
                     self.two[:4]+["S 3 14 2 10"]+self.two[5:]+self.done,
                     self.two+self.done[:2]+["T 2 1016666666", "T 3 1016666666"]):
            with self.subTest(rows=rows), self.assertRaises(AssertionError):
                self.replay(rows)

    def test_require_explicit_mode_and_display_stage(self):
        for header in ("V 4 0 0 16666666 4", "L 2 0 0 16666666 4", "L 4 0 0 16666666 3"):
            self.header = header
            with self.assertRaisesRegex(AssertionError, "configuration"):
                self.replay(self.two+self.done)


if __name__ == "__main__":
    unittest.main()
