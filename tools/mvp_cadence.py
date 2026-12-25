"""Drive an ordinary installed scrolling program on a disposable paired MVP kit."""
import argparse
from contextlib import contextmanager, nullcontext
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import zipfile

import presenter
from bundle import BUILD
from cadence import WARM, cpu_seconds, host_trials, idle_cost, line, observer, sampled_content
from host_delivery import analyze_delivery, set_tracing
from mvp import ARCHIVE
from mvp_vm import FUNCTIONAL, GRAPHICAL, add_accel, flags, paired_display, select_profile
from test import recorded_drive
from test_display import monitor, terminal_grid, verify_accel
from test_grid import BANNER, PROMPT, Grid
from volume import Volume, append

PACKAGE = BUILD / "scrollbench.pkg"
RIGHT = (990, 368, 660, 344)
REPORT = ("sent ##### skipped #####", "late 1ms ##### crossed #####",
          "max us wake ########## write ##########")
TRACE_BYTES = 4*1024*1024


def receipt(frame, seconds, rate):
    # Decode the counters and timing marks. The caller checks the full
    # grids against the reconstructed receipt and final lines afterwards.
    alphabet = "0123456789 x"
    masks = terminal_grid([alphabet], False, area=RIGHT)[:28]
    glyphs = {b"".join(scan[n*39:(n+1)*39] for _, scan in masks): c for n, c in enumerate(alphabet)}

    def read(row, col, allowed):
        start = (row*28*1920+col*13)*3
        cell = b"".join(frame[pos+start:pos+start+39] for pos, _ in masks)
        char = glyphs.get(cell)
        if char is None or char not in allowed:
            raise AssertionError(f"invalid counter at row {row}, column {col}")
        return char

    rows = []
    remaining = WARM-len(REPORT)
    for row, template in enumerate(REPORT, remaining):
        rows.append("".join(read(row, i, "0123456789") if c == "#" else c for i, c in enumerate(template)))
    sent, skipped = map(int, rows[0].split()[1::2])
    late, crossed = map(int, rows[1].split()[2::2])
    due = (rate*seconds+999)//1000
    if sent+skipped != due or not sent or max(late, crossed) > sent:
        raise AssertionError(f"invalid producer totals {rows}")
    counters = dict(due=due, sent=sent, skipped=skipped, late_1ms=late, crossed=crossed,
                    max_wake_us=int(rows[2].split()[3]), max_write_us=int(rows[2].split()[-1]))
    tail = []
    for i in range(remaining):
        text = line(WARM+sent-remaining+1+i)
        tail.append(text[:5]+read(i, 5, " x")+text[6:])
    return counters, tail+rows+[PROMPT]


def key_intervals(keys, writes):
    # A command or clear can erase the same cell as Backspace. Close the
    # interval for the last measured key before issuing each command.
    transitions = list(keys)
    transitions.extend((stamp, None) for stamp in writes)
    transitions.sort(key=lambda event: event[0])
    return transitions


def verify_timing(offered, producer, timing):
    late = {n for n, flag in timing.items() if flag}
    unknown = offered-timing.keys()
    if not len(late) <= producer["late_1ms"] <= len(late)+len(unknown):
        raise AssertionError("timing flags disagree with producer")
    return late, unknown


def analyze_window(rows, keys, producer, writes=(), *, reads=None):
    last = WARM+producer["sent"]
    offered, timing = set(range(WARM+1, last+1)), {}
    view = sampled_content(rows, offered, key_intervals(keys, writes), last, timing=timing, reads=reads)
    view["keys_offered"] = len(keys)
    missing = set(view.pop("unobserved_guest_ids"))
    late, unknown = verify_timing(offered, producer, timing)
    view.update(unobserved_write_ids=sorted(missing), late_ids=sorted(late),
                unknown_timing_ids=sorted(unknown), unobserved_late_ids=sorted(missing & late))
    return view


def installed_delivery(log, report):
    # The application prints its receipt after the final hold. Only the
    # bounded prefix ending before that output belongs to the trace.
    limit = report["trace_end_bytes"]
    if not 0 < limit <= TRACE_BYTES:
        raise AssertionError("invalid QEMU trace size")
    with log.open("rb") as source:
        raw = source.read(limit)
    if len(raw) != limit or not raw.endswith(b"\n"):
        raise AssertionError("incomplete QEMU trace")
    producer = report["producer"]
    offered = set(range(WARM+1, WARM+producer["sent"]+1))
    keys = key_intervals(report["keys"], report["write_commands_ns"])
    view = report.get("window")
    missing = set(view["unobserved_write_ids"]) if view else None
    timing = {}
    result = analyze_delivery(raw.decode().splitlines(), offered, keys, missing, timing=timing)
    late, unknown = verify_timing(offered, producer, timing)
    if view and (late ^ set(view["late_ids"])) - unknown - set(view["unknown_timing_ids"]):
        raise AssertionError("GTK and X11 disagree on late starts")
    result.update(late_ids=sorted(late), unknown_timing_ids=sorted(unknown),
                  late_without_switch=sorted(late.intersection(result["without_switch"])),
                  late_replaced=sorted(late.intersection(result["replaced_before_paint"])))
    return result


def until(target):
    time.sleep(max(0, target-time.monotonic()))


def exercise(g, pid, sampler, seconds, start, ui=None, counter=None):
    # No screen dumps or guest pauses during scrolling.
    # Keep the typing cell at row 1, column 9 for the stock X11 observer.
    keys, writes, replies = [], [], []
    processes = {"qemu": pid}
    if ui:
        processes["presenter"] = ui.pid
    if sampler:
        processes["sampler"] = sampler.pid
    if counter:
        processes["counter"] = counter.pid
    until(start-.1)
    began = time.monotonic()
    before = {k: cpu_seconds(p) for k, p in processes.items()}
    for cycle in range(seconds//4):
        base = start+4*cycle
        for i in range(12):
            until(base+.2+.2*i)
            if counter and counter.poll() is not None:
                raise AssertionError("refresh observer exited")
            if ui and ui.poll() is not None:
                raise AssertionError(f"presenter exited, see {g.name}.log")
            if sampler and sampler.poll() is not None:
                raise AssertionError("window observer exited")
            keys.append((time.monotonic_ns(), int(i%2 == 0)))
            if ui and ui.keyboard:
                code = b"\x2d" if i%2 == 0 else b"\x0e"
                ui.keyboard.sendall(code)
                if ui.keyboard.recv(1) != code:
                    raise AssertionError("missing display keyboard response")
            else:
                g.send_key("x" if i%2 == 0 else "backspace")
            replies.append(time.monotonic_ns())
            time.sleep(.015)
        until(base+2.7)
        command = f"write note {cycle+1}"
        writes.append(time.monotonic_ns())
        g.type(command+"\n")
        if cycle+1 < seconds//4:
            until(base+3.4)
            g.type("clear\n\n")
    until(start+seconds+.1)
    elapsed = time.monotonic()-began
    busy = {k: round(100*(cpu_seconds(p)-before[k])/elapsed, 2) for k, p in processes.items()}
    until(start+seconds+.6)
    return keys, writes, busy, replies


def workload(g, pid, backend, seconds, rate, *, trace_log=None, ui=None, counter=None):
    g.key("ctrl", "ret")
    left = [BANNER, PROMPT]
    g.verify_pair("open", 1, left, [BANNER, PROMPT])
    g.type("install @downloads/scrollbench.pkg\n")
    g.verify_pair("installed", 1, left, [BANNER, PROMPT+"install @downloads/scrollbench.pkg",
                  "Checking package... Ctrl+C to stop.", "Installed. Use apps to check the build.", PROMPT])
    if ui:
        before = cpu_seconds(ui.pid)
        began = time.monotonic()
    idle = idle_cost(pid)
    if ui:
        ui_idle = round(100*(cpu_seconds(ui.pid)-before)/(time.monotonic()-began), 2)
    g.type(f"scrollbench {seconds} {rate}")
    start = time.monotonic()+2
    g.key("ret")
    initial = [line(n+1) for n in range(WARM)] + [""]
    g.verify_pair("filled", 1, left, initial, timeout=1)
    g.key("ctrl", "bracket_right")
    g.verify_pair("ready", 0, left, initial, timeout=1)
    if trace_log:
        set_tracing(g.execute, True)
    with observer(backend, g.name, ui.pid if ui else pid, timing=True) as (path, sampler):
        if trace_log and time.monotonic() >= start:
            raise AssertionError("missed start of installed trace")
        keys, writes, busy, replies = exercise(g, pid, sampler, seconds, start, ui, counter)
    if ui:
        end = (BUILD/f"{g.name}.present").stat().st_size
    if trace_log:
        set_tracing(g.execute, False)
        trace_end = trace_log.tell()
    prompt = terminal_grid([""]*7+[PROMPT], False, area=RIGHT)[7*28:8*28]
    frame = g.verify_pixels("receipt", prompt, timeout=10)
    producer, right = receipt(frame, seconds, rate)
    saves = seconds//4
    left = [BANNER if saves == 1 else PROMPT, PROMPT+f"write note {saves}",
            f"saved revision {saves} (durable)", PROMPT]
    g.verify_pair("complete", 0, left, right)
    g.type("shutdown\n")
    result = dict(producer=producer, saves=saves, keys=keys, write_commands_ns=writes, idle_cpu_percent=idle,
                  active_cpu_percent=busy, physical_verified=False)
    if ui:
        result.update(presenter_idle_cpu_percent=ui_idle, presenter_end_bytes=end,
                      test_keyboard="dbus" if ui.keyboard else "qmp", key_replies_ns=replies)
        if hasattr(ui, "xid"):
            result["test_keyboard"] = "x11"
            result["key_flush_ns"] = result.pop("key_replies_ns")
    if trace_log:
        result["trace_end_bytes"] = trace_end
    if path:
        # IDs are consecutive successful writes. They carry no evidence
        # about compositor acceptance, device fences or physical scanout.
        with path.open() as rows:
            result["window"] = analyze_window(rows, keys, producer, writes)
    return result


@contextmanager
def refresh_counter(name):
    # Start before the window sampler and stop after its final hold.
    path = BUILD/f"{name}.refresh"
    with path.open("w") as output, subprocess.Popen([BUILD/"observe-refresh"], stdout=output,
                                                     stdin=subprocess.PIPE) as process:
        try:
            yield process
        finally:
            process.stdin.close()
            try:
                if process.wait(timeout=5):
                    raise AssertionError(f"refresh observer failed, see {path}")
            except subprocess.TimeoutExpired:
                process.kill()
                raise


def measure(accel, seconds, rate, window, sample, *, mode=None, trial=0, present=False, vulkan=False,
            feedback=False, display_keys=False, timing_guest=False, scheduled=False, latest_ready=False,
            refresh=False, interactive=False):
    if interactive and not latest_ready:
        raise ValueError("interactive input requires latest-ready")
    if refresh and (not window or not sample or mode or present or timing_guest or feedback):
        raise ValueError("refresh observation requires ordinary sampled GTK or Vulkan")
    if latest_ready:
        if feedback or timing_guest or present or vulkan:
            raise ValueError("latest-ready requires the original paired image and its own presenter")
        vulkan = True
    if scheduled and not (feedback or timing_guest):
        raise ValueError("scheduled build requires a timing fixture")
    if display_keys and not feedback:
        raise ValueError("display keyboard requires timing fixture")
    if feedback and not vulkan:
        raise ValueError("timing feedback requires Vulkan")
    present = present or vulkan
    frontend = "vulkan" if vulkan else "present" if present else "gtk" if window else "none"
    if present and (mode or not window):
        raise ValueError("use a separate presenter window")
    trace = mode in ("trace", "both")
    if mode:
        if not window or not 0 < seconds <= 60 or seconds*rate > 3_600_000:
            raise ValueError("host comparison requires GTK and at most 60 seconds and 3600 updates")
        sample = mode in ("both", "window")
    backend = frontend if sample else "none"
    suffix = f"-host-{mode}-{trial}" if mode else ("-sample" if sample else "")
    if feedback:
        suffix += "-timing-keys" if display_keys else "-timing"
    elif timing_guest:
        suffix += "-timing-control"
    if latest_ready:
        suffix += "-latest"
    if scheduled:
        suffix += "-scheduled"
    if interactive:
        suffix += "-interactive"
    if refresh:
        suffix += "-refresh"
    name = f"installed-{accel}-{frontend}-{seconds}s-{rate}"+suffix
    env = None
    if trace:
        env = dict(os.environ, LD_PRELOAD=str((BUILD/"observe-gtk.so").resolve(strict=True)),
                   ZOSIMOS_SCROLL_FONT=str(Path("user/console/ascii.bin").resolve(strict=True)))
    # The log and raw window samples are replaced on every attempt. Do
    # not leave a successful report next to a later incomplete capture.
    output = BUILD/f"{name}.json"
    output.unlink(missing_ok=True)
    package = PACKAGE.read_bytes()
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp)
        if interactive:
            from test_mvp import extract_kit
            extract_kit(kit, folder)
        else:
            kit.extractall(folder)
        assert paired_display(json.loads((folder/"mounts.json").read_text()))
        assert (folder/"run.py").read_bytes() == Path("tools/mvp_vm.py").read_bytes()
        boot, disk = folder/"boot.img", folder/"volume-0.img"
        pages = None
        if timing_guest or feedback:
            from storage import GRID_APPS, prepare
            prepare(folder, json.loads((folder/"mounts.json").read_text()), boot, GRID_APPS,
                    binaries=BUILD/("mvp-scheduled" if scheduled else "mvp-timing"))
        if feedback:
            pages = folder/"timing.bin"
            pages.touch(mode=0o600, exist_ok=False)
            pages.write_bytes(bytes(56)+b"ZOSCLK01"+bytes(8192-64))
        digest = sha256(boot.read_bytes()).hexdigest()
        initial = Volume(disk)
        initial.verify()
        assert not initial.read_registrations() and "home/note" not in initial.paths
        append(initial, "downloads/scrollbench.pkg", package).verify()
        with monitor() as (qmp, execute), (BUILD/f"{name}.log").open("wb") as log:
            cmd = [os.environ["QEMU"], *recorded_drive(flags(accel, paired=True, headless=not window), boot), *qmp]
            if pages:
                cmd.extend(["-object", "memory-backend-file,id=timing,size=8192,share=on,mem-path=timing.bin",
                            "-device", "ivshmem-plain,memdev=timing,addr=0a.0"])
            if present:
                index = cmd.index("-display")
                cmd[index:index+2] = presenter.DISPLAY
            with subprocess.Popen(cmd, cwd=folder, stdout=log, stderr=subprocess.STDOUT, env=env) as vm:
                try:
                    if interactive:
                        from test_interactive import Interactive, measured_window
                        g = Interactive(execute, name)
                        window_ui = measured_window(folder, g, log)
                    else:
                        g = Grid(execute, name)
                        window_ui = presenter.launch(folder, name, log, vulkan=vulkan, latest_ready=latest_ready,
                                                     pages=pages, display_keys=display_keys)
                    enabled = verify_accel(execute, accel)
                    clock = refresh_counter(name) if refresh else nullcontext()
                    with (window_ui if present else nullcontext()) as ui, clock as counter:
                        report = workload(g, vm.pid, backend, seconds, rate, trace_log=log if trace else None,
                                          ui=ui, counter=counter)
                        assert vm.wait(timeout=15) == 0
                finally:
                    if vm.poll() is None:
                        vm.kill()
        assert sha256(boot.read_bytes()).hexdigest() == digest
        saved = Volume(disk)
        saved.verify()
        app, = saved.read_registrations().values()
        assert app.command == b"scrollbench" and app.digest == sha256(package).digest()
        assert saved.read("home/note") == str(report["saves"]).encode()
        assert saved.entries[saved.paths["home/note"]][7] == report["saves"]
    report.update(frontend=frontend, accel=accel, kvm_enabled=enabled, seconds=seconds,
                  millihertz=rate, boot_sha256=digest, package_sha256=app.digest.hex())
    if refresh:
        report["refresh_trace"] = True
    if mode:
        report.update(host_mode=mode, trial=trial)
    if present:
        keys = key_intervals(report["keys"], report["write_commands_ns"])
        if latest_ready:
            report["latest_ready"] = True
        report["present"] = presenter.replay(BUILD/f"{name}.present", report, keys)
    if feedback:
        import display_timing
        report["scheduled"] = scheduled
        report["timing"] = display_timing.replay(output, report, keys)
    if trace:
        report["delivery"] = installed_delivery(BUILD/f"{name}.log", report)
    output.write_text(json.dumps(report)+"\n")
    report["keys"] = len(report["keys"])
    report.pop("key_replies_ns", None)
    report.pop("key_flush_ns", None)
    if "window" in report:
        view = report["window"]
        for key in ("unobserved_write_ids", "late_ids", "unknown_timing_ids", "unobserved_late_ids"):
            view[key.removesuffix("_ids")+"_count"] = len(view.pop(key))
    for part in ("delivery", "present"):
        for key, value in report.get(part, {}).items():
            if isinstance(value, list) and key != "gtk_refresh_us":
                report[part][key] = len(value)
    print(name, json.dumps(report), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--window", action="store_true")
    output = parser.add_mutually_exclusive_group()
    output.add_argument("--present", action="store_true")
    output.add_argument("--vulkan", action="store_true")
    output.add_argument("--latest-ready", action="store_true", help="bounded Vulkan FIFO latest-ready")
    fixture = parser.add_mutually_exclusive_group()
    fixture.add_argument("--timing-guest", action="store_true", help="boot the timing build without the device")
    fixture.add_argument("--feedback", action="store_true", help="boot the timing build with two private pages")
    parser.add_argument("--scheduled", action="store_true", help="use the deadline-driven compositor experiment")
    parser.add_argument("--display-keys", action="store_true", help="send measured keys over the private console")
    parser.add_argument("--interactive", action="store_true", help="drive the actual X11 keyboard event path")
    parser.add_argument("--refresh", action="store_true", help="record the single-output X11 refresh counter")
    probes = parser.add_mutually_exclusive_group()
    probes.add_argument("--sample", action="store_true", help="sample the unscaled window on X11")
    probes.add_argument("--host", choices=("trace", "window", "both", "neither", "compare"))
    parser.add_argument("--seconds", type=int, default=4)
    parser.add_argument("--millihertz", type=int, default=60000)
    add_accel(parser)
    args = parser.parse_args()
    if not __debug__:
        parser.error("enable Python assertions")
    if args.scheduled and not (args.feedback or args.timing_guest):
        parser.error("--scheduled requires --feedback or --timing-guest")
    if args.display_keys and not args.feedback:
        parser.error("--display-keys requires --feedback")
    if args.feedback and not args.vulkan:
        parser.error("--feedback requires --vulkan")
    if args.latest_ready and (args.feedback or args.timing_guest):
        parser.error("--latest-ready requires the original paired image")
    if (args.present or args.vulkan or args.latest_ready) and (args.host or not args.window):
        parser.error("a separate presenter requires --window without --host")
    if args.interactive and not args.latest_ready:
        parser.error("--interactive requires --latest-ready")
    if args.refresh and (not args.sample or args.present or args.timing_guest or args.feedback):
        parser.error("--refresh requires --sample with ordinary GTK or Vulkan")
    if args.sample and not args.window:
        parser.error("sampling requires --window")
    if args.host and (not args.window or args.seconds > 60 or args.seconds*args.millihertz > 3_600_000):
        parser.error("--host requires --window, at most 60 seconds and at most 3600 updates")
    if args.seconds not in range(4, 601, 4) or not 50000 <= args.millihertz <= 144000:
        parser.error("use 4 to 600 seconds in multiples of four and 50000 to 144000 millihertz")
    accel = args.accel or (GRAPHICAL if args.window else FUNCTIONAL)
    select_profile(accel)
    for i, (_, mode) in enumerate(host_trials(["gtk"], args.host)):
        measure(accel, args.seconds, args.millihertz, args.window, args.sample, mode=mode, trial=i,
                present=args.present, vulkan=args.vulkan, feedback=args.feedback, display_keys=args.display_keys,
                timing_guest=args.timing_guest, scheduled=args.scheduled, latest_ready=args.latest_ready,
                refresh=args.refresh, interactive=args.interactive)
