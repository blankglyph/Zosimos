"""Measure numbered terminal updates on one Q35 guest and optionally its X11 window."""
import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import struct
import subprocess
import time

from host_delivery import (KeyTransitions, WARM, console_intervals, delivery_summary,
                           distribution, record_timing, set_tracing, start_flags, swap_summary)
from mvp_vm import FUNCTIONAL, GRAPHICAL, PROFILES, add_accel, select_profile
from test_display import verify_accel
from test_grid import BANNER, PROMPT, DEVICES, Grid, boot, configure_q35, monitor
from virtio_grid import BUILD, GPU

HZ = 60
# Only QEMU's host window changes. All four use the same 2D PCI device.
DISPLAYS = {"none": "none", "gtk": "gtk,gl=off,show-menubar=off,zoom-to-fit=off",
            "sdl": "sdl,gl=off", "sdl-gl": "sdl,gl=on"}
# Diagnostic threshold shared by the guest and window reports. Neither
# clock observes a physical refresh. Never subtract one from the other.
LONG_GAP_NS = 25_000_000
PERIOD_NS = round(1_000_000_000/HZ)
MAX_HOLD_NS = 1_000_000_000//HZ//8
TRACE_CAPACITY = 120_000
HEADER = struct.Struct("<2q")
RECORD = struct.Struct("<5q")


def line(number):
    return f"{number:05} " + "".join(chr(65 + (number-1+j) % 26) for j in range(6, 42))


def read_markers(execute, name):
    symbols = subprocess.check_output(["nm", "-S", BUILD / "cadence-kernel.elf"], text=True)
    address, size, _, _ = next(s.split() for s in symbols.splitlines() if s.endswith(" kernel::frame_log"))
    path = BUILD / f"{name}.bin"
    execute("stop")
    try:
        execute("pmemsave", val=int(address, 16), size=int(size, 16), filename=str(path.resolve()))
    finally:
        execute("cont")
    data = path.read_bytes()
    count, overflow = HEADER.unpack_from(data)
    if overflow or len(data) != HEADER.size + RECORD.size*TRACE_CAPACITY or not 0 < count <= TRACE_CAPACITY:
        raise AssertionError("invalid or truncated presentation trace")
    return RECORD.iter_unpack(data[HEADER.size:HEADER.size+count*RECORD.size])


def pair_trace(raw):
    # The scene traces every right-hand submission. The view identifies
    # numbered text only. The same text can be presented more than once.
    scene, view, switches, paired = {}, {}, {}, []
    last = 0
    for tag, a, b, c, end in raw:
        if tag == 0:
            # Phases 1..4 are the independent focus cancellation probes.
            if a in (5, 6):
                if b in switches or b <= last:
                    raise AssertionError("stale switch marker")
                switches[b] = (end, c, a == 6)
            continue
        if tag < 0:
            if -tag <= last:
                raise AssertionError("stale scene sequence")
            last = -tag
            scene[last] = (a, b, c, end)
        else:
            sequence, number = divmod(tag, 1 << 32)
            if sequence in view:
                raise AssertionError("duplicate renderer sequence")
            view[sequence] = (number, a, b, c, end)
    # Source release and display acknowledgement are independent. Either
    # task may run first after the scene copies the renderer's pixels.
    for sequence, (number, a, b, c, released) in view.items():
        if sequence not in scene:
            raise AssertionError("missing scene acknowledgement")
        if sequence not in switches:
            raise AssertionError("missing switch marker")
        submit, due, interrupted = switches[sequence]
        received, retained, staged, ack = scene[sequence]
        if due and not 0 < due-staged <= MAX_HOLD_NS:
            raise AssertionError("invalid pacing deadline")
        if (not interrupted and submit < due) or (interrupted and not due):
            raise AssertionError("invalid pacing wakeup")
        stamps = (a, b, c, received, retained, staged, submit, ack)
        if stamps[0] <= 0 or released < stamps[4] or any(x > y for x, y in zip(stamps, stamps[1:])):
            raise AssertionError("guest clocks out of order")
        paired.append((number, *stamps, released, due, interrupted))
    return paired


def guest_summary(records, frames):
    ids, phases, acknowledgements = [], [], []
    submissions, requested, held = [], [], []
    interruptions = 0
    for number, *stamps, due, interrupted in records:
        if number <= WARM:
            continue
        if number > WARM+frames or (ids and number < ids[-1]):
            raise AssertionError("invalid frame ID or guest timing")
        if not ids or ids[-1] != number:
            staged, submit = stamps[5:7]
            submissions.append(submit)
            if due:
                requested.append(due-staged)
                held.append(submit-staged)
                interruptions += interrupted
            acknowledgements.append(stamps[-2])
            phases.append([y-x for x, y in zip(stamps, stamps[1:-1])] +
                          [stamps[-1]-stamps[0], stamps[-2]-stamps[0]])
        ids.append(number)
    if not ids or ids[-1] != WARM+frames:
        raise AssertionError("missing last guest update")
    durations = [p[-1] for p in phases]
    intervals = [b-a for a, b in zip(acknowledgements, acknowledgements[1:])]
    spacing = [b-a for a, b in zip(submissions, submissions[1:])]
    if any(dt < 0 for dt in intervals):
        raise AssertionError("guest acknowledgements out of order")
    return dict(acknowledged=len(phases), skipped=frames-len(phases), repeated=len(ids)-len(phases),
                missing_ids=sorted(set(range(WARM+1, WARM+1+frames))-set(ids)),
                holds=len(held), interrupted=interruptions, requested_ms=distribution(requested),
                held_ms=distribution(held), submit_interval_ms=distribution(spacing),
                submit_error_ms=distribution([abs(dt-PERIOD_NS) for dt in spacing]),
                ack_error_ms=distribution([abs(dt-PERIOD_NS) for dt in intervals]),
                change_interval_ms=distribution(intervals),
                gaps_above_25ms=sum(dt > LONG_GAP_NS for dt in intervals),
                over_8ms=sum(dt > 8_000_000 for dt in durations),
                over_period=sum(dt*HZ > 1_000_000_000 for dt in durations),
                timings_ms=dict(zip(("snapshot", "raster", "queue", "retain", "stage", "before_commit", "commit", "through_release", "through_ack"),
                                    map(distribution, zip(*phases)))))


def window_summary(rows, records, keys, frames):
    # Guest and host have independent clocks. Join by content only.
    guest = {n for n, *_ in records if n > WARM}
    return sampled_content(rows, guest, keys, WARM+frames)


def sampled_content(rows, guest, keys, final_id, *, timing=None, reads=None):
    """Compare the window to a known set of IDs from the specified stage."""
    presented, samples, changes = [], [], []
    input_cell = KeyTransitions(keys)
    invalid = mixed = 0
    last = WARM
    for row in rows:
        kind, *fields = row.split()
        if kind == "E":
            raise AssertionError(f"window sampling interrupted at {fields[0]} ns")
        if kind == "P":
            presented.append(tuple(map(int, fields)))
            continue
        if timing is not None:
            flags = start_flags(fields.pop())
        start, end, key, *ids = map(int, fields)
        if kind != "S" or len(ids) != WARM or start > end or samples and start < samples[-1]:
            raise AssertionError("invalid observer record")
        samples.append(end)
        input_cell.observe(start, end, key)
        number = ids[-1]
        if min(ids) < 0:
            invalid += 1
            number = None
        elif ids != list(range(number-WARM+1, number+1)) or number < last:
            mixed += 1
            number = None
        else:
            if timing is not None:
                # An older line can establish its producer timing, but
                # only the newest line identifies an observed update.
                record_timing(timing, ids, flags)
            if number != last:
                changes.append((number, end))
                last = number
        if reads is not None:
            # Preserve unreadable samples in their original time slots.
            reads.append((start, end, number))
    seen = {n for n, _ in changes}
    if len(samples) < 2 or not seen or seen-guest:
        raise AssertionError("could not correlate window with guest content")
    if last != final_id:
        raise AssertionError("window sampler missed the end of the stream")
    intervals = [b[1]-a[1] for a, b in zip(changes, changes[1:])]
    return dict(observed=len(seen), unobserved_guest_ids=sorted(guest-seen),
                invalid_samples=invalid, inconsistent_samples=mixed,
                samples=len(samples), longest_sample_gap_ms=round(max(b-a for a,b in zip(samples,samples[1:]))/1e6, 3),
                change_interval_ms=distribution(intervals), gaps_above_25ms=sum(i > LONG_GAP_NS for i in intervals),
                keys_observed=len(input_cell.latency), keys_offered=len(keys),
                input_to_sample_ms=distribution(input_cell.latency),
                present_events=len(presented),
                present_skips=sum(p[-1] == 2 for p in presented) if presented else None)


@contextmanager
def observer(backend, name, pid, *, timing=False):
    if backend == "none":
        yield None, None
        return
    path = BUILD / f"{name}.window"
    args = [BUILD / "observe-window", str(pid)]
    if timing:
        args.append("--timing")
    with path.open("w") as output, subprocess.Popen(args, stdout=output, stdin=subprocess.PIPE) as process:
        try:
            yield path, process
        finally:
            process.stdin.close()
            if process.wait(timeout=5):
                raise AssertionError(f"window observer failed, see {path}")


def cpu_seconds(pid):
    fields = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
    return (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK")


def idle_cost(pid):
    start, before = time.monotonic(), cpu_seconds(pid)
    time.sleep(1)
    end, after = time.monotonic(), cpu_seconds(pid)
    return round(100*(after-before)/(end-start), 2)


def measure(backend, seconds, trial, accel, paced, host_mode=None):
    configure_q35(serial="none", cpus=1, accel=accel, display=DISPLAYS[backend])
    prefix = "cadence-kvm" if accel == "kvm" else "cadence"
    if paced:
        prefix += "-paced"
    trace = host_mode in ("both", "trace")
    sample = host_mode not in ("trace", "neither")
    devices = ["-device", GPU, *DEVICES[2:]]
    env = None
    if host_mode:
        if backend not in ("gtk", "sdl-gl") or seconds != 4 or paced:
            raise ValueError("host diagnostics require the short immediate GTK or SDL GL workload")
        prefix += "-host-"+host_mode
    if trace:
        # Only this VM receives the diagnostic library. Keep the window
        # sampler and every other command in the original environment.
        env = dict(os.environ, LD_PRELOAD=str((BUILD / f"observe-{backend}.so").resolve(strict=True)))
        # The timer may be set only once at startup, before QMP is ready.
        devices += ["-trace", "enable=console_refresh"]
    name = f"{prefix}-{backend}-{trial}"
    image = BUILD / ("cadence-paced.img" if paced else "cadence.img")
    keys = []
    frames = HZ * seconds
    with monitor() as (channel, execute), boot(name, image, devices+channel, env=env, log_stderr=trace) as vm:
        grid = Grid(execute, name)
        kvm_enabled = verify_accel(execute, accel)
        left = [BANNER, PROMPT]
        grid.key("ctrl", "ret")
        grid.verify_pair("open", 1, left, [BANNER, PROMPT])
        idle = idle_cost(vm.process.pid)
        grid.type("test-grid-cadence" + (" long" if seconds == 600 else ""))
        start = time.monotonic()
        grid.key("ret")
        initial = [line(i+1) for i in range(WARM)] + [""]
        grid.verify_pair("filled", 1, left, initial, timeout=1)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("selected", 0, left, initial, timeout=1)
        if trace and backend == "gtk":
            set_tracing(execute, True)
        with observer(backend if sample else "none", name, vm.process.pid) as (path, sampler):
            if host_mode:
                processes = {"qemu": vm.process.pid}
                if sampler:
                    processes["sampler"] = sampler.pid
                time.sleep(max(0, start+1.9-time.monotonic()))
                before = {k: cpu_seconds(pid) for k, pid in processes.items()}
                began = time.monotonic_ns()
            # Keep screenshots and VM stops out of the measured stream.
            for i in range(seconds*5-2):
                time.sleep(max(0, start+2.3+i*.2-time.monotonic()))
                if sampler and sampler.poll() is not None:
                    raise AssertionError("window observer exited during the stream")
                keys.append((time.monotonic_ns(), int(i % 2 == 0)))
                grid.key("x" if i % 2 == 0 else "backspace")
            if host_mode:
                time.sleep(max(0, start+2.1+seconds-time.monotonic()))
                ended = time.monotonic_ns()
                elapsed = (ended-began)/1e9
                busy = {k: round(100*(cpu_seconds(pid)-before[k])/elapsed, 2) for k, pid in processes.items()}
            time.sleep(max(0, start+2.5+seconds-time.monotonic()))
        if trace and backend == "gtk":
            set_tracing(execute, False)
        final = [line(frames+i+1) for i in range(WARM)] + [PROMPT]
        grid.verify_pair("complete", 0, left, final)
        records = pair_trace(read_markers(execute, name))
    report = dict(frontend=DISPLAYS[backend], accel=accel, cpu=PROFILES[accel], kvm_enabled=kvm_enabled,
                  offered=frames, idle_cpu_percent=idle, physical_verified=False, paced=paced,
                  guest=guest_summary(records, frames))
    if not paced and report["guest"]["holds"]:
        raise AssertionError("unexpected hold on the immediate path")
    if next(due for number, *_, due, interrupted in records if number > WARM):
        raise AssertionError("first update after idle was delayed")
    if path:
        report["window"] = window_summary(path.read_text().splitlines(), records, keys, frames)
    if host_mode:
        report.update(host_mode=host_mode, active_cpu_percent=busy, active_ns=[began, ended])
    if trace:
        log = BUILD / f"{name}.log"
        if log.stat().st_size > 1024*1024:
            raise AssertionError("oversized QEMU trace")
        rows = log.read_text().splitlines()
        report["console_intervals_ms"] = console_intervals(rows)
        if backend == "gtk":
            report["delivery"] = delivery_summary(rows, records, keys, report.get("window"))
        else:
            report["swaps"] = swap_summary(rows, began, ended)
    (BUILD / f"{name}.json").write_text(json.dumps(dict(summary=report, keys=keys, trace=records))+"\n")
    report["guest"].pop("missing_ids")
    if path:
        report["window"]["unobserved_count"] = len(report["window"].pop("unobserved_guest_ids"))
    print(json.dumps(report), flush=True)


def host_trials(backends, mode):
    if mode != "compare":
        return [(backend, mode) for backend in backends]
    # Pair each mode across frontends, then reverse both run orders.
    trials = [(backend, probe) for probe in ("window", "both", "trace", "neither")
              for backend in backends]
    return trials + trials[::-1]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("backends", choices=tuple(DISPLAYS), nargs="+")
    parser.add_argument("--long", action="store_true", help="offer ten minutes of updates")
    policy = parser.add_mutually_exclusive_group()
    policy.add_argument("--paced", action="store_true", help="enable the bounded final switch delay")
    policy.add_argument("--compare", action="store_true", help="run immediate, paced, paced, immediate per frontend")
    policy.add_argument("--host", choices=("both", "trace", "compare"),
                        help="short GTK paint or SDL GL swap trace, optionally compare observer overhead")
    add_accel(parser)
    args = parser.parse_args()
    if args.host and (args.long or not set(args.backends) <= {"gtk", "sdl-gl"}):
        parser.error("--host supports only short GTK and SDL GL runs")
    accel = args.accel or (FUNCTIONAL if set(args.backends) == {"none"} else GRAPHICAL)
    select_profile(accel)
    os.environ.update(GDK_BACKEND="x11", SDL_VIDEODRIVER="x11")
    # Some tiling managers resize SDL before the guest reads its mode.
    # Request floating placement for this test window only.
    os.environ.setdefault("SDL_X11_WINDOW_TYPE", "_NET_WM_WINDOW_TYPE_DIALOG")
    policies = (False, True, True, False) if args.compare else (args.paced,)
    for i, (backend, mode) in enumerate(host_trials(args.backends, args.host)):
        for j, paced in enumerate(policies):
            measure(backend, 600 if args.long else 4, i*len(policies)+j, accel, paced, mode)
