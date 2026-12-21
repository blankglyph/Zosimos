"""Exercise prediction accounting without a Vulkan driver or VM."""
import unittest

from display_timing import analyze_clock, observations


class ClockReplay(unittest.TestCase):
    records = [
        "H 1 1000000000 16000000 2000",
        "B 8 2 1004000000 1005000000 1",
        "G 8 3900000 5100000 16000000 102000 5000000",
        "H 2 1016050000 16000000 2000",
    ]

    def replay(self, records):
        return analyze_clock(records, {2: 1004100000}, {2})

    def test_measured_exchange(self):
        stats = self.replay(self.records)
        self.assertEqual(stats["matched"], 1)
        self.assertEqual(stats["snapshot_ms"]["max"], 1)
        self.assertEqual(stats["raw_half_width_ms"]["max"], .1)
        self.assertEqual(stats["next_report_error_ms"]["max"], .05)

    def test_skipped_refresh_stays_visible(self):
        stats = self.replay(self.records[:-1]+["H 2 1032000000 16000000 2000"])
        self.assertEqual(stats["next_report_error_ms"]["max"], 16)
        self.assertEqual(stats["outside_half_period"], 1)
        self.assertIsNone(stats["within_half_period_error_ms"])

    def test_unavailable_or_rejected_is_not_success(self):
        self.assertEqual(self.replay([])["predictions"], 0)
        self.assertEqual(self.replay(self.records[:-1])["checked"], 0)
        stats = self.replay(self.records[:2]+["G 8 3900000 5100000 0 0 0"])
        self.assertEqual(stats["rejected"], 1)
        self.assertIsNone(stats["next_report_error_ms"])

    def test_rejects_inconsistent_evidence(self):
        for rows in (self.records+self.records, self.records[1:],
                     self.records[:2]+["G 8 3900000 5100000 16000000 250001 5000000"],
                     self.records[:2]+["G 8 3900000 5100000 16000001 102000 5000000"],
                     self.records[:2]+["G 8 5100000 3900000 0 0 0"]):
            with self.assertRaises(AssertionError):
                self.replay(rows)

    def test_selection_with_early_wake(self):
        plan = "D 8 1000000 3500000 2000000 2 5400000"
        stats = self.replay(self.records+[plan])
        self.assertEqual(stats["combined_batches"], 1)
        self.assertEqual(stats["arrival_to_selection_ms"]["max"], 1)
        self.assertEqual(stats["past_cutoff_ms"]["max"], 0)
        self.assertEqual(stats["selection_to_flush_ms"]["max"], 3.1)
        for invalid in ([plan, plan], [plan.replace("2000000", "6000000")],
                        [plan.replace(" 2 ", " 3 ")]):
            with self.assertRaises(AssertionError):
                self.replay(self.records+invalid)

    def test_four_reports_preserve_refresh_ordinal(self):
        history = [f"H {i} {1000000000-(4-i)*16000000} 16000000 2000" for i in range(1, 5)]
        records = history+["B 8 5 1004000000 1005000000 4", self.records[2],
                           "H 5 1032000000 16000000 2000"]
        stats = analyze_clock(records+["J 8 1016000000"], {5: 1004100000}, {5})
        self.assertEqual(stats["forecast_count"], 1)
        self.assertEqual(stats["forecast_error_ms"]["max"], 16)
        with self.assertRaises(AssertionError):
            analyze_clock(records+["J 8 1016000001"], {5: 1004100000}, {5})

    def test_gap_requires_fresh_history(self):
        # Same projected average, but an invalid gap in the middle.
        times = [950000000, 955000000, 995000000, 1000000000]
        history = [f"H {i} {stamp} 16000000 2000" for i, stamp in enumerate(times, 1)]
        with self.assertRaisesRegex(AssertionError, "discontinuous"):
            analyze_clock(history+["B 8 5 1004000000 1005000000 4", self.records[2],
                                   "J 8 1016000000"], {5: 1004100000}, {5})

    def test_check_against_next_exchange(self):
        later = self.records+["B 9 3 1020000000 1021000000 2"]
        for start, conflicts in ((19900000, 0), (21000000, 1)):
            stats = self.replay(later+[f"G 9 {start} {start+1200000} 0 0 0"])
            self.assertEqual(stats["offset_checks"], 1)
            self.assertEqual(stats["offset_conflicts"], conflicts)

    def test_edited_snapshot_even_if_replaced_before_submission(self):
        frames, active, edits = observations(["F 1 1 7 0", "F 2 5 8 0", "F 3 9 8 1",
                                              "F 4 15 9 1", "F 5 18 9 0"],
                                             {8, 9}, [(4, 1), (16, None)])
        self.assertEqual(frames[3], 9)
        self.assertEqual(active, {2, 3, 4, 5})
        self.assertEqual(edits["edits_received"], 1)
        self.assertEqual(edits["edits_traced"], 0)

    def test_follow_first_edit_into_later_submission(self):
        rows = ["F 1 1000 7 0", "S 1 2000 0", "R 1 3000 0", "W 1 4000",
                "F 2 7000 8 1", "F 3 8000 9 1", "S 3 12000 1", "R 3 14000 1", "W 3 21000"]
        _, _, result = observations(rows, {8, 9}, [(5000, 1)])
        self.assertEqual(result["edits_traced"], 1)
        self.assertEqual(result["key_to_image_ms"]["max"], .002)
        self.assertEqual(result["image_to_selection_ms"]["max"], .005)
        self.assertEqual(result["selection_to_release_ms"]["max"], .002)
        self.assertEqual(result["release_to_wait_ms"]["max"], .007)


if __name__ == "__main__":
    unittest.main()
