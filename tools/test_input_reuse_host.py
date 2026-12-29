"""Offline contract checks for test_input_reuse. No kit, machine or debugger."""
from contextlib import ExitStack, contextmanager, redirect_stdout
import io
import json
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

from test_grid import BANNER, PROMPT
from test_input_selection_host import ScriptGrid
import test_input_reuse as reuse


def owner_fixture(renew=False):
    # Supply private kernel observations only. Exercise the same decoder as
    # the guest journey, including control vs wait and the factory slot.
    kernel = {"kernel::tasks": 0x4000000, "kernel::reservations": 0x5000000}
    tasks = kernel["kernel::tasks"]
    reservations = bytearray(32*32)
    factory = bytearray(32*48)
    memory = {kernel["kernel::reservations"]: reservations, tasks+736: factory}
    for i, (role, label) in enumerate(((6, "input"), (7, "scene"), (8, "desktop"),
                                       (15, "terminal"), (16, "terminal"), (1, "shell"), (2, "shell")), 1):
        slot = 31-i
        task = tasks+i*3424
        struct.pack_into("<4Q", reservations, i*32, role, 100, 0, slot)
        struct.pack_into("<Q8xQ", factory, slot*40, 7 if role in (1, 2, 8) else 5, task)
        factory[slot*40+9] = int(label == "shell")
        fresh = renew and role in (2, 16)
        struct.pack_into("<Q", factory, 1280+8*slot, 4 if fresh else 2)
        memory[task+3088] = ("fresh-terminal" if fresh and role == 16 else label).encode().ljust(32, b"\0")
    return kernel, memory


def identities(renew=False):
    k, m = owner_fixture(renew)
    return reuse.owners(lambda at, size: m[at][:size], k)


def replay(root):
    staging = root/"compositor"
    staging.mkdir()
    for path in Path("user/compositor").resolve().glob("*.odin"):
        (staging/path.name).symlink_to(path)
    (staging/"reuse_trace_test.odin").symlink_to(Path("tools/reuse_trace.odin").resolve())
    for case in reuse.CASES:
        for phase in ("old", "orphan", "fresh"):
            (root/case/phase).mkdir(parents=True)
    subprocess.run(["odin", "test", str(staging), "-collection:os=shared", "-thread-count:1",
                    "-define:GPU_GRID=true", "-define:OFFLINE_KIT=true", "-define:ODIN_TEST_THREADS=1",
                    "-define:ODIN_TEST_RANDOM_SEED=7", "-define:ODIN_TEST_NAMES=reuse_trace",
                    f"-define:REUSE_DIR={root}", f"-out:{root/'trace'}"], check=True)
    for case in reuse.CASES:
        path = root/case
        for phase in ("before", "after", "final"):
            (path/(phase+".json")).write_text(json.dumps(identities(case == "renew" and phase != "before")))
        # The host package has no syscall layer. Only the invoke results and
        # kernel facts below are scripted. Odin emitted all compositor data.
        def value(name, v):
            (path/name).write_bytes(struct.pack("<Q", v))

        value("old/paint", 13)
        if case != "late":
            value("old/packet.task", 5)
        if case == "copied":
            value("old/suffix.task", 5)
        for name in ("down", "up-read"):
            value("fresh/"+name+".task", 5)
        if case == "renew":
            for i in range(3):
                value(f"old/revoke{i}", 32+i)
            value("old/ready", 0)
        if case in ("copied", "late"):
            value("old/sleeping", 6)
        if case == "late":
            value("old/late.rc", 2**64-12)
        else:
            value("old/old.rc", 0)
        if case == "copied":
            value("old/early.rc", 0)
        else:
            value("orphan/orphan.rc", 0)
        value("fresh/fresh.rc", 0)
        value("fresh/up.rc", 0)


class TraceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.root = Path(tmp.name).resolve()
        replay(cls.root)

    def test_production_records(self):
        for case in reuse.CASES:
            with self.subTest(case=case):
                old, new = reuse.verify_trace(self.root/case, case)
                self.assertEqual((old["left"], old["right"], new["left"], new["right"]), (11, 12, 11, 13))

    @contextmanager
    def corrupt(self, case, name, offset, kind, value):
        path = self.root/case/name
        original = path.read_bytes()
        data = bytearray(original)
        struct.pack_into("<"+kind, data, offset, value)
        self.assertNotEqual(data, original, (case, name, offset))
        path.write_bytes(data)
        try:
            yield
        finally:
            path.write_bytes(original)

    def test_corruption_is_hard_failure(self):
        for case, name, pos, kind, replacement in (
            ("held", "old/old.a", 64, "Q", 12),          # aliased IDs
            ("held", "old/old.a", 8, "Q", 88),           # ticket mismatch
            ("held", "old/old.a", 40, "I", 630),         # wrong origin
            ("held", "old/packet", 36, "Q", 13),          # future mapping
            ("held", "old/cancel.reader", 8032, "Q", 0), # same epoch
            ("held", "old/packet.task", 0, "Q", 4),
            ("held", "old/old-issued.reader", 8017, "B", 0),
            ("held", "old/cancel.reader", 7953, "B", 1),
            ("held", "old/paint", 0, "Q", 12),           # revoked sibling
            ("held", "orphan/orphan-done.order", 0, "Q", 5),  # stale delivery
            ("held", "orphan/orphan-done.reader", 72, "B", 1),
            ("held", "orphan/orphan.a", 120, "Q", 12),
            ("copied", "old/suffix", 8+52, "H", 3),      # duplicate down
            ("copied", "old/packet", 8+104+2, "H", 97),  # no Enter
            ("copied", "old/buffered.reader", 8048, "Q", 0),
            ("copied", "old/buffered.reader", 16, "Q", 0),
            ("copied", "old/cancel.reader", 8040, "Q", 5),
            ("copied", "old/cancel.reader", 8048, "Q", 4),
            ("copied", "old/action", 0, "Q", 10),
            ("late", "old/expired.stream", 48, "Q", 11), # escaped selection
            ("late", "old/late.rc", 0, "Q", 0),          # accepted answer
            ("late", "old/expired.order", 0, "Q", 2),
            ("renew", "old/revoke2", 0, "Q", 32),
            ("renew", "old/ready", 0, "Q", 1),
            ("renew", "fresh/fresh.a", 88, "I", 906),
            ("renew", "fresh/down.task", 0, "Q", 4),
            ("renew", "fresh/down", 28, "Q", 1),         # old generation
            ("held", "fresh/up-read", 12, "Q", 5),      # duplicate sequence
            ("copied", "old/suffix.task", 0, "Q", 4),
            ("renew", "fresh/up.a", 128, "I", 1),
            ("renew", "fresh/up-done.reader", 80, "Q", 0),
        ):
            with self.subTest(case=case, name=name, pos=pos), self.corrupt(case, name, pos, kind, replacement):
                with self.assertRaises(AssertionError) as exc:
                    reuse.verify_trace(self.root/case, case)
                self.assertIs(type(exc.exception), AssertionError)

    def test_consistently_reused_identity_fails(self):
        # Even a self-consistent new answer, packet, and release at the same
        # location must fail if the scene reused the old window name.
        with ExitStack() as stack:
            for name in ("fresh/fresh.a", "fresh/up.a", "orphan/orphan.a"):
                for pos in (72, 96, 120):
                    stack.enter_context(self.corrupt("held", name, pos, "Q", 12))
            for name in ("fresh/down", "fresh/up-read"):
                stack.enter_context(self.corrupt("held", name, 36, "Q", 12))
            with self.assertRaises(AssertionError) as exc:
                reuse.verify_trace(self.root/"held", "held")
            self.assertIs(type(exc.exception), AssertionError)

    def test_missed_schedule_is_inconclusive(self):
        for case, name, pos in (("late", "old/cancel.stream", 16),
                                ("late", "old/sleeping", 0), ("copied", "old/sleeping", 0)):
            with self.subTest(name=name), self.corrupt(case, name, pos, "Q", 0):
                with self.assertRaises(reuse.Inconclusive):
                    reuse.verify_trace(self.root/case, case)
        with self.assertRaises(reuse.Inconclusive):
            reuse.verify_old(self.root, "held")

    def test_scripted_frames_and_edges(self):
        for case in reuse.CASES:
            with self.subTest(case=case), tempfile.TemporaryDirectory() as tmp:
                g = ScriptGrid()
                markers = []

                def perform(grid, folder, images, which, phase, trace):
                    reuse.stimulate(grid, which, phase, markers.append)
                    shutil.copytree(self.root/which/phase, trace, dirs_exist_ok=True)

                def capture(grid, folder, images, path):
                    values = identities(case == "renew" and path.name != "before.json")
                    path.write_text(json.dumps(values))
                    return values

                with patch.object(reuse, "witness", perform), patch.object(reuse, "snapshot", capture), \
                        redirect_stdout(io.StringIO()):
                    reuse.journey(g, None, None, case, Path(tmp))
                expected = {"held": ["pressed"], "copied": ["delayed", "released", "copied", "buffered"],
                            "renew": [], "late": ["delayed"]}
                self.assertEqual(markers, expected[case]+["down-read"])
                left = [BANNER, PROMPT+"echo leftx"]
                self.assertEqual(g.frames["inactive"], (None, None, left, g.frames["deliberate"][3]))
                self.assertEqual(g.frames["inactive"][3], [BANNER, PROMPT] if case == "renew"
                                 else g.frames["held-shift"][3])
                self.assertEqual(g.frames["deliberate"][0:3], (1, None, left))
                if case != "copied":
                    self.assertEqual(g.frames["release-inert"], g.frames["new-interval"])
                self.assertEqual(g.frames["live"], g.frames["new-interval"])
                self.assertNotEqual(g.frames["one-step"], g.frames["live"])
                result = "freshz" if case == "renew" else "rightAz"
                right = g.frames["new-interval"][3][-6:]+[result, PROMPT]
                self.assertEqual(g.frames["right-once"], (1, None, left, right))
                self.assertEqual(g.frames["left-once"], (0, None, left+["leftx", PROMPT], right))
                down = [k for k, pressed in g.events if pressed]
                self.assertEqual(down.count("left"), 2)
                self.assertEqual(g.events.count(("left", False)), 2)
                chords = list(zip(down, down[1:]))
                self.assertEqual(chords.count(("ctrl", "w")), int(case != "renew"))
                self.assertEqual(chords.count(("ctrl", "2")), int(case == "renew"))
                actions = g.events[g.events.index(("left", True)):]
                self.assertLess(actions.index(("z", True)), actions.index(("shift", False)))
                self.assertEqual(actions.index(("left", False)) < actions.index(("z", True)), case == "copied")
                self.assertEqual(down[-6:], ["shift", "pgdn", "ret", "ctrl", "bracket_right", "ret"])


class CompletionTests(unittest.TestCase):
    def test_no_pass_before_observation_shutdown_and_boot_check(self):
        for fault in ("missing", "shutdown", "boot", None):
            with self.subTest(fault=fault), tempfile.TemporaryDirectory() as tmp, ExitStack() as stack:
                folder = Path(tmp)
                boot = folder/"boot.img"
                boot.write_bytes(b"initial")
                seen = []

                @contextmanager
                def window(path, name, args, *, enabled):
                    self.assertEqual(path, folder.resolve())
                    self.assertFalse(enabled)
                    yield ScriptGrid(), Mock(wait=Mock(return_value=int(fault == "shutdown"))), None

                def check(grid, folder, images, case, root):
                    self.assertEqual(list(root.iterdir()), [])
                    seen.append(case)
                    if fault == "boot":
                        boot.write_bytes(b"changed")
                    reuse.require(fault != "missing", "incomplete")

                output = stack.enter_context(redirect_stdout(io.StringIO()))
                stack.enter_context(patch.multiple(reuse, symbols=Mock(), report_phase=Mock(), profile=Mock(),
                                                   window_guest=window, journey=check, BUILD=folder))
                if fault:
                    with self.assertRaises(AssertionError):
                        reuse.run_reuse(folder)
                    self.assertEqual(seen, ["held"])
                else:
                    reuse.run_reuse(folder)
                    self.assertEqual(seen, list(reuse.CASES))
                passed = [line[5:] for line in output.getvalue().splitlines() if line.startswith("PASS ")]
                self.assertEqual(passed, [] if fault else list(reuse.CASES.values()))


class OwnerTests(unittest.TestCase):
    def test_same_slot_and_label_are_insufficient(self):
        old = identities()
        for role in old:
            bad = old.copy()
            task, handle, kind, gen, label = old[role]
            bad[role] = (task, handle, kind, gen+1, label)
            with self.subTest(role=role), self.assertRaises(AssertionError):
                reuse.verify_owners(old, bad, False)
        fresh = identities(True)
        for field in (0, 1, 2, 3, 4):
            bad = fresh.copy()
            change = list(bad["B"])
            change[field] = change[field]+1 if field < 3 else old["B"][field]
            bad["B"] = tuple(change)
            with self.subTest(field=field), self.assertRaises(AssertionError):
                reuse.verify_owners(old, bad, True)

    def test_both_shell_watches_follow_their_own_session(self):
        old, fresh = identities(), identities(True)
        reuse.verify_owners(old, fresh, True)
        for role in ("shell-A", "shell-B"):
            bad = fresh.copy()
            task, slot, kind, gen, label = old[role]
            bad[role] = (task, slot, kind, gen+int(role == "shell-A"), label)
            with self.subTest(role=role), self.assertRaises(AssertionError):
                reuse.verify_owners(old, bad, True)

    def test_stop_permission_only_on_shell_watches(self):
        for role in ("shell-A", "shell-B", "scene", "desktop", "B"):
            kernel, data = owner_fixture()
            slot = identities()[role][1]
            data[kernel["kernel::tasks"]+736][slot*40+9] ^= 1
            with self.subTest(role=role), self.assertRaises(AssertionError):
                reuse.owners(lambda at, size: data[at][:size], kernel)

    def test_unrelated_cap_and_resume_on_bad_observation(self):
        kernel, data = owner_fixture()
        g = Mock()
        struct.pack_into("<Q", data[kernel["kernel::tasks"]+736], 26*40+16, kernel["kernel::tasks"]+3424)
        with patch.object(reuse, "memory", lambda g, f, at, size: data[at][:size]), self.assertRaises(AssertionError):
            reuse.snapshot(g, None, {"kernel": kernel}, None)
        self.assertEqual([args.args[0] for args in g.execute.call_args_list], ["stop", "cont"])


IMAGES = {"kernel": {"kernel::current": 1, "kernel::tasks": 2, "kernel::dispatch": 3},
          "grid-view": {"invoke": 5},
          "grid": {"invoke": 4, "compositor::points": 100, "compositor::role_state": 3000,
                   "compositor::reader_order": 20000}}


class ScheduleTests(unittest.TestCase):
    def test_witness_order_and_scope(self):
        for case in reuse.CASES:
            for phase in ("old", "fresh", "orphan"):
                if phase == "orphan" and case == "copied":
                    continue
                commands = reuse.plan_for(IMAGES, case, phase).commands
                self.assertEqual(commands.count("set $rdi = 1"), int(case == "renew" and phase == "old"))
                delays = {"copied": 2, "late": 1}.get(case, 0) if phase == "old" else 0
                self.assertEqual(commands.count("set $rdi = 13"), delays)
                dumps = [c.split()[3] for c in commands if c.startswith("dump binary")]
                self.assertEqual(len(dumps), len(set(dumps)))
                want = {"held": ["packet", "action", "paint"], "renew": ["packet", "paint", "revoke2", "ready"],
                        "copied": ["early.a", "packet", "suffix", "buffered.reader", "action", "sleeping", "paint"],
                        "late": ["action", "sleeping", "late.rc", "paint"]}[case]
                if phase == "fresh":
                    want = ["fresh.a", "down", "up.a", "up-read"]
                if phase == "orphan":
                    want = ["orphan.q", "orphan.a", "orphan.rc", "orphan-done.order"]
                self.assertEqual([item for item in dumps if item in want], want)

    def test_missing_breakpoint_never_passes(self):
        @contextmanager
        def timeout(folder):
            yield
            raise subprocess.TimeoutExpired("gdb", 10)

        with tempfile.TemporaryDirectory() as tmp, patch.object(reuse, "plan_for") as plan:
            trace = Path(tmp)
            plan.return_value.run = timeout
            with self.assertRaises(reuse.Inconclusive):
                reuse.witness(ScriptGrid(), trace, None, "held", "orphan", trace)
            self.assertFalse((trace/"debug").is_symlink())


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the host fixture with Python assertions enabled")
    unittest.main()
