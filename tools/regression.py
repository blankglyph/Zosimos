"""Run the functional regression plan on isolated exports and audit saved attempts."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
import zipfile

import regression_frames as frames
import regression_timeline as timeline

ROOT = Path(__file__).resolve().parents[1]
BATCHES = {
    "ordinary": "test-boot test-activation test-pressure test-recovery test-compute",
    "grid": "test-grid",
    "kit": "test-system test-offline test-retirement",
    "platform": "test test-q35 test-pci test-uefi test-storage test-memory-objects",
    "moves": "test-slow-save test-save-recovery test-hardware-move test-hardware-move-matrix test-mvp-paired",
    "drives": "test-drives",
    "binding": "test-binding",
    "sata": "test-sata",
    "app": "test-local-app",
    "lifecycle": "test-lifecycle",
    "video": "test-pointer test-virtio-grid test-terminal-session",
    "display": "test-display",
    "contention": "test-contention",
}
QUIET = ("display", "contention")
LANES = (("ordinary",), ("grid", "sata"), ("kit", "platform", "moves", "drives"), ("app", "lifecycle", "video", "binding"))
PAIRED = ("ordinary", "kit", "moves", "binding", "sata")


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def plan():
    sections = {}
    for line in Path(__file__).with_name("regression_cases.txt").read_text().splitlines():
        if not line or line.startswith("#"):
            continue
        if line.startswith("[") and line.endswith("]"):
            key = tuple(line[1:-1].split(" ", 1))
            require(key not in sections, f"duplicate section {line}")
            sections[key] = []
        else:
            require(line not in sections[key], f"duplicate case {line}")
            sections[key].append(line)
    targets = " ".join(BATCHES.values()).split()
    require(len(set(targets)) == len(targets) and all(sections.values()) and
            list(dict.fromkeys(t for t, _ in sections)) == targets, "case plan disagrees with targets")
    return sections


def label(script, result):
    # Measurements and observed stage lists remain in the raw record.
    if script in ("test_activation.py", "test_offline.py", "test_offline_functional.py"):
        return re.sub(r" \[[0-9, ]+\]$", "", result)
    if script == "test_startup_memory.py":
        if re.fullmatch(r"boundary \d+K refused, \d+K starts", result):
            return "boundary"
        return re.sub(r" (free \d+|with storage \[.*\])$", "", result)
    if script == "test_recovery.py":
        return re.sub(r" provider generation \d+$", "", result)
    if script == "test_power_cut.py":
        return re.sub(r"(?<=states) \d+$", "", result)
    return result


def observations(batch, text):
    """Match each observation to its script, including nested and repeated Make targets."""
    expected = {s: (t, cases) for (t, s), cases in plan().items() if t in BATCHES[batch].split()}
    return match_observations(batch, text, expected)


def pressure_evidence(key, lines):
    if not lines or len(lines) != 5 or lines[:2] != ["boot", "kit"]:
        return False
    cost, reader = (334, "display") if key.startswith("pressure-96M-") else (1647, "renderer")
    held, outcome, refund = lines[2:]
    front = re.fullmatch(rf"Held front ([1-9]\d*) overlap {cost}", held)
    if not front:
        return False
    ident = int(front[1])
    if key.endswith("-coordinator"):
        return (outcome == f"Restored writer {ident} grant {ident+1} focus retained" and
                refund == f"Returned credit {cost} frames to {reader}")
    live = re.fullmatch(rf"Live old and replacement fronts {ident} ([1-9]\d*) disjoint, overlap {cost}", outcome)
    return (live is not None and int(live[1]) != ident and
            refund == f"Returned overlap {cost} frames after last read")


def match_observations(batch, text, expected):
    """Match a fixed script inventory without scheduling any Make targets."""
    commands, records, identities, kits, errors = [], [], {}, {}, []
    script = None
    started = {}
    pressure = None
    for number, line in enumerate(text.splitlines(), 1):
        command = timeline.command_line(line)
        if command:
            script = command
            if script in expected:
                commands.append(script)
        if script in ("test_activation.py", "test_recovery.py", "test_pressure.py"):
            if line.startswith("Starting "):
                key = line.removeprefix("Starting ").removeprefix("activation ")
                if script == "test_pressure.py":
                    if pressure is not None:
                        errors.append(f"overlapping pressure cases on line {number}")
                    pressure = []
                if (script, key) in started:
                    errors.append(f"duplicate start on line {number}")
                started[script, key] = number
        if re.match(r"^(Traceback|AssertionError|FAIL[: ]|make(?:\[\d+\])?: \*\*\*)", line):
            errors.append(f"line {number}: {line}")
        identity = re.fullmatch(r"Boot SHA-256 ([0-9a-f]{64}),? volume (\d+)", line)
        if identity and script in expected:
            identities.setdefault(script, []).append(dict(boot=identity[1], volume=identity[2]))
        kit = re.fullmatch(r"Shipped kit ([0-9a-f]{64}) volume (\d+)", line)
        if kit and script in expected:
            kits.setdefault(script, []).append(dict(boot=kit[1], volume=kit[2]))
        if script == "test_pressure.py" and (identity or kit or line.startswith(
                ("Held front ", "Live old and replacement fronts ", "Returned overlap ",
                 "Restored writer ", "Returned credit "))):
            if pressure is None:
                errors.append(f"pressure evidence outside a case on line {number}")
            else:
                pressure.append("boot" if identity else "kit" if kit else line)
        if line.startswith("PASS "):
            if script not in expected:
                errors.append(f"unexpected result on line {number}")
                continue
            case = label(script, line[5:])
            entry = dict(target=expected[script][0], script=script, case=case, line=number, observed=line[5:])
            if script in ("test_activation.py", "test_recovery.py", "test_pressure.py"):
                key = case
                if script == "test_pressure.py":
                    key = case.partition(" ")[0]
                    if not pressure_evidence(key, pressure):
                        errors.append(f"missing or unexpected pressure evidence for {key}")
                    pressure = None
                elif script == "test_recovery.py":
                    key = case.split()[1]
                entry["start_line"] = started.get((script, key))
                if not entry["start_line"]:
                    errors.append(f"missing start for {case}")
                if not case.startswith("reopen "):
                    started.pop((script, key), None)
            records.append(entry)
    if started:
        errors.append(f"unfinished cases {list(started)}")
    if commands != list(expected):
        errors.append(f"expected commands {list(expected)}, saw {commands}")
    wanted = [(s, c) for s, (_, cases) in expected.items() for c in cases]
    actual = [(r["script"], r["case"]) for r in records]
    if actual != wanted:
        missing = [c for c in wanted if c not in actual]
        extra = [c for c in actual if c not in wanted or actual.count(c) > 1]
        errors.append(f"case sequence mismatch, missing {missing}, unexpected or duplicated {extra}")
    if batch == "kit":
        baseline = kits.get("test_system.py", [])
        if len(baseline) != 1 or any(kits.get(s) != baseline for s in expected):
            errors.append("missing or inconsistent paired boot or volume identity")
        # Every kit suite gets exactly one independent installation.
        own = [i for script in expected for i in identities.get(script, [])]
        if (any(len(identities.get(s, [])) != 1 for s in expected) or
                any(len({i[k] for i in own}) != len(expected) for k in ("boot", "volume"))):
            errors.append("the kit installations share an identity or report the wrong count")
    if batch == "ordinary":
        boots = [tuple(kit.values()) for found in kits.values() for kit in found]
        if len(boots) != 9 or len(set(boots)) != 1:
            errors.append("missing or inconsistent ordinary boot identity")
    return dict(cases=records, identities=identities, kits=kits, errors=errors)


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def write(path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=2)+"\n")
    tmp.replace(path)


def now():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def freeze(folder):
    folder.mkdir(parents=True, exist_ok=False)
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=ROOT)
    paths = git("ls-files", "-co", "--exclude-standard", "-z").decode().split("\0")
    sources = {}
    for name in sorted(set(paths)-{""}):
        src = ROOT/name
        if not src.exists():  # tracked deletion
            continue
        require(src.is_file() and not src.is_symlink(), f"expected a regular source file: {name}")
        copy = folder/"source"/name
        copy.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, copy)
        sources[name] = digest(copy)
    write(folder/"snapshot.json", dict(head=git("rev-parse", "HEAD").decode().strip(), files=sources,
                                      targets=BATCHES, started=now()))


def source_check(root, files):
    for name, value in files.items():
        path = root/name
        require(path.is_file() and digest(path) == value, f"changed input {path}")


def snapshot(folder):
    info = json.loads((folder/"snapshot.json").read_text())
    require(info["targets"] == BATCHES, "different regression plan")
    source_check(folder/"source", info["files"])
    for name in ("tools/regression.py", "tools/regression_frames.py", "tools/regression_timeline.py",
                 "tools/regression_cases.txt"):
        require(digest(ROOT/name) == info["files"][name], f"run with matching {name}")
    return info["files"]


def artifact_paths(work, batch):
    paths = []
    if batch in PAIRED:
        paths = [work/"build/zosimos-mvp.zip", work/"build/mvp-paired/BOOTX64.EFI"]
        paths.extend(sorted((work/"build/mvp-paired").glob("*.elf")))
    if batch == "ordinary":
        paths.extend(work/"build"/name for name in frames.PRESSURE)
    return [str(p.relative_to(work)) for p in paths]


def artifacts(work, batch):
    return {name: digest(work/name) for name in artifact_paths(work, batch)}


def rebuildable(work, protected):
    """Only direct Make products in a fresh export. Never enter kits or temporary workspaces."""
    for path, info in frames.private_files(work, protected, "*"):
        if (path.suffix in {".o", ".obj", ".lib", ".bin", ".elf", ".EFI"} or
                path.name in {"appcheck", "presenter-interactive", "presenter-gtk", "zosimos.img", "test.img",
                              "contention.img", "memory-objects.img", "storage.img", "terminal.img"} or
                re.fullmatch(r"(boot-stalled|display|gpu|grid|limit|pci|pointer|virtio)(-[\w-]+)?\.img", path.name)):
            yield path, info


def finish_storage(work, names, protected, success):
    # An inspection or a later compact must never discard a newly added file.
    products = list(rebuildable(work, protected)) if success else []
    pack_frames(work, names, protected)
    for path, info in products:
        frames.unchanged(path, info)
        path.unlink()


def command(batch):
    return ["make", "-j1", "-k", *BATCHES[batch].split()]


def attempts(folder, batch):
    return sorted((folder/batch).glob("attempt-*"))


def run_batch(folder, batch, files):
    attempt = folder/batch/f"attempt-{len(attempts(folder, batch))+1:04d}"
    attempt.mkdir(parents=True, exist_ok=False)
    work = attempt/"work"
    print(now(), "Starting", attempt, flush=True)
    start = dict(batch=batch, snapshot=digest(folder/"snapshot.json"), command=command(batch), started=now())
    write(attempt/"start.json", start)
    shutil.copytree(folder/"source", work)
    source_check(work, files)
    log = attempt/"make.log"
    suites = {s: (t, cases) for (t, s), cases in plan().items() if t in BATCHES[batch].split()}
    with log.open("xb", buffering=0) as out, timeline.watch(log, suites, label):
        result = subprocess.run(command(batch), cwd=work, stdout=out, stderr=subprocess.STDOUT,
                                env={**os.environ, "PYTHONUNBUFFERED": "1"})
    report = observations(batch, log.read_text(errors="replace"))
    report.update(start, finished=now(), exit_code=result.returncode, log_sha256=digest(log),
                  timeline_sha256=digest(attempt/"events.jsonl"))
    try:
        source_check(work, files)
        if result.returncode == 0:
            report["artifacts"] = artifacts(work, batch)
        # A failed Make may have produced only some of the required artifacts.
        protected = files.keys() | set(report["artifacts"] if "artifacts" in report else artifact_paths(work, batch))
        report["frames"] = list(frames.candidates(work, protected))
    except (ValueError, OSError) as error:
        report["errors"].append(str(error))
    ok = result.returncode == 0 and not report["errors"]
    report["status"] = "verified" if ok else "failed"
    write(attempt/"result.json", report)
    print(now(), batch, report["status"], len(report["cases"]), "observations", report["errors"][:1], flush=True)
    if "frames" in report:
        try:
            finish_storage(work, report["frames"], protected, ok)
        except (OSError, ValueError, zipfile.BadZipFile) as error:
            # A full disk must not cancel the next batch or obscure this one's verdict.
            print(f"Cleanup incomplete in {work}: {error}. Use compact to resume screenshots.",
                  file=sys.stderr, flush=True)


def verify(folder, *, pack=False):
    files = snapshot(folder)
    kits = {}
    total = 0
    failed = []
    for batch in BATCHES:
        history = attempts(folder, batch)
        try:
            require(history, "not started")
            path = history[-1]
            require((path/"result.json").is_file(), "in progress or interrupted")
            record = json.loads((path/"result.json").read_text())
            start = json.loads((path/"start.json").read_text())
            require(all(start[k] == record[k] for k in ("snapshot", "command", "batch", "started")),
                    "inconsistent start record")
            require(record["snapshot"] == digest(folder/"snapshot.json") and record["batch"] == batch and
                    record["command"] == command(batch), "wrong snapshot or batch")
            log = path/"make.log"
            require(digest(log) == record["log_sha256"], "log changed")
            require(digest(path/"events.jsonl") == record["timeline_sha256"], "timeline changed")
            if pack and record["status"] == "failed" and "frames" in record:
                work = path/"work"
                source_check(work, files)
                protected = files.keys() | set(artifact_paths(work, batch)) | record.get("artifacts", {}).keys()
                pack_frames(work, record["frames"], protected)
            require(record["status"] == "verified" and record["exit_code"] == 0 and not record["errors"],
                    f"failed, see {path}")
            check = observations(batch, log.read_text(errors="replace"))
            require(not check["errors"] and all(record[k] == v for k,v in check.items()), "inconsistent results")
            source_check(path/"work", files)
            evidence = artifacts(path/"work", batch)
            require(record["artifacts"] == evidence, "artifact changed")
            names = record["frames"]
            if pack:
                pack_frames(path/"work", names, files.keys() | evidence.keys())
            if batch in PAIRED:
                kits[batch] = {k:v for k,v in evidence.items() if k.endswith((".elf", ".EFI"))}
            total += len(check["cases"])
            print(batch, path.name, len(check["cases"]), "verified")
        except (OSError, ValueError, KeyError, zipfile.BadZipFile) as error:
            print(batch, error)
            failed.append(batch)
    require(not failed, f"incomplete batches: {' '.join(failed)}")
    shared = kits["ordinary"]
    require(len(shared) >= 19 and all(shared.items() <= k.items() for k in kits.values()),
            "inconsistent guest programs or firmware")
    print("Verified", len(" ".join(BATCHES.values()).split()), "targets and", total, "result labels")


def pack_frames(work, names, protected):
    count = frames.compact(work, names, protected)
    if count:
        print("Archived", count, "screenshots in", work/"build"/frames.ARCHIVE, flush=True)


def write_counters(folder):
    """Linux accounting for the whole reporter, including reaped Make jobs in all lanes."""
    counters = {}
    try:
        for line in Path("/proc/self/io").read_text().splitlines():
            key, value = line.split(":")
            if key in ("write_bytes", "cancelled_write_bytes"):
                counters[key] = int(value)
    except (OSError, ValueError):
        pass
    try:
        dev = folder.stat().st_dev
        stat = Path(f"/sys/dev/block/{os.major(dev)}:{os.minor(dev)}/stat")
        counters["device_bytes"] = int(stat.read_text().split()[6]) * 512
    except (OSError, IndexError, ValueError):
        pass  # e.g. a tmpfs or overlay build
    return counters


def report_writes(folder, start, before, batches):
    after = write_counters(folder)
    delta = {k: v-before[k] for k, v in after.items() if k in before and v >= before[k]}
    data = dict(started=start, finished=now(), batches=list(batches), **delta)
    print("Host write counters", json.dumps(data), flush=True)
    try:
        with (folder/f"writes-{time.time_ns()}.json").open("x") as out:
            json.dump(data, out, indent=2)
            out.write("\n")
    except OSError as error:
        print("Could not save write counters:", error, file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("run", "retry", "verify", "compact", "incident"))
    parser.add_argument("folder", type=Path, nargs="?")
    parser.add_argument("--at", help="incident time in ISO 8601 with Z or UTC offset")
    parser.add_argument("--support", action="store_true", help="omit paths and test identifiers")
    parser.add_argument("batches", nargs="*")
    parser.add_argument("--jobs", type=int, choices=range(1, 5), default=1)
    args = parser.parse_args()
    if args.action == "incident":
        require(not args.batches, "choose one report or its parent directory")
        print(json.dumps(timeline.incident(args.folder or ROOT/"docs/outputs", args.at, args.support), indent=2))
        return
    require(args.folder and not args.at and not args.support, "specify a folder, use --at and --support only with incident")
    folder = args.folder.resolve()
    plan()
    if args.action == "retry":
        require(args.batches and set(args.batches) <= BATCHES.keys(), "specify valid batch names")
    else:
        require(not args.batches, "only retry accepts batch names")
    if args.action == "run":
        freeze(folder)
    if args.action in ("run", "retry"):
        files = snapshot(folder)
        selected = args.batches or BATCHES
        def lane(names):
            for name in names:
                if name in selected:
                    run_batch(folder, name, files)
        # One interval across all lanes. Per-lane process deltas would double-count siblings.
        start, before = now(), write_counters(folder)
        try:
            with ThreadPoolExecutor(max_workers=args.jobs) as pool:
                list(pool.map(lane, LANES))
            lane(QUIET)
        finally:
            report_writes(folder, start, before, selected)
    verify(folder, pack=args.action == "compact")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError) as error:
        sys.exit(str(error))
