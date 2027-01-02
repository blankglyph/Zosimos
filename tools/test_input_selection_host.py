"""Host-only checks for the selection fixture. No kit extraction, GDB attach or guest."""
from contextlib import contextmanager, redirect_stdout
import io
import shutil
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

from test_grid import BANNER, PROMPT, Grid

import test_input_selection as journey
from test_input_controls import verify_cancel


def replay(root):
    staging = root/"compositor"
    staging.mkdir()
    for path in Path("user/compositor").resolve().glob("*.odin"):
        (staging/path.name).symlink_to(path)
    (staging/"selection_trace_test.odin").symlink_to(Path("tools/selection_trace.odin").resolve())
    for case in ("same", "other", "expiry", "escape"):
        (root/case).mkdir()
    subprocess.run(["odin", "test", str(staging), "-collection:os=shared", "-thread-count:1",
                    "-define:GPU_GRID=true", "-define:OFFLINE_KIT=true", "-define:ODIN_TEST_THREADS=1",
                    "-define:ODIN_TEST_RANDOM_SEED=7", "-define:ODIN_TEST_NAMES=selection_trace",
                    f"-define:SELECTION_DIR={root}", f"-out:{root/'trace'}"], check=True)


class TraceChecks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.root = Path(tmp.name).resolve()
        replay(cls.root)

    def test_paired_compositor_bytes(self):
        for case in ("same", "other", "expiry"):
            with self.subTest(case=case):
                result = journey.verify_order(self.root/case, case)
                self.assertEqual(result["after"], 48 if case == "same" else 47)
                self.assertEqual(result["window"], 11 if case == "same" else 12)
        self.assertEqual(journey.verify_order(self.root/"other", "save")["window"], 12)

    @contextmanager
    def change(self, case, name, offset, kind, value):
        path = self.root/case/name
        original = path.read_bytes()
        data = bytearray(original)
        struct.pack_into("<"+kind, data, offset, value)
        path.write_bytes(data)
        try:
            yield
        finally:
            path.write_bytes(original)

    def test_missed_interleaving_is_inconclusive(self):
        for name, pos in (("held.stream", 16), ("held.stream", 24), ("held.reader", 152+32)):
            with self.subTest(name=name, offset=pos), self.change("other", name, pos, "Q", 0):
                with self.assertRaises(journey.Inconclusive):
                    journey.verify_order(self.root/"other", "other")
        with tempfile.TemporaryDirectory() as tmp, self.assertRaises(journey.Inconclusive):
            journey.verify_order(Path(tmp), "other")

    def test_escape_must_clear_the_held_enter_before_the_answer(self):
        def check():
            return journey.verify_order(self.root/"escape", "other", escape=True)

        self.assertEqual(check()["after"], 47)
        for file, offset, code, value in (
            ("escape", 8, "H", 28), ("cancel.stream", 16, "Q", 0),
            ("cancel.stream", 145, "B", 0),
            ("cancel.reader", 11, "B", 1), ("cancel.reader", 8021, "B", 1),
            ("cancel.order", 0, "Q", 48), ("result.stream", 48, "Q", 12),
            ("result.order", 0, "Q", 48), ("ready", 0, "Q", 1),
        ):
            with self.subTest(file=file, offset=offset), self.change("escape", file, offset, code, value):
                with self.assertRaises(AssertionError):
                    check()

    def test_host_withdrawal_requires_an_unresolved_press_and_no_delivery(self):
        # Model the window handoff with genuine reader records. Expiry
        # has the same final cancellation but lacks the notice witness.
        folder = self.root/"withdraw"
        shutil.copytree(self.root/"expiry", folder)
        with self.change("withdraw", "question", 8, "I", 2):
            def check():
                return journey.verify_order(folder, "other", withdraw=True)

            with self.assertRaises(journey.Inconclusive):
                check()
            for field in ("order", "stream", "reader"):
                shutil.copyfile(folder/("held."+field), folder/("notice."+field))
            self.assertEqual(check()["after"], 47)
            for file, offset, code, value in (
                ("notice.stream", 16, "Q", 0), ("notice.stream", 24, "Q", 0),
                ("notice.reader", 8021, "B", 0), ("notice.order", 0, "Q", 48),
                ("result.order", 0, "Q", 48), ("ready", 0, "Q", 1), ("action", 0, "Q", 10),
            ):
                with self.subTest(file=file, offset=offset), self.change("withdraw", file, offset, code, value):
                    with self.assertRaises(AssertionError):
                        check()

    def test_interrupt_requires_new_foreground_during_the_same_press(self):
        # Keep the real press and answer. Model the right terminal reporting
        # a cancellation and returning to a new foreground generation.
        folder = self.root/"cancel"
        shutil.copytree(self.root/"same", folder)
        stream = bytearray((folder/"held.stream").read_bytes())
        struct.pack_into("<Q", stream, 64, 12)
        for name in ("cancel", "fresh"):
            (folder/(name+".stream")).write_bytes(stream)
        (folder/"status").write_bytes(struct.pack("<QIII20x", 12, 1, 0, 1))
        (folder/"fresh").write_bytes(struct.pack("<QIII20x", 13, 1, 0, 0))
        with redirect_stdout(io.StringIO()):
            verify_cancel(folder)
        for file, offset, code, value in (
            ("status", 16, "I", 0), ("cancel.stream", 16, "Q", 0),
            ("fresh", 0, "Q", 12), ("fresh", 16, "I", 1), ("fresh.stream", 16, "Q", 0),
            ("result.stream", 42, "B", 1), ("result.stream", 48, "Q", 11),
        ):
            with self.subTest(file=file, offset=offset), self.change("cancel", file, offset, code, value):
                with self.assertRaises(AssertionError):
                    verify_cancel(folder)

    def test_single_faults_cannot_pass_as_missed_schedules(self):
        for case, name, pos, kind, value in (
            ("other", "answer", 8, "Q", 99),       # old ticket
            ("other", "answer", 88, "I", 300),     # wrong aim
            ("other", "answer", 96, "Q", 11),      # different window
            ("other", "answer", 120, "Q", 13),     # changed mapping
            ("other", "key", 0, "Q", 2),           # stale generation
            ("other", "key", 8, "H", 30),          # different physical key
            ("other", "result.stream", 160, "Q", 12),  # spurious title hold
            ("other", "held.reader", 160, "H", 97),  # wrong translated byte
            ("other", "held.reader", 192, "Q", 48),  # eligible too early
            ("other", "held.reader", 217, "B", 0),   # missing dependency
            ("other", "held.order", 0, "Q", 48),
            ("other", "result.order", 0, "Q", 48), # old Enter escaped
            ("same", "result.order", 0, "Q", 49),  # duplicate Enter
            ("same", "result.order", 0, "Q", 47),  # swallowed Enter
            ("other", "ready", 0, "Q", 1),
            ("other", "result.reader", 8023, "B", 0),
            ("same", "result.reader", 160, "H", 97),
            ("other", "pickup", 8, "Q", 11),
            ("expiry", "action", 0, "Q", 10),
            ("expiry", "result.stream", 48, "Q", 12),
        ):
            with self.subTest(case=case, field=name, offset=pos), self.change(case, name, pos, kind, value):
                with self.assertRaises(AssertionError) as raised:
                    journey.verify_order(self.root/case, case)
                self.assertIs(type(raised.exception), AssertionError)

    def test_witness_is_fresh_and_enter_is_sent_once(self):
        @contextmanager
        def fake_run(trace):
            self.assertTrue((trace/"debug").is_symlink())
            self.assertFalse((trace/"delayed").exists())
            (trace/"delayed").touch()

            def finish():
                self.assertEqual(g.events, [("left", True), ("ret", True), ("ret", False)])
                if miss:
                    raise subprocess.TimeoutExpired("debugger", 10)
                shutil.copytree(self.root/"other", trace, dirs_exist_ok=True)
            yield finish

        with patch.object(journey, "BUILD", self.root), patch.object(journey, "plan_for") as plan, \
                redirect_stdout(io.StringIO()):
            plan.return_value.run = fake_run
            for miss in (True, False):
                g = ScriptGrid()
                if miss:
                    with self.assertRaises(journey.Inconclusive):
                        journey.scheduled_enter(g, self.root, {}, "other")
                else:
                    journey.scheduled_enter(g, self.root, {}, "other")
                    self.assertEqual(g.events[-1], ("left", False))
            traces = list(self.root.glob("selection-other-*"))
            self.assertEqual(len(traces), 2)
            self.assertFalse(any((p/"debug").is_symlink() for p in traces))

    def test_ambiguous_aim_and_unplanned_revocation(self):
        with self.change("other", "answer", 96, "Q", 0), self.change("other", "answer", 128, "I", 0):
            with self.assertRaises(journey.Inconclusive):
                journey.verify_order(self.root/"other", "other")
        with self.assertRaises(journey.Inconclusive):
            journey.verify_order(self.root/"expiry", "other")


class ScriptGrid(Grid):
    """Use the real key encoding and paired screen builder with no monitor."""
    def __init__(self, counts=(10, 11, 12, 14), fault=None):
        self.counts = iter(counts)
        self.fault = fault
        self.events, self.rates, self.frames = [], [], {}
        super().__init__(self.record, "script", single=False)

    def record(self, command, **kwargs):
        if command == "input-send-event":
            for event in kwargs["events"]:
                data = event["data"]
                if event["type"] == "btn":
                    self.events.append((data["button"], data["down"]))
                elif event["type"] == "key":
                    self.events.append((data["key"]["data"], data["down"]))
        elif command == "query-blockstats":
            return [dict(device="boot", stats=dict(wr_operations=900)),
                    dict(device="data0", stats=dict(wr_operations=next(self.counts)))]
        elif command == "block_set_io_throttle":
            assert kwargs["device"] == "data0"
            self.rates.append(kwargs["iops_wr"])
        else:
            assert command == "qmp_capabilities"

    def key(self, *codes):
        self.send_key(*codes)

    def verify_pixels(self, step, expected, timeout=15, *, alternative=None, bottoms=()):
        assert expected

    def verify_pair(self, step, active, left, right, lost=None, **kwargs):
        super().verify_pair(step, active, left, right, lost=lost, **kwargs)
        self.frames[step] = (active, lost, left[:], right[:])
        if step == "selected-saving" and self.fault:
            raise AssertionError("wrong frame")
        if step.endswith("-early"):
            assert self.fault == "early" and left[-6:] == [">   1 left base", "", "", "", "", "Saved r2 durable."]


def interleave(grid, folder, images, case):
    journey.button(grid, True)
    grid.send_key("ret")
    journey.button(grid, False)


class ScriptChecks(unittest.TestCase):
    def setUp(self):
        enter = patch.object(journey, "scheduled_enter", interleave)
        enter.start()
        self.addCleanup(enter.stop)

    def test_drafts_and_actions(self):
        for case in ("immediate", "other", "expiry", "same"):
            g = ScriptGrid()
            journey.shell_case(g, None, None, case)
            a = [BANNER, PROMPT+"echo left"]
            b = [BANNER, PROMPT+"echo right"]
            if case == "same":
                a += ["left", PROMPT]
                self.assertEqual(g.frames["same-once"], (0, None, a, b))
            if case == "expiry":
                self.assertEqual(g.frames["warning"], (None, 0, a, b))
                self.assertEqual(g.frames["still-blocked"], g.frames["warning"])
                self.assertEqual(g.frames["recovered"], (0, None, a, b))
            self.assertEqual(g.frames["selected"], (1, None, a, b))
            after = [BANNER, PROMPT+"echo rightz", "rightz", PROMPT]
            self.assertEqual(g.frames["right-once"], (1, None, a, after))
            self.assertEqual(g.frames["left-intact"], (0, None, a, after))
            if case != "same":
                self.assertEqual(g.frames["left-once"], (0, None, a+["left", PROMPT], after))
            actions = g.events[g.events.index(("left", True)):]
            expected = {"immediate": 2, "same": 2, "other": 3, "expiry": 4}
            self.assertEqual(actions.count(("ret", True)), expected[case])
            self.assertEqual(actions.count(("ret", False)), expected[case])
            self.assertEqual(actions.index(("left", False)), 1 if case == "immediate" else 3)

    def test_pixels_reject_wrong_focus_lost_text_and_duplicate_submission(self):
        g = ScriptGrid()
        journey.shell_case(g, None, None, "other")
        _, _, left, right = g.frames["right-once"]
        grid = Grid(Mock(), "offline", single=False)
        from test_floating import LEFT, RIGHT, redraw
        panes = [(LEFT, left, False, None), (RIGHT, right, True, None)]
        for floating in (True, False):
            frame = redraw(panes, floating=floating)
            with patch("test_grid.capture", return_value=frame):
                grid.verify_pair("complete", 1, left, right, timeout=0)
                frame[(711*1920+1649)*3] ^= 1
                with self.assertRaises(AssertionError):
                    grid.verify_pair("incomplete", 1, left, right, timeout=0)
        frame = redraw(panes)
        with patch("test_grid.capture", return_value=frame):
            grid.verify_pair("match", 1, left, right, timeout=0)
            for focus, a, b in ((0, left, right), (1, left+["left", PROMPT], right),
                                (1, left, right+[PROMPT]), (1, left, right+["rightz", PROMPT]),
                                (1, left[:-1]+[PROMPT], right)):
                with self.assertRaises(AssertionError):
                    grid.verify_pair("mismatch", focus, a, b, timeout=0)

    def test_publication_overlap_and_cleanup(self):
        g = ScriptGrid()
        with redirect_stdout(io.StringIO()):
            journey.save_case(g, None, None)
        self.assertEqual(g.rates, [4, 0])
        active, lost, a, b = g.frames["sibling-once"]
        self.assertEqual((active, lost), (1, None))
        self.assertEqual((a[-6], a[-1]), (">   1 left base", "Saving... You can keep editing."))
        self.assertEqual(b, [BANNER, PROMPT+"echo rightz", "rightz", PROMPT])
        saved = a[:-1]+["Saved r2 durable."]
        self.assertEqual(g.frames["durable"], (1, None, saved, b))
        self.assertEqual(g.frames["active-clean"], (0, None, saved, b))
        self.assertEqual(g.frames["quit-clean"], (0, None, a[:-6]+["saved revision 2 (durable)", PROMPT], b))
        for fault, counts, error in (("early", (1, 2), journey.Inconclusive),
                                     ("wrong", (1, 2), AssertionError),
                                     (None, (1, 2, 3, 3), journey.Inconclusive),
                                     (None, (1, 2, 5, 4), AssertionError)):
            g = ScriptGrid(counts, fault)
            with redirect_stdout(io.StringIO()), self.assertRaises(AssertionError) as raised:
                journey.save_case(g, None, None)
            self.assertIs(type(raised.exception), error)
            self.assertEqual(g.rates, [4, 0])

    def test_cold_identity_revision_contents_and_exit_gate_reporting(self):
        def disk(oid=6, data=b"left base", revision=2, identity=77):
            obj = Mock(identity=identity, paths={"projects/focus.txt": oid},
                       entries={oid: (0,)*7+(revision,)})
            obj.read.return_value = data
            return obj

        @contextmanager
        def warm(folder, name, args, *, enabled):
            assert not enabled
            yield ScriptGrid(), Mock(wait=Mock(return_value=0)), None

        @contextmanager
        def cold(folder, name, machine):
            grid = ScriptGrid()
            yield grid, Mock(wait=Mock(return_value=status))
            assert grid.lines[-3:] == [PROMPT+"read @projects/focus.txt", "left base", PROMPT]

        with tempfile.TemporaryDirectory() as tmp, patch.object(journey, "guest", cold), \
                patch.object(journey, "window_guest", warm), patch.object(journey, "symbols"), \
                patch.object(journey, "report_phase"), patch.object(journey, "profile"), \
                patch.object(journey, "shell_case"), patch.object(journey, "save_case"):
            folder = Path(tmp)
            (folder/"boot.img").write_bytes(b"boot")
            for ok, status, result in ((True, 0, disk()), (False, 0, disk(oid=7)),
                                       (False, 0, disk(data=b"left base\n")), (False, 0, disk(revision=3)),
                                       (False, 0, disk(identity=78)), (False, 1, disk())):
                out = io.StringIO()
                volumes = [Mock(identity=77, paths={}), disk(), result]
                with patch.object(journey, "Volume", side_effect=volumes), redirect_stdout(out):
                    if ok:
                        journey.run_selection(folder)
                        expected = list(journey.CASES.values())
                    else:
                        with self.assertRaises(AssertionError):
                            journey.run_selection(folder)
                        expected = list(journey.CASES.values())[:-1]
                self.assertEqual([s[5:] for s in out.getvalue().splitlines() if s.startswith("PASS ")], expected)


if __name__ == "__main__":
    unittest.main(verbosity=2)
