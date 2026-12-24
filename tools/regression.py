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

ROOT = Path(__file__).resolve().parents[1]
BATCHES = {
    "ordinary": "test-boot test-activation test-pressure test-recovery test-compute",
    "grid": "test-grid",
    "kit": "test-system test-offline",
    "platform": "test test-q35 test-pci test-uefi test-storage test-memory-objects",
    "moves": "test-slow-save test-save-recovery test-hardware-move test-hardware-move-matrix test-mvp-paired",
    "app": "test-local-app",
    "lifecycle": "test-lifecycle",
    "video": "test-pointer test-virtio-grid test-terminal-session",
    "display": "test-display",
    "contention": "test-contention",
}
QUIET = ("display", "contention")
LANES = (("ordinary",), ("grid",), ("kit", "platform", "moves"), ("app", "lifecycle", "video"))
PAIRED = ("ordinary", "kit", "moves")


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
    if script in ("test_activation.py", "test_offline.py"):
        return re.sub(r" \[[0-9, ]+\]$", "", result)
    if script == "test_startup_memory.py":
        if re.fullmatch(r"boundary \d+K refused, \d+K starts", result):
            return "boundary"
        return re.sub(r" (free \d+|with storage \[.*\])$", "", result)
    if script == "test_recovery.py":
        return re.sub(r" provider generation \d+$", "", result)
    return result


def observations(batch, text):
    """Match each observation to its script, including nested and repeated Make targets."""
    expected = {s: (t, cases) for (t, s), cases in plan().items() if t in BATCHES[batch].split()}
    commands, records, identities, errors = [], [], {}, []
    script = None
    started = {}
    pressure = []
    for number, line in enumerate(text.splitlines(), 1):
        command = re.fullmatch(r"python3 (?:-u )?tools/((?:test\w*|virtio_grid)\.py.*)", line)
        if command:
            script = command[1].strip()
            if script.startswith("virtio_grid.py --test "):
                script = "virtio_grid.py --test"
            if script in expected:
                commands.append(script)
        if script in ("test_activation.py", "test_recovery.py", "test_pressure.py"):
            if line.startswith("Starting "):
                key = line.removeprefix("Starting ").removeprefix("activation ")
                if (script, key) in started:
                    errors.append(f"duplicate start on line {number}")
                started[script, key] = number
        if script == "test_pressure.py" and line.startswith(("Held front ", "Live old and replacement fronts ")):
            pressure.append(line.split()[0])
        if re.match(r"^(Traceback|AssertionError|FAIL[: ]|make(?:\[\d+\])?: \*\*\*)", line):
            errors.append(f"line {number}: {line}")
        identity = re.fullmatch(r"Boot SHA-256 ([0-9a-f]{64}),? volume (\d+)", line)
        if identity and script in expected:
            identities.setdefault(script, []).append(dict(boot=identity[1], volume=identity[2]))
        if line.startswith("PASS "):
            if script not in expected:
                errors.append(f"unexpected result on line {number}")
                continue
            case = label(script, line[5:])
            entry = dict(target=expected[script][0], script=script, case=case, line=number, observed=line[5:])
            if script in ("test_activation.py", "test_recovery.py", "test_pressure.py"):
                key = case
                if script == "test_pressure.py":
                    key = case.split()[0]
                    if pressure != (["Held", "Live"] if key == "pressure-512M-split" else ["Held"]):
                        errors.append(f"missing or unexpected pressure evidence for {key}")
                    pressure.clear()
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
        baseline = identities.get("test_system.py", [])
        if len(baseline) != 1 or baseline != identities.get("test_offline.py"):
            errors.append("missing or inconsistent baseline and offline boot or volume identity")
    if batch == "ordinary":
        boots = re.findall(r"^(?:Kit boot |Boot SHA-256 |Kit and data \['|Kit )([a-f0-9]{64})", text, re.M)
        if len(boots) != 7 or len(set(boots)) != 1:
            errors.append("missing or inconsistent ordinary boot identity")
    return dict(cases=records, identities=identities, errors=errors)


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
    for name in ("tools/regression.py", "tools/regression_cases.txt"):
        require(digest(ROOT/name) == info["files"][name], f"run with matching {name}")
    return info["files"]


def artifacts(work, batch):
    paths = []
    if batch in PAIRED:
        paths = [work/"build/zosimos-mvp.zip", work/"build/mvp-paired/BOOTX64.EFI"]
        paths.extend(sorted((work/"build/mvp-paired").glob("*.elf")))
    if batch == "ordinary":
        for variant in ("512M-split", "96M-flat", "256M-flat"):
            prefix = f"pressure-{variant}"
            for phase in ("retained", "repaint", "saved"):
                paths.append(work/f"build/display-offline-{prefix}-{phase}.ppm")
            paths.append(work/f"build/display-{prefix}-cold-saved.ppm")
    return {str(p.relative_to(work)): digest(p) for p in paths}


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
    with log.open("xb") as out:
        result = subprocess.run(command(batch), cwd=work, stdout=out, stderr=subprocess.STDOUT,
                                env={**os.environ, "PYTHONUNBUFFERED": "1"})
    report = observations(batch, log.read_text(errors="replace"))
    report.update(start, finished=now(), exit_code=result.returncode, log_sha256=digest(log))
    try:
        source_check(work, files)
        if result.returncode == 0:
            report["artifacts"] = artifacts(work, batch)
    except (ValueError, OSError) as error:
        report["errors"].append(str(error))
    ok = result.returncode == 0 and not report["errors"]
    report["status"] = "verified" if ok else "failed"
    write(attempt/"result.json", report)
    print(now(), batch, report["status"], len(report["cases"]), "observations", report["errors"][:1], flush=True)


def verify(folder):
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
            require(record["status"] == "verified" and record["exit_code"] == 0 and not record["errors"],
                    f"failed, see {path}")
            log = path/"make.log"
            require(digest(log) == record["log_sha256"], "log changed")
            check = observations(batch, log.read_text(errors="replace"))
            require(not check["errors"] and all(record[k] == v for k,v in check.items()), "inconsistent results")
            source_check(path/"work", files)
            evidence = artifacts(path/"work", batch)
            require(record["artifacts"] == evidence, "artifact changed")
            if batch in PAIRED:
                kits[batch] = {k:v for k,v in evidence.items() if k.endswith((".elf", ".EFI"))}
            total += len(check["cases"])
            print(batch, path.name, len(check["cases"]), "verified")
        except (OSError, ValueError, KeyError) as error:
            print(batch, error)
            failed.append(batch)
    require(not failed, f"incomplete batches: {' '.join(failed)}")
    shared = kits["ordinary"]
    require(len(shared) >= 19 and all(shared.items() <= k.items() for k in kits.values()),
            "inconsistent guest programs or firmware")
    print("Verified", len(" ".join(BATCHES.values()).split()), "targets and", total, "result labels")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("run", "retry", "verify"))
    parser.add_argument("folder", type=Path)
    parser.add_argument("batches", nargs="*")
    parser.add_argument("--jobs", type=int, choices=range(1, 5), default=1)
    args = parser.parse_args()
    folder = args.folder.resolve()
    plan()
    if args.action == "retry":
        require(args.batches and set(args.batches) <= BATCHES.keys(), "specify valid batch names")
    else:
        require(not args.batches, "only retry accepts batch names")
    if args.action == "run":
        freeze(folder)
    if args.action != "verify":
        files = snapshot(folder)
        selected = args.batches or BATCHES
        def lane(names):
            for name in names:
                if name in selected:
                    run_batch(folder, name, files)
        with ThreadPoolExecutor(max_workers=args.jobs) as pool:
            list(pool.map(lane, LANES))
        lane(QUIET)
    verify(folder)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError) as error:
        sys.exit(str(error))
