"""Exercise the installed benchmark readout without a display or VM."""
import json
from pathlib import Path
import tempfile
import unittest

from mvp_cadence import RIGHT, TRACE_BYTES, analyze_window, installed_delivery, measure, receipt
from refresh import correlate, replay
from test_display import terminal_grid
from test_cadence import sample
from test_host_delivery import paint, switch


def frame(sent, skipped=0, late=0, *, crossed=0):
    rows = ["", "", "", "", f"sent {sent:05} skipped {skipped:05}",
            f"late 1ms {late:05} crossed {crossed:05}",
            "max us wake 0000001853 write 0000000452"]
    pixels = bytearray(1920*1080*3)
    for start, data in terminal_grid(rows, False, area=RIGHT):
        pixels[start:start+len(data)] = data
    return pixels


class InstalledCadence(unittest.TestCase):
    def test_completed_writes_and_unseen_images_are_independent(self):
        result, text = receipt(frame(239, 1, 1, crossed=1), 4, 60000)
        self.assertEqual(result, dict(due=240, sent=239, skipped=1, late_1ms=1, crossed=1,
                                      max_wake_us=1853, max_write_us=452))
        self.assertEqual((len(text), text[0][:5], text[3][:5]), (8, "00243", "00246"))
        rows = [sample(i*2, i)+" "+"".join(str(int(j == 25)) for j in range(i-6, i+1))
                for i in range(7, 247) if i not in (25, 33)]
        view = analyze_window(rows, [], result)
        self.assertEqual(view["unobserved_write_ids"], [25, 33])
        self.assertEqual(view["unobserved_late_ids"], [25])
        self.assertEqual(view["unknown_timing_ids"], [])

    def test_fractional_refresh(self):
        self.assertEqual(receipt(frame(35982), 600, 59970)[0]["due"], 35982)
        self.assertEqual(receipt(frame(240), 4, 59970)[0]["due"], 240)

    def test_unknown_and_conflicting_flags(self):
        rows = [sample(1, 7)+" 0000000", sample(3, 9)+" 00000?0"]
        view = analyze_window(rows, [], dict(sent=2, late_1ms=1))
        self.assertEqual(view["unknown_timing_ids"], [8])
        for flag in ("0000000", "0000011", "000000", "000000z"):
            with self.assertRaises(AssertionError):
                analyze_window(rows+[sample(5, 9)+" "+flag], [], dict(sent=2, late_1ms=1))

    def test_interrupted_window_sample_invalidates_the_run(self):
        rows = [sample(1, 8)+" 0000000", sample(3, 9)+" 0000000", "E 5 error=8 map=0 width=1920 height=1080"]
        with self.assertRaisesRegex(AssertionError, "interrupted at 5 ns"):
            analyze_window(rows, [], dict(sent=2, late_1ms=0))

    def test_command_cannot_stand_in_for_an_unseen_backspace(self):
        rows = [sample(1, 7, 1)+" 0000000", sample(7, 8, 0)+" 0000000"]
        for keys in ([(3, 0)], [[3, 0]]):  # Live injection and JSON replay
            result = analyze_window(rows, keys, dict(sent=1, late_1ms=0), [5])
            self.assertEqual((result["keys_observed"], result["keys_offered"]), (0, 1))

    def test_corrupt_or_incomplete_counters_fail(self):
        for pixels in (frame(241), frame(240, crossed=241), frame(240, late=241), bytes(1920*1080*3)):
            with self.assertRaises(AssertionError):
                receipt(pixels, 4, 60000)


class RefreshCounter(unittest.TestCase):
    # Both clocks are local receipt times in these examples. Zero UST
    # and wildly different server epochs must give identical matches.
    @staticmethod
    def notifications(counts):
        return [f"{i} {10*i} {msc} {i%2*5000000000}\n" for i, msc in enumerate(counts, 1)]

    @staticmethod
    def reads(numbers):
        return [(10*i+d, 10*i+d+1, number) for i, number in enumerate(numbers, 2) for d in (-2, 1)]

    def test_repeats_discard_holds_and_counter_gaps(self):
        reads = self.reads([7, 7, 8, 8, 10, 10])
        result = correlate(self.notifications(range(1, 9)), reads, 3)
        self.assertEqual(result["notifications"], 6)
        self.assertEqual(result["zero_ust"], 3)
        self.assertEqual(result["adjacent_repeats"], 1)
        self.assertEqual(result["repeats_matching_both_sides"], 1)
        self.assertEqual(result["adjacent_jumps"], 1)
        self.assertEqual(result["distinct_after"], 2)
        self.assertFalse(result["physical_verified"])
        gaps = correlate(self.notifications([1, 2, 3, 4, 6, 9, 10, 11]), reads, 3)
        self.assertEqual((gaps["counter_gaps"], gaps["missing_notifications"]), (2, 3))
        self.assertEqual((gaps["adjacent_repeats"], gaps["adjacent_jumps"]), (0, 0))

    def test_jitter_is_separate_from_counter_loss(self):
        rows = self.notifications(range(1, 8))
        rows[3] = "4 33 4 0\n"
        result = correlate(rows, self.reads([7, 8, 9, 10, 11]), 4)
        self.assertEqual(result["missing_notifications"], 0)
        self.assertEqual((result["short_consecutive_receipts"], result["long_consecutive_receipts"]), (1, 1))

    def test_uncertain_reads_are_not_confirmations(self):
        reads = self.reads([7, 8, 9, 10])
        reads[2] = (28, 29, 7)
        reads.insert(5, (39, 41, None))
        result = correlate(self.notifications(range(1, 7)), reads, 3)
        self.assertEqual(result["changed_across_receipt"], 1)
        self.assertEqual(result["unreadable_brackets"], 1)
        self.assertEqual(result["distinct_after"], 3)
        self.assertEqual(result["distinct_matching_both_sides"], 1)
        reads[3] = (31, 32, None)
        result = correlate(self.notifications(range(1, 7)), reads, 3)
        self.assertEqual(result["distinct_after"], 2)
        self.assertEqual(result["unreadable_brackets"], 2)
        self.assertEqual(result["adjacent_jumps"], 0)

    def test_bad_or_incomplete_counters_fail_closed(self):
        reads = self.reads([7, 8, 9])
        rows = self.notifications(range(1, 6))
        for bad in ([], self.notifications(range(5)), rows[1:], rows[:-1], rows[:2]+rows[3:], rows[:-1]+[rows[-1].strip()],
                    self.notifications([1, 2, 2, 3, 4]), self.notifications([1, 3, 2, 4, 5]),
                    rows[:2]+["3 19 3 0\n"]+rows[3:]):
            with self.assertRaises(AssertionError):
                correlate(bad, reads, 2)
        with self.assertRaisesRegex(AssertionError, "warm-up"):
            correlate(rows, self.reads([8, 9, 9]), 2)
        with self.assertRaisesRegex(AssertionError, "final"):
            correlate(rows, reads, 3)
        with self.assertRaisesRegex(ValueError, "requires"):
            measure("kvm", 4, 60000, True, False, refresh=True)

    def test_replay_checks_the_original_window_report(self):
        rows = [sample(t, n)+" 0000000\n" for t, _, n in self.reads([7, 8, 9])]
        producer = dict(sent=2, late_1ms=0)
        report = dict(window=analyze_window(rows, [], producer), producer=producer, keys=[],
                      write_commands_ns=[], refresh_trace=True)
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)/"test.json"
            path.write_text(json.dumps(report))
            path.with_suffix(".window").write_text("".join(rows))
            path.with_suffix(".refresh").write_text("".join(self.notifications(range(1, 6))))
            self.assertEqual(replay(path)["distinct_matching_both_sides"], 2)
            path.with_suffix(".window").write_text("".join(rows[1:]))
            with self.assertRaisesRegex(AssertionError, "disagree"):
                replay(path)


def switched(resource, stamp, number, flags="0000000", key=0):
    rows = switch(resource, stamp, number, key)
    rows[2] += " "+flags
    return rows


class InstalledDelivery(unittest.TestCase):
    ready = ["Z V 1 0 1712 1371", "Z V 2 1 1920 1371"]

    def analyze(self, rows, sent=1, late=0, view=None, limit=None, keys=(), writes=()):
        with tempfile.TemporaryDirectory() as folder:
            log = Path(folder)/"trace"
            log.write_text("\n".join(rows)+"\n")
            report = dict(producer=dict(sent=sent, late_1ms=late), keys=keys, write_commands_ns=writes,
                          window=view, trace_end_bytes=log.stat().st_size if limit is None else limit)
            # Startup and receipt writes have no corresponding QMP trace.
            with log.open("a") as f:
                f.write("Z S 99 99 -1 -1\nZ V 100 0 1 1\n")
            return installed_delivery(log, report)

    def test_distinguish_skipped_switch_replaced_image_and_unseen_paint(self):
        rows = (self.ready + switched(1, 3, 9, "0000010") + ["Z Q 4 42 16667"]
                + switched(2, 5, 10, "0000100") + ["Z Q 6 42 16667"] + paint(7, 10)
                + switched(1, 9, 11, "0001000") + paint(10, 11))
        view = dict(unobserved_write_ids=[8, 9, 10], late_ids=[8], unknown_timing_ids=[])
        d = self.analyze(rows, 4, 1, view)
        self.assertEqual(d["without_switch"], [8])
        self.assertEqual(d["late_without_switch"], [8])
        self.assertEqual(d["replaced_before_paint"], [9])
        self.assertEqual(d["replaced_in_same_gtk_frame"], [9])
        self.assertEqual(d["painted_without_sample"], [10])
        self.assertEqual(d["unknown_ids"], [])

    def test_no_x11_and_mixed_paint(self):
        rows = (self.ready + switched(2, 3, 8, "0000001") + paint(4, -1)
                + switched(1, 6, 9, "0000010") + paint(7, 9))
        d = self.analyze(rows, 2, 1)
        self.assertIsNone(d["painted_without_sample"])
        self.assertEqual(d["unknown_ids"], [8])
        self.assertEqual(d["replaced_before_paint"], [])

    def test_window_contradictions_are_not_replacements(self):
        rows = self.ready + switched(2, 3, 9) + switched(1, 6, 10) + paint(7, 10)
        view = dict(unobserved_write_ids=[], late_ids=[], unknown_timing_ids=[])
        d = self.analyze(rows, 3, 0, view)
        self.assertEqual(d["unknown_ids"], [8, 9])
        self.assertEqual(d["without_switch"], [])
        self.assertEqual(d["replaced_before_paint"], [])

    def test_reject_disagreement_and_missing_timing(self):
        rows = self.ready + switched(1, 3, 8, "0000001") + paint(4, 8)
        with self.assertRaisesRegex(AssertionError, "producer"):
            self.analyze(rows)
        with self.assertRaisesRegex(AssertionError, "X11"):
            self.analyze(rows, late=1, view=dict(unobserved_write_ids=[], late_ids=[], unknown_timing_ids=[]))
        with self.assertRaisesRegex(AssertionError, "missing GTK image timing"):
            self.analyze(self.ready+switch(1, 3, 8)+paint(4, 8))

    def test_reject_unavailable_or_truncated_trace(self):
        data = switched(1, 3, 8)+paint(4, 8)
        for rows in (data, ["Z V 2 1 100 100"]+data, self.ready+data+["Z overflow"],
                     self.ready+data+["Z V 1 1 1920 1080"],
                     self.ready+data+["Z V 6 0 1920 1080", "Z V 9 1 1920 1080"]):
            with self.assertRaises(AssertionError):
                self.analyze(rows)
        for size in (0, 2, TRACE_BYTES, TRACE_BYTES+1):
            with self.assertRaises(AssertionError):
                self.analyze(self.ready+data, limit=size)
        for seconds, rate, window in ((64, 50000, True), (60, 60001, True), (4, 60000, False)):
            with self.assertRaises(ValueError):
                measure("kvm", seconds, rate, window, False, mode="trace")

    def test_saving_does_not_complete_a_missing_key_at_paint(self):
        rows = (self.ready + switched(1, 3, 8, key=1) + paint(4, 8, 1)
                + switched(2, 9, 9) + paint(10, 9))
        d = self.analyze(rows, 2, keys=[(6, 0)], writes=[8])
        self.assertEqual(d["keys_painted"], 0)


if __name__ == "__main__":
    unittest.main()
