"""Check host traces without a VM, graphical session or graphics libraries."""
import unittest

from host_delivery import console_intervals, delivery_summary, host_events, swap_summary


class Swaps(unittest.TestCase):
    def test_refresh_changes_in_order_without_assuming_a_default(self):
        self.assertEqual(console_intervals(["unknown console_refresh"]), [])
        self.assertEqual(console_intervals(["console_refresh interval 30 ms", "Z swap 1 2",
                                            "console_refresh interval 4 ms"]), [30, 4])

    def test_count_only_active_calls_and_keep_blocking_time_separate(self):
        rows = ["QEMU warning", "Z renderer Example GPU", "Z swap 1 2",
                "Z swap 10000000 11000000", "Z swap 40000000 42000000", "Z swap 50000000 51000000"]
        result = swap_summary(rows, 10_000_000, 50_000_000)
        self.assertEqual(result["renderer"], "Example GPU")
        self.assertEqual(result["calls"], 2)
        self.assertEqual(result["duration_ms"]["max"], 2)
        self.assertEqual(result["interval_ms"]["p50"], 30)

    def test_reject_missing_renderer_bad_clocks_and_overflow(self):
        renderer, swap = "Z renderer Example", "Z swap 10 11"
        for rows in ([], [swap], [renderer], [renderer, "Z swap 1 2"], ["Z renderer ", swap],
                     [renderer, renderer, swap], [renderer, swap, "Z overflow"],
                     [renderer, swap, "Z swap 9 10"], [renderer, "Z swap 11 10"]):
            with self.subTest(rows=rows), self.assertRaises(AssertionError):
                swap_summary(rows, 10, 20)


def switch(resource, stamp, number, key=0):
    return [f"virtio_gpu_cmd_res_xfer_toh_2d res 0x{resource}",
            f"virtio_gpu_cmd_set_scanout id 0, res 0x{resource}, w 1920, h 1080, x 0, y 0",
            f"Z S {stamp} {stamp} {number} {key}",
            f"virtio_gpu_cmd_res_flush res 0x{resource}, w 1920, h 1080, x 0, y 0"]


def paint(stamp, number, key=0):
    return [f"Z P {stamp} {stamp+1} {number} {key}"]


class Delivery(unittest.TestCase):
    def test_draw_before_flush_and_same_id_on_a_key_only_switch(self):
        first = switch(1, 1, 8)
        first.insert(3, *paint(2, 8))
        rows = (["Z S 1 1 -1 -1"] + first + switch(2, 5, 8, 1) + paint(6, 8, 1)
                + switch(1, 10, 9) + paint(11, 9))
        report = delivery_summary(rows, [(8,), (9,)], [(4, 1), (9, 0)], None)
        self.assertEqual(report["switches"], 3)
        self.assertEqual(report["surface_ids"], 2)
        self.assertEqual(report["key_only_switches"], 1)
        self.assertEqual(report["combined_switches"], 1)
        self.assertEqual(report["paint_calls"], 3)
        self.assertEqual(report["paint_ids"], 2)
        self.assertEqual(report["keys_painted"], 2)
        self.assertIsNone(report["painted_without_sample"])

    def test_replacement_and_window_gap_are_distinct(self):
        rows = (switch(1, 1, 8) + switch(2, 2, 9) + paint(3, 9)
                + switch(1, 6, 10) + paint(7, 10))
        report = delivery_summary(rows, [(8,), (9,), (10,)], [], {"unobserved_guest_ids": [8, 9]})
        self.assertEqual(report["replaced_before_paint"], [8])
        self.assertEqual(report["painted_without_sample"], [9])
        self.assertEqual(report["unknown_ids"], [])

    def test_redraw_requests_can_share_one_gtk_frame(self):
        rows = (switch(1, 1, 8) + ["Z Q 2 15 16667", "Z Q 3 15 16667"]
                + switch(2, 5, 9) + ["Z Q 6 15 16667"] + paint(7, 9)
                + switch(1, 10, 10) + ["Z Q 11 16 16667"] + paint(12, 10))
        report = delivery_summary(rows, [(8,), (9,), (10,)], [], None)
        self.assertEqual(report["redraw_requests"], 4)
        self.assertEqual(report["requested_ids"], 3)
        self.assertEqual(report["gtk_refresh_us"], [16667])
        self.assertEqual(report["replaced_after_request"], [8])
        self.assertEqual(report["replaced_in_same_gtk_frame"], [8])

    def test_replacement_without_a_request_is_distinguished(self):
        rows = switch(1, 1, 8) + switch(2, 4, 9) + ["Z Q 5 1 16667"] + paint(6, 9)
        report = delivery_summary(rows, [(8,), (9,)], [], None)
        self.assertEqual(report["replaced_before_paint"], [8])
        self.assertEqual(report["replaced_after_request"], [])
        self.assertEqual(report["replaced_in_same_gtk_frame"], [])

    def test_incomplete_or_contradictory_observations_are_unknown(self):
        rows = (switch(1, 1, 8) + paint(2, -1) + switch(2, 4, 9)
                + switch(1, 6, 11) + paint(7, 11))
        report = delivery_summary(rows, [(8,), (9,), (10,), (11,)], [], {"unobserved_guest_ids": [8, 10]})
        self.assertEqual(report["unknown_ids"], [8, 9, 10])
        self.assertEqual(report["ambiguous_paints"], 1)
        self.assertEqual(report["replaced_before_paint"], [])

    def test_prior_surface_can_be_painted_during_next_transfer(self):
        second = switch(2, 5, 9)
        second.insert(1, *paint(2, 8))
        report = delivery_summary(switch(1, 1, 8) + second + paint(6, 9), [(8,), (9,)], [], None)
        self.assertEqual(report["paint_ids"], 2)

    def test_reject_bad_or_truncated_command_sequences(self):
        a = switch(1, 1, 8)
        b = switch(2, 2, 9)
        for rows in ([], a[1:], a[:-1], a[:2]+a[3:], a[:3]+a[2:], a+a, a[:1]+b[1:],
                     a[:3]+b[3:], a+["Z overflow"], [a[0], a[1].replace("1920", "1280")]):
            with self.subTest(rows=rows), self.assertRaises(AssertionError):
                list(host_events(rows))

    def test_reject_wrong_source_clock_and_missing_last_paint(self):
        a = switch(1, 10, 8)
        for rows in (a, a+paint(11, 9), a+paint(9, 8), a+paint(11, 8)+switch(2, 15, 9),
                     a+["Z Q 9 5 16667"], a+["Z Q 11 5 16667", "Z Q 12 4 16667"]+paint(13, 8)):
            with self.subTest(rows=rows), self.assertRaises(AssertionError):
                delivery_summary(rows, [(8,), (9,)], [], None)


if __name__ == "__main__":
    unittest.main()
