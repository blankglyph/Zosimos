"""Analyze short Q35 host traces. Only the GTK probe identifies image content."""
import math
import re

WARM = 7
COMMANDS = ("res_xfer_toh_2d", "set_scanout", "res_flush")
# A transfer, a switch on output zero and a full flush of that same resource.
FORMATS = (
    r"res_xfer_toh_2d res 0x([12])",
    r"set_scanout id 0, res 0x([12]), w 1920, h 1080, x 0, y 0",
    r"res_flush res 0x([12]), w 1920, h 1080, x 0, y 0",
)


def distribution(samples):
    if not samples:
        return None
    values = sorted(samples)
    return {name: round(values[math.ceil(q*len(values))-1]/1e6, 3)
            for name, q in (("p50", .5), ("p95", .95), ("p99", .99), ("max", 1))}


class KeyTransitions:
    """Match a change in the typed cell only within its own injection interval."""
    def __init__(self, keys):
        self.keys = keys
        self.index = 0
        self.last = None
        self.latency = []

    def observe(self, start, end, key):
        matched = None
        while self.index+1 < len(self.keys) and start >= self.keys[self.index+1][0]:
            self.index += 1
        if self.index < len(self.keys):
            sent, expected = self.keys[self.index]
            if start >= sent and key == expected and self.last == 1-expected:
                matched = sent
                self.latency.append(end-sent)
                self.index += 1
        if key in (0, 1):
            self.last = key
        return matched


def set_tracing(execute, enabled):
    for cmd in COMMANDS:
        execute("trace-event-set-state", name="virtio_gpu_cmd_"+cmd, enable=enabled)


def console_intervals(rows):
    # Some QEMU builds omit this event. Leave the interval unknown.
    return [int(m[1]) for line in rows
            if (m := re.fullmatch(r"console_refresh interval ([0-9]+) ms", line))]


def swap_summary(rows, began, ended):
    # Include only calls started in the active CPU sample. Swap calls can
    # repeat an image. Never assign IDs or infer physical refresh from them.
    renderer = None
    starts, durations = [], []
    last = 0
    for line in rows:
        if not line.startswith("Z "):
            continue
        if line.startswith("Z renderer ") and renderer is None:
            renderer = line.removeprefix("Z renderer ").strip()
            continue
        if not renderer or not line.startswith("Z swap "):
            raise AssertionError(f"unexpected SDL marker: {line}")
        start, end = map(int, line.split()[2:])
        if not last <= start <= end:
            raise AssertionError("invalid SDL swap clock")
        last = end
        if began <= start < ended:
            starts.append(start)
            durations.append(end-start)
    if not starts:
        raise AssertionError("no SDL GL swaps during the stream")
    return dict(renderer=renderer, calls=len(starts), duration_ms=distribution(durations),
                interval_ms=distribution([b-a for a, b in zip(starts, starts[1:])]))


def start_flags(flags):
    if len(flags) != WARM or set(flags)-set("01?"):
        raise AssertionError("invalid start flags")
    return flags


def record_timing(timing, ids, flags):
    for n, flag in zip(ids, flags):
        if flag == "?":
            continue
        if n <= WARM:
            if flag != "0":
                raise AssertionError("marked warm-up line")
        elif timing.setdefault(n, int(flag)) != int(flag):
            raise AssertionError("conflicting start flags")


def host_events(rows, *, timing=None):
    # QMP enables the three commands after the warm-up. Only an image
    # created between a matching SET_SCANOUT and FLUSH identifies a switch.
    phase = resource = last = 0
    active = created = False
    available = timing is None
    for line in rows:
        if line.startswith("virtio_gpu_cmd_"):
            if not available:
                raise AssertionError("no usable GTK window at trace start")
            active = True
            match = re.fullmatch(FORMATS[phase], line.removeprefix("virtio_gpu_cmd_"))
            if not match:
                raise AssertionError(f"unexpected GPU command or trace format: {line}")
            current = int(match[1])
            if phase == 0:
                if resource == current:
                    raise AssertionError("paired resources did not alternate")
                resource, created = current, False
            elif resource != current:
                raise AssertionError("GPU command changed resources mid-switch")
            if phase == 2 and not created:
                raise AssertionError("missing GTK image for scanout")
            phase = (phase+1) % 3
        elif line.startswith("Z "):
            if line == "Z overflow":
                raise AssertionError("GTK marker limit reached")
            if timing is not None and line.startswith("Z V "):
                stamp, mapped, width, height = map(int, line.split()[2:])
                if stamp < last or mapped not in (0, 1) or min(width, height) < 0:
                    raise AssertionError("invalid GTK window state")
                last = stamp
                available = mapped == 1 and width >= 1920 and height >= 1080
                if active and not available:
                    raise AssertionError(f"GTK window unavailable at {stamp} ns")
                continue
            if not active:
                continue
            if line.startswith("Z Q "):
                stamp, frame, interval = map(int, line.split()[2:])
                if stamp < last or frame < 0 or interval < 0:
                    raise AssertionError("invalid GTK redraw request")
                last = stamp
                yield "Q", stamp, stamp, frame, interval
                continue
            _, kind, a, b, n, k, *extra = line.split()
            start, end, number, key = map(int, (a, b, n, k))
            if kind not in ("S", "P") or not last <= start <= end or key not in (-1, 0, 1):
                raise AssertionError("invalid GTK marker")
            last = end
            if kind == "S":
                if phase != 2 or created:
                    raise AssertionError("unmatched GTK image")
                created = True
                if timing is not None:
                    if len(extra) != 1:
                        raise AssertionError("missing GTK image timing flags")
                    record_timing(timing, range(number-WARM+1, number+1), start_flags(extra.pop()))
            if extra:
                raise AssertionError("unexpected GTK marker fields")
            # Paint can occur before or after flush and even while the
            # next image transfers. Never pair paints by command ordinal.
            yield kind, start, end, number, key
    if phase or not active:
        raise AssertionError("missing or truncated QEMU trace")


def delivery_summary(rows, records, keys, window):
    guest = {n for n, *_ in records if n > WARM}
    missing = set(window["unobserved_guest_ids"]) if window is not None else None
    return analyze_delivery(rows, guest, keys, missing)


def analyze_delivery(rows, guest, keys, missing_window, *, timing=None):
    """Join ordered switches and paints against a known set of content IDs."""
    surfaces, paints = {}, {}
    current, previous_key = WARM, 0
    switched = sibling = combined = redraws = invalid = 0
    uncertain = set()
    paint_work = []
    requested, shared_counter, refresh = set(), set(), set()
    requests = 0
    last_frame, last_requested = -1, None
    input_cell = KeyTransitions(keys)
    for kind, start, end, a, b in host_events(rows, timing=timing):
        if kind == "Q":
            frame, interval = a, b
            if current == WARM:
                continue
            if frame < last_frame:
                raise AssertionError("GTK drawing clock went backwards")
            if frame == last_frame and current != last_requested:
                shared_counter.add(last_requested)
            last_frame, last_requested = frame, current
            requested.add(current)
            refresh.add(interval)
            requests += 1
            continue
        number, key = a, b
        if kind == "S":
            if number not in guest or number < current:
                raise AssertionError("unrecognized or out-of-order scanout content")
            if key >= 0 and previous_key >= 0 and key != previous_key:
                if current == number:
                    sibling += 1
                else:
                    combined += 1
            current, previous_key = number, key
            surfaces.setdefault(number, start)
            switched += 1
        else:
            input_cell.observe(start, end, key)
            if current == WARM:
                continue
            if number == -1:
                # Unknown glyphs or a clip that covers only part of the strip.
                uncertain.add(current)
                invalid += 1
                continue
            if number != current:
                raise AssertionError("paint source differs from active GTK image")
            paints.setdefault(number, end)
            paint_work.append(end-start)
            redraws += 1

    if not paints or max(guest) not in paints:
        raise AssertionError("no complete terminal paint at the end of the trace")
    # A missing surface, an ambiguous paint or contradicting X11 evidence
    # cannot establish that GTK skipped a frame.
    unseen = guest-paints.keys()
    absent = guest-surfaces.keys()
    unknown = unseen & uncertain
    if missing_window is not None:
        unknown |= unseen-missing_window
    # The diagnostic starts at guest acknowledgements, so absence from
    # the host trace is ambiguous there. An installed application starts
    # at completed writes. Track writes without a distinct switch separately.
    if timing is None:
        unknown |= absent
    times = list(paints.values())
    replaced = unseen-unknown-absent
    details = {}
    if timing is not None:
        stamps = list(surfaces.values())
        details.update(without_switch=sorted(absent-unknown),
                       switch_interval_ms=distribution([b-a for a, b in zip(stamps, stamps[1:])]))
    return dict(switches=switched, surface_ids=len(surfaces), key_only_switches=sibling,
                combined_switches=combined, paint_calls=redraws, paint_ids=len(paints),
                redraw_requests=requests, requested_ids=len(requested), gtk_refresh_us=sorted(refresh),
                ambiguous_paints=invalid, unknown_ids=sorted(unknown),
                replaced_before_paint=sorted(replaced),
                replaced_after_request=sorted(replaced & requested),
                replaced_in_same_gtk_frame=sorted(replaced & shared_counter),
                painted_without_sample=sorted(missing_window & paints.keys()) if missing_window is not None else None,
                surface_to_paint_ms=distribution([t-surfaces[n] for n, t in paints.items()]),
                paint_work_ms=distribution(paint_work),
                paint_interval_ms=distribution([b-a for a,b in zip(times,times[1:])]),
                keys_painted=len(input_cell.latency), input_to_paint_ms=distribution(input_cell.latency),
                **details)
