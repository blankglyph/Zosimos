"""Private host display connection for the paired workload only."""
from array import array
from contextlib import contextmanager, ExitStack
import json
import socket
import subprocess

from bundle import BUILD
from host_delivery import KeyTransitions, WARM, distribution

DISPLAY = ["-display", "dbus,p2p=on,gl=off", "-qmp", "unix:present-control,server=on,wait=off"]


@contextmanager
def display_monitor(folder):
    with socket.socket(socket.AF_UNIX) as control:
        control.settimeout(5)
        control.connect(str(folder/"present-control"))
        with control.makefile("rb") as replies:
            if "QMP" not in json.loads(replies.readline()):
                raise AssertionError("missing presenter monitor greeting")

            def command(name, fd=None, **args):
                wire = (json.dumps(dict(execute=name, arguments=args))+"\n").encode()
                rights = [] if fd is None else [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array("i", [fd]))]
                if control.sendmsg([wire], rights) != len(wire):
                    raise AssertionError("short monitor write")
                while True:
                    response = json.loads(replies.readline())
                    if "event" not in response:
                        if "return" not in response:
                            raise AssertionError(response)
                        return
            command("qmp_capabilities")
            yield command


def attach(folder, peer):
    # Only the display peer goes to the UI. The launcher owns QMP.
    with display_monitor(folder) as command:
        command("getfd", peer.fileno(), fdname="display")
        command("add_client", protocol="@dbus-display", fdname="display")


@contextmanager
def launch(folder, name, log, *, vulkan=False, pages=None, display_keys=False, latest_ready=False):
    local, peer = socket.socketpair()
    with local, peer, ExitStack() as ports, (BUILD/f"{name}.present").open("wb") as records:
        attach(folder, peer)
        peer.close()
        binary = "presenter-vulkan" if vulkan else "presenter"
        if latest_ready:
            if not vulkan or pages or display_keys:
                raise ValueError("invalid latest-ready fixture")
            binary = "presenter-latest"
        command = [BUILD/binary, pages] if pages else [BUILD/binary]
        keyboard, fds = None, ()
        if display_keys:
            if not pages:
                raise ValueError("keyboard probe requires timing fixture")
            keyboard, remote = socket.socketpair()
            ports.enter_context(keyboard)
            ports.enter_context(remote)
            keyboard.settimeout(8)
            fds = (remote.fileno(),)
            command.append(str(remote.fileno()))
        with subprocess.Popen(command, stdin=local, stdout=records, stderr=log, pass_fds=fds) as ui:
            local.close()
            if display_keys:
                remote.close()
            ui.keyboard = keyboard
            try:
                yield ui
                if ui.wait(timeout=5):
                    raise AssertionError(f"presenter failed, see {name}.log")
            finally:
                if ui.poll() is None:
                    ui.kill()


def analyze(records, sent, keys, samples=None, *, vulkan=False, latest_ready=False):
    """Replay the independent snapshot, submission, completion and idle records."""
    if latest_ready and not vulkan:
        raise ValueError("latest-ready requires Vulkan traces")
    inputs = KeyTransitions(keys)
    frames, held, completed = {}, {}, {}
    received, submitted, shown, skipped = set(), set(), {}, []
    offered = set(range(WARM+1, WARM+sent+1))
    pending = last_submission = submit_time = release_time = wait_time = 0
    newest = WARM
    previous_msc = 0
    costs = []
    records = iter(records)
    if vulkan:
        marker, *config = next(records, "").split() or [""]
        if marker != ("L" if latest_ready else "V") or len(config) != 5:
            raise AssertionError("missing Vulkan timing configuration")
        stage, clock, domain, period, images = map(int, config)
        if stage not in (2, 4, 8) or min(clock, domain) < 0 or period <= 0 or not 2 <= images <= 8:
            raise AssertionError("invalid Vulkan timing configuration")
        if latest_ready and (stage == 2 or images < 4):
            raise AssertionError("invalid latest-ready configuration")
        waits, timing, inflight, releases = {}, {}, [], {}
        peak = queued_early = 0
        acquisitions, queued = [], {}
    for row in records:
        kind, *fields = row.split()
        serial, stamp, *details = map(int, fields)
        if stamp < 0:
            raise AssertionError("invalid host timestamp")
        if kind == "F":
            number, key = details
            if serial != len(frames)+1 or serial > 131072 or key not in (-1, 0, 1):
                raise AssertionError("invalid presenter snapshot")
            if number in (-1, WARM) and not received:
                pass  # Installation and warm-up
            elif number not in offered or number < newest:
                raise AssertionError("invalid or out-of-order content")
            else:
                newest = number
                received.add(number)
            frames[serial] = number, key, stamp
            continue
        if serial not in frames:
            raise AssertionError("unknown snapshot")
        number, key, start = frames[serial]
        if kind == "S":
            if latest_ready:
                slot, began = details
                if not max(start, release_time) <= began <= stamp:
                    raise AssertionError("invalid acquisition interval")
                acquisitions.append(stamp-began)
            else:
                slot, = details
            # Latest-ready has one uploader and two independent waits.
            # The second submission can precede the first completion.
            if (serial <= last_submission or slot not in range(2 if vulkan and not latest_ready else 3) or
                    slot in held or stamp < start or
                    (latest_ready and (held or len(inflight) >= 2 or stamp < release_time)) or
                    (not latest_ready and (pending or stamp < wait_time))):
                raise AssertionError("overlapping or stale submission")
            held[slot] = serial, stamp
            submit_time = stamp
            last_submission = serial
            if latest_ready:
                inflight.append(serial)
                peak = max(peak, len(inflight))
            else:
                pending = serial
            submitted.add(number)
        elif kind == "R":
            if latest_ready:
                slot, queued[serial] = details
                if not submit_time <= queued[serial] <= stamp:
                    raise AssertionError("invalid queue interval")
            else:
                slot, = details
            if slot not in held or held[slot][0] != serial or stamp < held[slot][1]:
                raise AssertionError("unmatched buffer release")
            release_time = stamp
            if latest_ready:
                releases[serial] = stamp
            del held[slot]
        elif vulkan and kind == "W":
            if latest_ready:
                if (details or not inflight or serial != inflight[0] or serial not in releases or
                        stamp < max(wait_time, releases[serial])):
                    raise AssertionError("unexpected latest-ready wait")
                inflight.pop(0)
                queued_early += queued[serial] < wait_time
            elif details or serial != pending or held or stamp < release_time:
                raise AssertionError("unexpected Vulkan wait")
            pending = 0
            waits[serial] = wait_time = stamp
        elif vulkan and kind == "T":
            # A driver report may arrive later. Zero means the stage time
            # is unavailable. Never subtract driver time from host time.
            if details or serial not in (releases if latest_ready else waits) or serial in timing:
                raise AssertionError("unexpected Vulkan timing")
            timing[serial] = stamp
        elif not vulkan and kind == "C":
            mode, ust, msc = details
            if (serial != pending or mode not in (0, 1, 2, 3) or ust < 0 or
                    msc < previous_msc or stamp < submit_time):
                raise AssertionError("invalid presentation feedback")
            completed[serial] = ust, msc, mode
            previous_msc = msc
            pending = 0
            if mode == 2:
                skipped.append(serial)
            else:
                inputs.observe(start, stamp, key)
                if number in offered:
                    shown.setdefault(number, (stamp, msc))
                    costs.append(stamp-start)
        else:
            raise AssertionError("unrecognized presenter record")

    if vulkan:
        if pending or inflight or held or waits.keys() != timing.keys() or WARM+sent not in submitted:
            raise AssertionError("incomplete Vulkan trace")
        previous = 0
        reports = []
        for serial, stamp in waits.items():
            number, key, start = frames[serial]
            # A replaced request can still complete its wait. Never use
            # an untimed latest-ready image as evidence of a visible edit.
            if latest_ready and not timing[serial]:
                continue
            inputs.observe(start, stamp, key)
            if timing[serial]:
                if timing[serial] < previous or (latest_ready and timing[serial] == previous):
                    raise AssertionError("invalid driver clock order")
                previous = timing[serial]
                if number in offered:
                    reports.append(previous)
                    shown.setdefault(number, previous)
            if number in offered:
                costs.append(stamp-start)
        # Multiple reports in one nominal refresh can describe edits to
        # the same numbered update. Keep that separate from ID cadence.
        close_reports = sum(2*(b-a) < period for a, b in zip(reports, reports[1:]))
        stamps = list(shown.values())
        steps = [b-a for a, b in zip(stamps, stamps[1:])]
        return dict(received=len(received), submitted=len(submitted & offered), timed_ids=len(shown),
                    missing_at_receiver=sorted(offered-received), replaced=sorted(received-submitted),
                    untimed_ids=sorted((submitted & offered)-shown.keys()), zero_timestamps=sum(not t for t in timing.values()),
                    stage=stage, clock=clock, domain_id=domain, period_ns=period, swapchain_images=images,
                    latest_ready=latest_ready, peak_outstanding=peak if latest_ready else 1,
                    acquire_ms=distribution(acquisitions), queued_before_prior_wait=queued_early,
                    active_stage_reports=len(reports), intervals_below_half_period=close_reports,
                    stage_interval_ms=distribution(steps), long_intervals=sum(2*dt > 3*period for dt in steps),
                    receive_to_wait_ms=distribution(costs), keys_waited=len(inputs.latency),
                    input_to_wait_ms=distribution(inputs.latency))
    if pending or held or WARM+sent not in shown:
        raise AssertionError("incomplete presenter trace")
    matched = None
    if samples is not None:
        matched = set()
        for line in samples:
            if line.startswith("P "):
                _, ust, msc, serial, mode = map(int, line.split()[1:])
                if completed.get(serial) != (ust, msc, mode) or serial in matched:
                    raise AssertionError("inconsistent X11 completion")
                matched.add(serial)

    changes = list(shown.values())
    steps = [(b[0]-a[0], b[1]-a[1]) for a, b in zip(changes, changes[1:])]
    return dict(received=len(received), submitted=len(submitted & offered), completed=len(shown),
                missing_at_receiver=sorted(offered-received), replaced=sorted(received-submitted),
                without_completion=sorted((submitted & offered)-shown.keys()), skipped_serials=skipped,
                sample_confirmations=None if matched is None else len(matched),
                zero_ust=sum(not ust for ust, _, _ in completed.values()),
                refresh_counter_gaps=sum(n > 1 for _, n in steps),
                same_refresh_counter=sum(n == 0 for _, n in steps),
                completion_interval_ms=distribution([dt for dt, _ in steps]),
                receive_to_completion_ms=distribution(costs),
                keys_completed=len(inputs.latency), input_to_completion_ms=distribution(inputs.latency))


def replay(path, report, keys):
    # Cut off before receipt, shutdown and destruction of the last pixmap.
    limit = report["presenter_end_bytes"]
    if not 0 < limit <= 32*1024*1024:
        raise AssertionError("invalid presenter log size")
    with path.open("rb") as log:
        raw = log.read(limit)
    if len(raw) != limit or not raw.endswith(b"\n"):
        raise AssertionError("truncated presenter trace")
    rows = raw.decode().splitlines()
    sent = report["producer"]["sent"]
    if report.get("frontend") == "vulkan":
        return analyze(rows, sent, keys, vulkan=True, latest_ready=report.get("latest_ready", False))
    if "window" in report:
        with path.with_suffix(".window").open() as samples:
            return analyze(rows, sent, keys, samples)
    return analyze(rows, sent, keys)
