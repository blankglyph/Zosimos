"""Check the timing analysis independently of host speed and the X server."""
import unittest
from unittest.mock import patch
import cadence
from cadence import WARM, distribution, guest_summary, host_trials, pair_trace, window_summary


def sample(start, number, key=0):
    ids = " ".join(str(i) for i in range(number-WARM+1, number+1))
    return f"S {start} {start+1} {key} {ids}"


class Cadence(unittest.TestCase):
    def test_gl_changes_only_the_host_window(self):
        # Intercept the launch before opening a VM or loading any probe.
        launches = []
        for backend in ("gtk", "sdl-gl"):
            with patch("cadence.configure_q35") as configure, patch("cadence.monitor") as monitor, \
                    patch("cadence.boot", side_effect=StopIteration) as boot:
                monitor.return_value.__enter__.return_value = ([], None)
                with self.assertRaises(StopIteration):
                    cadence.measure(backend, 4, 0, "kvm", False, "window")
                self.assertIsNone(boot.call_args.kwargs["env"])
                launches.append((configure.call_args.kwargs, *boot.call_args.args[1:]))
        self.assertEqual(launches[0][0].pop("display"), "gtk,gl=off,show-menubar=off,zoom-to-fit=off")
        self.assertEqual(launches[1][0].pop("display"), "sdl,gl=on")
        self.assertEqual(launches[0], launches[1])
        _, image, devices = launches[1]
        self.assertEqual(image.name, "cadence.img")
        self.assertEqual(devices[:2], ["-device", "virtio-gpu-pci,disable-legacy=on,addr=08.0,xres=1920,yres=1080"])

    def test_host_comparison_reverses_frontend_and_probe_order(self):
        trials = host_trials(["gtk", "sdl-gl"], "compare")
        self.assertEqual(trials[:8], [(backend, mode) for mode in ("window", "both", "trace", "neither")
                                      for backend in ("gtk", "sdl-gl")])
        self.assertEqual(trials[8:], trials[:8][::-1])
        self.assertEqual(host_trials(["gtk"], "both"), [("gtk", "both")])
        self.assertEqual(host_trials(["gtk", "sdl"], None), [("gtk", None), ("sdl", None)])

    def test_pairs_by_sequence_before_counting_distinct_text(self):
        trace = [(0, 5, 1, 0, 6), (-1, 4, 5, 6, 7), ((1 << 32)+8, 1, 2, 3, 8)]
        paired = pair_trace(trace)
        self.assertEqual(paired, [(8, 1, 2, 3, 4, 5, 6, 6, 7, 8, 0, False)])
        result = guest_summary(paired*2 + [(10, 10, 11, 12, 13, 14, 15, 16, 20_000_010, 16, 0, False)], 3)
        self.assertEqual((result["acknowledged"], result["repeated"], result["skipped"]), (2, 1, 1))
        self.assertEqual(result["over_period"], 1)
        self.assertEqual(result["timings_ms"]["through_ack"]["max"], 20)

    def test_early_renderer_release_does_not_count_as_acknowledgement(self):
        view = ((1 << 32)+8, 1, 2, 3, 6)
        result = guest_summary(pair_trace([view, (0, 5, 1, 0, 9), (-1, 4, 5, 9, 30_000_001)]), 1)
        self.assertEqual(result["over_period"], 1)
        self.assertEqual(result["timings_ms"]["through_ack"]["max"], 30)
        self.assertIsNone(result["change_interval_ms"])

    def test_fast_guest_work_can_still_have_a_long_gap(self):
        def frame(number, start):
            return (number, start, start+1, start+2, start+3, start+4, start+5, start+5, start+6, start+7, 0, False)
        first, last = frame(8, 1), frame(10, 30_000_001)
        result = guest_summary([first, frame(8, 16_000_001), last], 3)
        self.assertEqual((result["over_period"], result["gaps_above_25ms"]), (0, 1))
        self.assertEqual(result["change_interval_ms"]["max"], 30)
        with self.assertRaises(AssertionError):
            guest_summary([frame(8, 100), frame(9, 1)], 2)

    def test_rejects_lost_duplicate_and_out_of_order_markers(self):
        scene = (-1, 4, 5, 6, 7)
        view = ((1 << 32)+8, 1, 2, 3, 8)
        switch = (0, 5, 1, 0, 6)
        for records in ([view], [scene, scene], [scene, view, view], [switch, scene, (*view[:-1], 4)],
                        [scene, view], [switch, switch], [scene, switch], [(0, 5, 1, 0, 8), scene, view]):
            with self.assertRaises(AssertionError):
                pair_trace(records)

    def test_separate_hold_from_commit_and_count_early_wake(self):
        view = ((1 << 32)+8, 1, 2, 3, 6)
        scene = (-1, 4, 5, 6, 1_500_006)
        switch = (0, 6, 1, 2_000_006, 500_006)
        records = pair_trace([view, switch, scene])
        result = guest_summary(records*2, 1)
        self.assertEqual((result["holds"], result["interrupted"]), (1, 1))
        self.assertEqual(result["requested_ms"]["max"], 2)
        self.assertEqual(result["held_ms"]["max"], .5)
        self.assertEqual(result["timings_ms"]["commit"]["max"], 1)
        self.assertEqual(result["timings_ms"]["through_ack"]["max"], 1.5)

    def test_reject_unbounded_or_unexplained_wait(self):
        view = ((1 << 32)+8, 1, 2, 3, 6)
        scene = (-1, 4, 5, 6, 3_000_006)
        for phase, due in [(5, 6), (5, 1_000_006), (6, 0), (6, 2_083_340)]:
            with self.assertRaises(AssertionError):
                pair_trace([view, (0, phase, 1, due, 500_006), scene])

    def test_window_sampling_does_not_imply_monitor_refresh(self):
        rows = [sample(1, 7), sample(3, 8), sample(5, 8), "P 6 500 50 10 2", sample(7, 10, 1)]
        result = window_summary(rows, [(8,), (9,), (10,)], [(6, 1)], 3)
        self.assertEqual(result["observed"], 2)
        self.assertEqual(result["unobserved_guest_ids"], [9])
        self.assertEqual(result["keys_observed"], 1)
        self.assertEqual(result["present_skips"], 1)

    def test_incomplete_samples_and_unseen_input(self):
        rows = [sample(1, 7), "S 3 4 0 1 2 3 4 5 6 8", "S 5 6 0 2 3 4 5 6 -1 8", sample(9, 9)]
        result = window_summary(rows, [(8,), (9,)], [(2, 1), (7, 0)], 2)
        self.assertEqual((result["inconsistent_samples"], result["invalid_samples"]), (1, 1))
        self.assertEqual(result["keys_observed"], 0)
        self.assertIsNone(result["input_to_sample_ms"])
        with self.assertRaises(AssertionError):
            window_summary([sample(1, 7), sample(3, 9)], [(8,)], [], 2)

    def test_percentile_is_nearest_rank(self):
        self.assertEqual(distribution(range(1_000_000, 101_000_000, 1_000_000)),
                         dict(p50=50, p95=95, p99=99, max=100))


if __name__ == "__main__":
    unittest.main()
