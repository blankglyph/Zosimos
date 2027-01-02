"""Measure the real single-CPU Q35 scheduler without a guest tracing API."""
from collections import namedtuple
from statistics import median
import os
import struct
import subprocess
import time

from bundle import BUILD, make_image
from test import boot
from test_display import configure_q35, monitor
from test_grid import BANNER, DEVICES, Grid, PROMPT, repeat_samples

KERNEL = "trace-kernel.elf"
CLIENTS = ("cpu-a", "cpu-b", "pair-a", "pair-b", "later-a", "later-b", "later-c")
# Mirror the fixed records in kernel/schedule_trace.odin.
Counts = namedtuple("Counts", "count timers writes devices idle_devices idle_timers scans scan_ns near_timer near_device")
Usage = namedtuple("Usage", "label user calls denied_ns denials turns rotations sys_exhaust parked "
                            "requests blocked ready polls first_poll last_poll max_gap")
Wait = namedtuple("Wait", "slot due observed dispatched running quantum remaining used early next")
HEADER = struct.Struct("<10q")
TASK = struct.Struct("<32s15q")
WAIT = struct.Struct("<10q")
Retirement = namedtuple("Retirement", "exit fault drain_exit drain_fault completed final_ns first later wrong")
RETIREMENT = struct.Struct("<9q")


class Sample:
    def __init__(self, data):
        self.counts = Counts(*HEADER.unpack_from(data))
        self.tasks = [Usage(*TASK.unpack_from(data, HEADER.size+i*TASK.size)) for i in range(32)]
        self.names = [t.label.rstrip(b"\0").decode() for t in self.tasks]
        start = HEADER.size + 32*TASK.size
        offset = start + 32768*WAIT.size
        if not 0 <= self.counts.count <= 32768 or len(data) != offset+RETIREMENT.size:
            raise AssertionError("unexpected kernel trace layout")
        self.retirement = Retirement(*RETIREMENT.unpack_from(data, offset))
        self.waits = [Wait(*WAIT.unpack_from(data, start+i*WAIT.size)) for i in range(self.counts.count)]


def capture_trace(execute, step):
    symbols = subprocess.check_output(["nm", "-S", BUILD / KERNEL], text=True)
    address, size, _, _ = next(line.split() for line in symbols.splitlines()
                               if line.endswith(" kernel::schedule_log"))
    path = BUILD / f"schedule-{step}.bin"
    execute("stop")
    try:
        execute("memsave", val=int(address, 16), size=int(size, 16), filename=str(path.resolve()))
    finally:
        execute("cont")
    return Sample(path.read_bytes())


def compare(label, before, after, *, loaded=True):
    c = Counts(*(b-a for a, b in zip(before.counts, after.counts)))

    def delta(name):
        if after.names.count(name) != 1 or before.names.count(name) != 1:
            raise AssertionError(f"expected one {name} throughout {label}")
        slot = after.names.index(name)
        if before.names[slot] != name:
            raise AssertionError(f"{name} changed slots during {label}")
        older, newer = before.tasks[slot], after.tasks[slot]
        # Timestamps and the high-water mark are absolute across phases.
        return Usage(name, *(b-a for a, b in zip(older[1:-3], newer[1:-3])), *newer[-3:])

    workers = []
    if loaded:
        # Each busy loop polls once after its computation. The mixed worker's
        # additional absolute wait does not count as a completed batch.
        for name in CLIENTS[:2]:
            worker = delta(name)
            if min(worker.turns, worker.user, worker.polls) <= 0:
                raise AssertionError(f"{name} missing or stalled during {label}: {worker}")
            workers.append(worker)
    scene = delta("scene")
    print(f"{label}: timer IRQs={c.timers} writes={c.writes} devices={c.devices} "
          f"scans={c.scans} scan ms={c.scan_ns/1e6:.2f} worker turns={[u.turns for u in workers]} "
          f"batches={[u.polls for u in workers]} scene calls={scene.requests} "
          f"blocked ms={scene.blocked/1e6:.2f} ready after call ms={scene.ready/1e6:.2f}", flush=True)
    return c


def check_gaps(sample):
    for name in CLIENTS[:2]:
        slot = sample.names.index(name)
        u = sample.tasks[slot]
        start, = [w.due for w in sample.waits if w.slot == slot]
        span = u.last_poll - u.first_poll
        if not (start <= u.first_poll and 0 < u.max_gap <= span <= u.max_gap * (u.polls - 1)):
            raise AssertionError(f"invalid batch timing for {name}: {u}")
        print(f"{name}: {u.polls} batches, start to first ms={(u.first_poll-start)/1e6:.3f}, "
              f"longest interval ms={u.max_gap/1e6:.3f}")


def timing(values):
    ordered = sorted(values)
    # Nearest-rank p95. Always report the maximum and sample count too.
    return f"{median(ordered):.3f}/{ordered[(95*len(ordered)-1)//100]:.3f}/{ordered[-1]:.3f}"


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
        total = [(w.dispatched-w.due)/1e6 for w in group]
        print(f"{label} n={len(group)}: median/p95/max ms to observation {timing(expiry)}, "
              f"then to dispatch {timing(dispatch)}, total {timing(total)}")


def check_stall(image):
    # A separate boot keeps the original repeat workload and timing intact.
    with monitor() as (flags, execute), boot("contention-stall", image, DEVICES + flags):
        grid = Grid(execute, "contention-stall")
        grid.type("test-grid-pause\n")
        left = [BANNER, PROMPT + "test-grid-pause", "Reply paused. X dismisses wait.", ""]
        right = [BANNER, PROMPT]
        grid.lines = left
        grid.verify("accepted")
        time.sleep(0.5)  # Let both workers pass the common start deadline.
        before = capture_trace(execute, "paused")
        if os.environ.get("LONG_STALL") == "1":
            time.sleep(30)
            held = capture_trace(execute, "held")
            compare("30 s without reply", before, held)
            before = held
        grid.key("ctrl", "ret")
        grid.verify_pair("other", 1, left, right)
        began = time.monotonic()
        grid.type("echo ready\n")
        right[-1] += "echo ready"
        right.extend(["ready", PROMPT])
        grid.verify_pair("independent", 1, left, right)
        print(f"paused service: command to expected pixels {time.monotonic()-began:.3f} s", flush=True)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("return", 0, left, right)
        began = time.monotonic()
        grid.key("x")
        left[-1] = "Outcome unknown. R releases service."
        left.append("")
        grid.verify_pair("dismissed", 0, left, right)
        print(f"paused service: dismissal to expected pixels {time.monotonic()-began:.3f} s", flush=True)
        dismissed = capture_trace(execute, "dismissed")
        if "echo" in before.names or "echo" not in dismissed.names:
            raise AssertionError("missing independent echo process during the stall")
        compare("paused service", before, dismissed)
        grid.key("r")
        left[-1] = "Late reply discarded."
        left.append(PROMPT)
        grid.verify_pair("released", 0, left, right)
        check_gaps(capture_trace(execute, "released"))


def check_layout(image):
    with monitor() as (flags, execute), boot("contention-layout", image, DEVICES + flags):
        grid = Grid(execute, "contention-layout")
        grid.type("test-grid-layout\n")
        grid.lines = [BANNER, PROMPT + "test-grid-layout", "Save pending. Type z to edit.", ""]
        grid.verify("pending")
        grid.key("z")
        grid.lines[-1:] = ["Worker recovered with draftz", "Saved original snapshot in RAM.", PROMPT]
        grid.verify("recovered")
        grid.submit("snapshot", "read snapshot", "draft")


def check_retirement():
    # Keep the serial fixture independent of the desktop's timing samples.
    configure_q35(cpus=1)
    image = BUILD / "contention-retirement.img"
    make_image(image, dict(init="test-init", console="quiet-console", shell="turn-exercise",
                           worker="turn-exercise", fault="fault", echo="echo"), kernel=KERNEL)
    with monitor() as (flags, execute), boot("contention-retirement", image, flags) as serial:
        serial.expect("Zosimos kernel: Q35 local timer\r\n")
        serial.expect("retirement workers collected\r\n", timeout=30)
        execute("qmp_capabilities")
        trace = capture_trace(execute, "retirement")
        r = trace.retirement
        print(f"Q35 retirement: {r}", flush=True)
        # The report exercise supplies immediate exit and fault controls.
        # Two more workers retain sparse memory. A third parks on deadlines.
        if min(r.exit, r.fault, r.final_ns) <= 0 or (r.drain_exit, r.drain_fault) != (1, 1):
            raise AssertionError(f"missing final CPU charges: {r}")
        if r.completed != r.exit + r.fault + r.drain_exit + r.drain_fault:
            raise AssertionError(f"retirement and final charge counts differ: {r}")
        if not r.first or not r.later or r.wrong:
            raise AssertionError(f"expected one early rotation per cleanup turn: {r}")


def contention_image():
    configure_q35(serial="none", cpus=1)
    image = BUILD / "contention.img"
    programs = {p: p for p in ("init", "console", "display", "grid", "grid-view", "keyboard",
                               "filesystem", "files", "echo")}
    programs.update({name: "contention" for name in CLIENTS})
    programs["paused"] = "contention"
    programs["layout-probe"] = programs["save-probe"] = "contention"
    make_image(image, dict(programs, shell="contention-shell"), kernel=KERNEL)
    return image


def check():
    image = contention_image()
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
        compare("idle focus pair", quiet, baseline, loaded=False)
        load = compare("load", ready, busy)
        events = compare("load + keys", busy, traffic)
        compare("held keys", traffic, edits)
        compare("focus off", edits, inactive)
        compare("focus back", inactive, active)
        if not (load.timers and load.writes and events.devices and end.counts.idle_devices
                and end.counts.idle_timers and end.counts.devices > end.counts.idle_devices):
            raise AssertionError("timer and device traffic missing")
        check_dispatch(end, edits)
        check_gaps(end)
        grid.lines[3:7] = [" ".join(map(str, row)) for row in rows]
        grid.verify("rows")
        grid.submit("after", "echo ok", "ok")
    check_stall(image)
    check_layout(image)
    check_retirement()


if __name__ == "__main__":
    check()
