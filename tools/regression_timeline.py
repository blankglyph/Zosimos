"""Observe the existing Make transcript. This journal never determines a test verdict."""
from contextlib import contextmanager
from datetime import datetime, timezone
from hashlib import sha256
import json
import re
import threading
import time


def command_line(line):
    match = re.fullmatch(r"python3 (?:-u )?tools/((?:test\w*|virtio_grid)\.py.*)", line)
    if match:
        script = match[1].strip()
        return "virtio_grid.py --test" if script.startswith("virtio_grid.py --test ") else script
    return None


def utc():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def phase(name):
    """Use only fixture names, never guest output. Useful in standalone Make logs too."""
    print("Scenario", utc(), name, flush=True)


class Monitor:
    """Copy only plan identifiers and line references. Never copy arbitrary test output."""
    def __init__(self, expected, label, stream):
        self.expected = expected
        self.label = label
        self.stream = stream
        self.script = None
        self.number = 0
        self.since = time.monotonic()
        self.last = self.since

    def emit(self, kind, **fields):
        self.last = time.monotonic()
        event = dict(at=utc(), ms=round(1000*(self.last-self.since)), event=kind, line=self.number, **fields)
        self.stream.write(json.dumps(event)+"\n")
        self.stream.flush()

    def observe(self, line):
        self.number += 1
        script = command_line(line)
        if script is not None:
            self.script = script if script in self.expected else None
            if self.script:
                self.emit("suite", target=self.expected[script][0], script=script)
            else:
                self.emit("setup")
        elif re.match(r"^(Traceback|AssertionError|FAIL[: ]|make(?:\[\d+\])?: \*\*\*)", line):
            self.emit("error")
        elif self.script:
            cases = self.expected[self.script][1]
            if line.startswith("PASS "):
                case = self.label(self.script, line[5:])
                self.emit("observed", case=case if case in cases else "unrecognized")
            elif line.startswith(("Starting ", "Scenario ", "Boot ")):
                name = line.partition(" ")[2]
                if line.startswith("Boot "):
                    if not self.script.startswith("test_hardware_move.py"):
                        return
                    name = name.partition(" -> ")[2]
                elif line.startswith("Scenario "):
                    name = name.partition(" ")[2]
                elif self.script == "test_recovery.py":
                    name = "recovery "+name
                elif self.script == "test_activation.py":
                    name = name.removeprefix("activation ")
                if self.script == "test_offline.py" and name in ("interrupted save", "stalled match"):
                    self.emit("scenario", case=name)
                elif name in cases or any(c.startswith(name+" ") for c in cases):
                    self.emit("scenario", case=name)

    def follow(self, source, done):
        # Keep Make writing directly to its original file. A slow journal cannot
        # backpressure the guest. Do not parse a partially written result.
        pending = b""
        while True:
            finished = done.is_set()
            lines = (pending+source.read()).split(b"\n")
            pending = lines.pop()
            for line in lines:
                self.observe(line.decode(errors="replace"))
            if finished:
                if pending:
                    self.emit("partial-line")
                return
            if time.monotonic()-self.last >= 5:
                self.emit("heartbeat")
            done.wait(.2)


@contextmanager
def watch(log, expected, label):
    """Record attempt boundaries even if a command raises or is cancelled."""
    done = threading.Event()
    with log.open("rb") as source, log.with_name("events.jsonl").open("x") as stream:
        monitor = Monitor(expected, label, stream)
        monitor.emit("start")
        errors = []
        def follow():
            try:
                monitor.follow(source, done)
            except Exception as exc:
                errors.append(exc)
        thread = threading.Thread(target=follow, daemon=True)
        thread.start()
        finished = False
        try:
            yield
            finished = True
        finally:
            done.set()
            thread.join()
            if errors:
                raise errors[0]
            monitor.emit("end" if finished else "interrupted")


def instant(value):
    when = datetime.fromisoformat(value)
    if when.tzinfo is None:
        raise ValueError("include Z or a numeric UTC offset in the incident time")
    return when.astimezone(timezone.utc)


def describe(path, when):
    """Return observations up to the selected time. No inference from a later PASS."""
    previous = None
    last = {}
    failure = None
    for raw in path.read_bytes().splitlines(keepends=True):
        if not raw.endswith(b"\n"):
            break  # Writer still active or interrupted mid-record.
        event = json.loads(raw)
        stamp = instant(event["at"])
        if previous and stamp < previous:
            raise ValueError("clock moved backwards")
        previous = stamp
        if stamp > when:
            break
        kind = event["event"]
        if kind in ("suite", "setup"):
            last = {"suite_line": event["line"]}
            if kind == "suite":
                last.update(target=event["target"], script=event["script"])
        if kind in ("scenario", "observed", "error"):
            last["marker"] = kind
            last["line"] = event["line"]
            last["observed_at"] = event["at"]
        if kind == "scenario":
            last.update(last_started=event["case"], start_line=event["line"])
        if kind == "observed":
            last["last_result"] = event["case"]
        if kind == "error" and not failure:
            # Make -k can advance to another suite after a failure.
            failure = {k: last[k] for k in ("target", "script", "last_started", "line", "observed_at") if k in last}
        last["seen"] = stamp.isoformat(timespec="milliseconds")
        if kind in ("end", "interrupted"):
            last["state"] = kind
            break
    if not last:
        return None
    age = (when-instant(last["seen"])).total_seconds()
    last.setdefault("state", "recent activity" if age <= 10 else "unknown, no end recorded")
    if failure:
        last["first_error"] = failure
    return last


def incident(folder, at=None, support=False):
    """Read only named attempt journals under this run or its direct children."""
    when = instant(at) if at else datetime.now(timezone.utc)
    if not folder.is_dir():
        raise ValueError("missing report directory")
    pattern = "*/attempt-*/start.json"
    paths = list(folder.glob(pattern)) + list(folder.glob("*/"+pattern))
    results, gaps, missing = [], 0, 0
    for start_path in sorted(paths):
        try:
            start = json.loads(start_path.read_text())
            if instant(start["started"]) > when:
                continue
            path = start_path.with_name("events.jsonl")
            if not path.is_file():
                missing += 1
                continue
            event = describe(path, when)
            if not event:
                continue
            if not re.fullmatch("[a-f0-9]{64}", start["snapshot"]):
                raise ValueError("invalid snapshot")
            key = start["snapshot"]+"/"+start["batch"]+"/"+path.parent.name
            item = dict(snapshot=start["snapshot"][:12], attempt=sha256(key.encode()).hexdigest()[:12],
                        state=event["state"], seen=event["seen"])
            if not support:
                item.update(event, log=str(path.with_name("make.log")), batch=start["batch"])
            else:
                # Shared output contains no file names, raw lines or fixture data.
                item["marker"] = event.get("marker", "batch")
            results.append(item)
        except (OSError, ValueError, KeyError, TypeError):
            gaps += 1
    results.sort(key=lambda r: instant(r["seen"]), reverse=True)
    active = [r for r in results if r["state"] == "recent activity"]
    return dict(at=when.isoformat(), recent=active,
                unfinished=[r for r in results if r["state"].startswith("unknown")],
                latest_closed=[r for r in results if r["state"] in ("end", "interrupted")][:3],
                unreadable=gaps, without_journal=missing,
                scope="Recorded Make attempts only. Times reflect host observation. "
                      "No policy verdict or causal attribution. An end marker is not a test verdict.")
