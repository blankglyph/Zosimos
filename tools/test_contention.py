"""Measure the real single-CPU Q35 scheduler without a guest tracing API."""
from collections import namedtuple
from statistics import median
import struct
import subprocess
import time

from bundle import BUILD, make_image
from test import boot
from test_display import configure_q35, monitor
from test_grid import DEVICES, Grid, PROMPT, repeat_samples

KERNEL = "trace-kernel.elf"
CLIENTS = ("cpu-a", "cpu-b", "pair-a", "pair-b", "later-a", "later-b", "later-c")
# Mirror the fixed records in kernel/schedule_trace.odin.
Counts = namedtuple("Counts", "count timers writes devices idle_devices idle_timers scans scan_ns near_timer near_device")
Usage = namedtuple("Usage", "label user calls denied_ns denials turns rotations sys_exhaust parked requests waiting")
Wait = namedtuple("Wait", "slot due observed dispatched running quantum remaining used early next")
HEADER = struct.Struct("<10q")
TASK = struct.Struct("<32s10q")
WAIT = struct.Struct("<10q")


class Sample:
    def __init__(self, data):
        self.counts = Counts(*HEADER.unpack_from(data))
        self.tasks = [Usage(*TASK.unpack_from(data, HEADER.size+i*TASK.size)) for i in range(32)]
        self.names = [t.label.rstrip(b"\0").decode() for t in self.tasks]
        start = HEADER.size + 32*TASK.size
        if not 0 <= self.counts.count <= 32768 or len(data) != start+32768*WAIT.size:
            raise AssertionError("unexpected kernel trace layout")
        self.waits = [Wait(*WAIT.unpack_from(data, start+i*WAIT.size)) for i in range(self.counts.count)]


def capture_trace(execute, step):
    symbols = subprocess.check_output(["nm", "-S", BUILD / KERNEL], text=True)
    address, size, _, _ = next(line.split() for line in symbols.splitlines()
                               if line.endswith(" kernel::schedule_log"))
    path = BUILD / f"schedule-{step}.bin"
    execute("stop")
    try:
        execute("pmemsave", val=int(address, 16), size=int(size, 16), filename=str(path.resolve()))
    finally:
        execute("cont")
    return Sample(path.read_bytes())


def compare(label, before, after):
    c = Counts(*(b-a for a, b in zip(before.counts, after.counts)))
    usage = {}
    for name, older, newer in zip(after.names, before.tasks, after.tasks):
        if name:
            usage[name] = Usage(name, *(b-a for a, b in zip(older[1:], newer[1:])))
    workers = [usage[k] for k in CLIENTS[:2] if k in usage]
    scene = usage["scene"]
    print(f"{label}: timer IRQs={c.timers} writes={c.writes} devices={c.devices} "
          f"scans={c.scans} scan ms={c.scan_ns/1e6:.2f} worker turns={[u.turns for u in workers]} "
          f"scene calls={scene.requests} waiting ms={scene.waiting/1e6:.2f}", flush=True)
    if workers and any(u.turns <= 0 or u.user <= 0 for u in workers):
        raise AssertionError(f"worker stalled during {label}")
    return c


def check_dispatch(end, edits):
    waits = end.waits
    cpu_a, cpu_b, pair_a, pair_b, *later = map(end.names.index, CLIENTS)
    workers = (cpu_a, cpu_b)
    alarms = (pair_a, pair_b, *later)
    keyboard = end.names.index("input")
    early = {}
    for w in waits:
        if not w.due <= w.observed <= w.dispatched:
            raise AssertionError(f"early or missing dispatch: {w}")
        if w.early:
            turn = (w.running, w.quantum)
            if w.running < 0 or w.used or w.remaining <= 0 or turn in early:
                raise AssertionError(f"invalid early rotation: {w}")
            early[turn] = w
    if sum(t.rotations for t in end.tasks) != len(early):
        raise AssertionError("rotation count differs from parked wakeups")
    # Both workers park on the same epoch. No intervening event or
    # priority boost is needed to dispatch the first one from idle.
    initial = [w for w in waits if w.slot in workers]
    if (len(initial) != 2 or initial[0].observed != initial[1].observed
            or any(w.running != -1 or w.next != cpu_a for w in initial)):
        raise AssertionError(f"unexpected start from idle: {initial}")
    epoch = initial[0].due
    loaded = [w for w in waits[:edits.counts.count] if w.due > epoch]
    pairs = sum(a.slot == pair_a and b.slot == pair_b and a.due == b.due and a.observed == b.observed
                for a, b in zip(loaded, loaded[1:]))
    if not pairs or not all(any(w.slot == slot for w in loaded) for slot in later):
        raise AssertionError("missing simultaneous or staggered wakeups")
    # A's next runnable peer must be B even if an alarm client woke first.
    after_a = [w for w in loaded if w.early and w.running == cpu_a]
    if not after_a or any(w.next != cpu_b for w in after_a):
        raise AssertionError("deadline client jumped the round-robin queue")
    for slot in workers:
        u = end.tasks[slot]
        if not (0 < u.rotations <= u.turns+1 and u.sys_exhaust > 0):
            raise AssertionError(f"worker accounting: {u}")
        print(f"{end.names[slot]}: {u.turns} full turns, {u.rotations} early, "
              f"{u.sys_exhaust} exhausted in calls, {u.denials} denials ({u.denied_ns/1e6:.2f} ms)")
    b = end.tasks[cpu_b]
    parked = sum(end.tasks[i].parked for i in alarms)
    if b.denials < 100 or not 0 < b.denied_ns <= b.calls or not parked:
        raise AssertionError("missing validation charges or exhaustion while parking")

    repeats = [w for w in loaded if w.slot == keyboard]
    delayed = [w for w in repeats if w.running in workers and w.used and not w.early
               and (owner := early.get((w.running, w.quantum))) and owner.slot in alarms
               and owner.due < w.due and w.next == w.running]
    if not delayed:
        raise AssertionError("no repeat behind a worker whose rotation was already used")
    print(f"simultaneous pairs={pairs}, all parked expiries={len(waits)}, early rotations={len(early)}, "
          f"alarm clients exhausted at park={parked}")
    for label, group in (("idle input", [w for w in waits if w.slot == keyboard and w.due < epoch]),
                         ("loaded input", repeats), ("prior rotation", delayed)):
        if not group:
            raise AssertionError(f"no samples for {label}")
        expiry = [(w.observed-w.due)/1e6 for w in group]
        dispatch = [(w.dispatched-w.observed)/1e6 for w in group]
        print(f"{label} n={len(group)}: median/max ms to observation {median(expiry):.3f}/{max(expiry):.3f}, "
              f"then to dispatch {median(dispatch):.3f}/{max(dispatch):.3f}")


def check():
    configure_q35(serial="none")
    image = BUILD / "contention.img"
    programs = {p: p for p in ("init", "console", "display", "grid", "grid-view", "keyboard",
                               "filesystem", "files", "echo")}
    programs.update({name: "contention" for name in CLIENTS})
    make_image(image, dict(programs, shell="recovery-shell"), kernel=KERNEL)
    with monitor() as (flags, execute), boot("contention", image, DEVICES + flags):
        grid = Grid(execute, "contention")
        grid.type("test-grid-load\n")
        grid.lines[-1] += "test-grid-load"
        grid.lines += ["idle then busy", ""]
        grid.verify("start")
        time.sleep(0.3)
        start = capture_trace(execute, "start")
        # The reader remains blocked on its ordinary keyboard grant.
        time.sleep(5)
        quiet = capture_trace(execute, "quiet")

        def focus(active, loaded):
            step = ("loaded" if loaded else "idle") + ("-on" if active else "-off")
            began = time.monotonic()
            grid.key("ctrl", "bracket_right")
            # Keep the same timeout for full and selective redraw comparisons.
            grid.verify(step, focused=active, timeout=60 if loaded else 15)
            print(f"{step}: expected pixels in {time.monotonic()-began:.3f} s", flush=True)
            return capture_trace(execute, step)

        focus(False, False)
        baseline = focus(True, False)
        for i, code in enumerate(("a", "a", "backspace")):
            if i == 1:
                time.sleep(0.8)
                ready = capture_trace(execute, "ready")
                time.sleep(0.5)
                busy = capture_trace(execute, "busy")
                # Traffic with no mapped action and a bounded ring footprint.
                for _ in range(10):
                    grid.key("f4")
                    time.sleep(0.035)
                traffic = capture_trace(execute, "traffic")
                time.sleep(0.35)
            # This image uses the normal keyboard. The F2 taps in
            # reports mode add unmapped device traffic during Backspace.
            grid.hold(code, 1.5, reports=i == 2)
            time.sleep(0.6)
            grid.key("ret")
            time.sleep(0.25)
        edits = capture_trace(execute, "edits")
        grid.edge(True, "backspace")
        time.sleep(0.30)
        inactive = focus(False, True)
        time.sleep(0.6)
        active = focus(True, True)
        time.sleep(0.65)
        grid.edge(False, "backspace")
        grid.key("ret")
        grid.lines += [""]*3 + [PROMPT]
        frame = grid.verify("finished", first_row=7)
        end = capture_trace(execute, "end")
        print(f"interrupts with <=1 ms left: timer={end.counts.near_timer} device={end.counts.near_device}")
        rows = list(repeat_samples(frame))
        for label, row in zip(("idle a", "busy a", "busy Backspace + traffic", "refocus"), rows):
            print(f"{label}: count, first gap, last, quiet, min, max (us) {row}")
        if any(n < 4 or first <= 0 or last < 1_000_000 or gap < 300_000
               for n, first, last, gap, _, _ in rows[:3]) or rows[3][0] != 1:
            raise AssertionError(f"lost progress, release or focus cancellation: {rows}")
        if start.counts != quiet.counts:
            raise AssertionError("unexpected timer activity during quiet wait")
        compare("idle focus pair", quiet, baseline)
        load = compare("load", ready, busy)
        events = compare("load + keys", busy, traffic)
        compare("held keys", traffic, edits)
        compare("focus off", edits, inactive)
        compare("focus back", inactive, active)
        if not (load.timers and load.writes and events.devices and end.counts.idle_devices
                and end.counts.idle_timers and end.counts.devices > end.counts.idle_devices):
            raise AssertionError("timer and device traffic missing")
        check_dispatch(end, edits)
        grid.lines[3:7] = [" ".join(map(str, row)) for row in rows]
        grid.verify("rows")
        grid.submit("after", "echo ok", "ok")


if __name__ == "__main__":
    check()
