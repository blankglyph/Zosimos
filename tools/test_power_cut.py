"""Cut the power at every point of a real save, then reopen what is left.

QEMU logs each write and flush of an ordinary desktop save beside a running
application. Between two flushes a drive may have kept any of the writes, in
any order and torn at a sector. Every such disk must open with one complete
revision. A sample of them is also booted and used.
"""
from itertools import chain, combinations
from pathlib import Path
import struct
import sys
import tempfile

from fixture_io import copy_image, scratch, write_image
from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from regression_timeline import phase as report_phase
from test_compute import (NOTE, STOPPED, check_saved, inventory, open_pair, prepare, save_beside_worker, settle, stored)
from test_grid import PROMPT
from test_hardware_move import A, profile
from test_offline import machine
from volume import Volume

SECTOR = 512
FAILED = ("storage I/O error", "Check the volume before retrying.")
OFFLINE = ("provider unavailable", "Check available volumes with storage.")
MAGIC, FLUSH, FUA, DISCARD = 0x6a736677736872, 1, 2, 4


def logged(args):
    i = args.index("if=none,format=raw,id=data0,file=volume-0.img")
    args[i] = ("if=none,id=data0,driver=blklogwrites,file.driver=file,file.filename=volume-0.img,"
               "log.driver=file,log.filename=writes.log")
    return args


def epochs(path):
    """Group the writes by the flush that makes them durable."""
    raw = path.read_bytes()
    magic, version, count, size = struct.unpack_from("<QQQI", raw)
    assert (magic, version, size) == (MAGIC, 1, SECTOR), (hex(magic), version, size)
    at, groups = size, [[]]
    for _ in range(count):
        sector, sectors, flags, _ = struct.unpack_from("<4Q", raw, at)
        at += size
        assert flags in (0, FLUSH), flags
        if flags & FLUSH:
            assert not sectors
            groups.append([])
            continue
        groups[-1].append((sector*SECTOR, raw[at:at+sectors*SECTOR]))
        at += sectors*SECTOR
    return groups


def survivors(writes):
    """What the drive may have kept of the writes since the last flush."""
    n = len(writes)
    if n <= 6:
        kept = chain.from_iterable(combinations(range(n), k) for k in range(n+1))
    else:
        some = [tuple(range(k)) for k in range(n+1)] + [tuple(range(k, n)) for k in range(n)]
        kept = dict.fromkeys(some + [(k,) for k in range(n)] + [tuple(j for j in range(n) if j != k) for k in range(n)])
    for keep in kept:
        yield f"kept {keep} of {n}", [writes[k] for k in keep]
    for k, (offset, data) in enumerate(writes):
        for label, cut in (("start", slice(0, len(data)//2//SECTOR*SECTOR)), ("end", slice(len(data)//2//SECTOR*SECTOR, None)),
                           ("first sector", slice(0, SECTOR)), ("last sector", slice(len(data)-SECTOR, None))):
            torn = (offset+cut.indices(len(data))[0], data[cut])
            for others in (writes[:k]+writes[k+1:], writes[:k], []):
                yield f"write {k} torn to its {label} beside {len(others)}", [*others, torn]


def apply(path, writes):
    with path.open("r+b") as f:
        for offset, data in writes:
            f.seek(offset)
            f.write(data)


def record(folder, before):
    report_phase("power cut record")
    copy_image(folder/"volume-0.img", folder/"start.img")
    (folder/"writes.log").touch()
    with machine(folder, "cut-record", logged(profile(A))) as (g, vm):
        left, running, done = open_pair(g)
        g.key("ctrl", "bracket_right")
        settle(g, "return", 0, left, running, done)
        left = save_beside_worker(g, left, running, done)
        g.key("ctrl", "bracket_right")
        settle(g, "refocus", 1, left, running, done)
        g.key("ctrl", "c")
        settle(g, "cancel", 1, left, running[:-1]+[STOPPED, PROMPT], done)
        g.type("shutdown\n")
        assert vm.wait(timeout=20) == 0
    check_saved(before, stored(folder/"volume-0.img"))


def revision(path, before):
    """Accept only the complete old or complete new state."""
    after = stored(path)
    for key in ("volume", "object", "paths", "others", "registrations"):
        assert after[key] == before[key], key
    old = (before["text"], before["revision"], before["generation"])
    new = (b"my base", before["revision"]+1, before["generation"]+1)
    found = after["text"], after["revision"], after["generation"]
    assert found in (old, new), found
    return found == new


def reopen(folder, name, saved, package):
    """The guest must agree with the host reader and keep working."""
    report_phase("power cut "+name)
    text, number = ("my base", 2) if saved else ("base", 1)
    with machine(folder, "cut-"+name, profile(A)) as (g, vm):
        g.submit("read", f"read @{NOTE}", text)
        g.submit("apps", "apps", *inventory(package, 1, "compute"))
        g.submit("write", f"write @{NOTE} after", f"saved revision {number+1} (durable)")
        g.type("shutdown\n")
        assert vm.wait(timeout=20) == 0
    assert stored(folder/"volume-0.img")["text"] == b"after"
    print("PASS power cut", name, "new" if saved else "old", flush=True)


def failing_from(folder, step, writes):
    """A drive that vanishes at one write or flush of the save. writes counts those before each flush."""
    events = [event for n in writes for event in ["write_aio"]*n+["flush_to_disk"]]
    rules = [f'[set-state]\nstate = "{n+1}"\nevent = "{event}"\nnew_state = "{n+2}"\n' for n, event in enumerate(events[:step+1])]
    # Reads work until the chosen step itself. After it nothing does.
    rules += [f'[inject-error]\nstate = "{state}"\nevent = "{event}"\nerrno = "5"\nonce = "off"\nimmediately = "on"\n'
              for state, event in ((step+1, events[step]), *((step+2, e) for e in ("read_aio", "write_aio", "flush_to_disk")))]
    (folder/"gone.conf").write_text("\n".join(rules))
    return events[step]


def lost_drive(folder, step, writes, before):
    """The drive disappears during a save. Work elsewhere continues and the disk holds one whole revision."""
    event = failing_from(folder, step, writes)
    report_phase(f"power cut lost-{step}")
    args = profile(A)
    i = args.index("if=none,format=raw,id=data0,file=volume-0.img")
    args[i] = "if=none,format=raw,id=data0,file=blkdebug:gone.conf:volume-0.img"
    # The first write carries the text, so its loss is a plain failure. The rest
    # commits the save. Its loss is never reported as a failure or as a success.
    answer, later, power = ((FAILED, FAILED, "Flush failed. Check storage and retry.") if step == 0 else
                            (("save uncertain, reopen before retry",), OFFLINE, "Storage unavailable. Check and retry."))
    with machine(folder, f"cut-lost-{step}", args) as (g, vm):
        g.submit("lost", f'write @{NOTE} "my base"', *answer)
        g.submit("temporary", "write @temporary/kept safe", "saved revision 1 (volatile)")
        g.submit("read", f"read @{NOTE}", *later)
        g.submit("power", "shutdown", "Checking jobs and flushing storage...", power)
    saved = revision(folder/"volume-0.img", before)
    print("PASS power cut", f"lost-{step} at {event.split('_')[0]},", "new" if saved else "old", flush=True)
    return saved


def main():
    from test_compute import PACKAGE
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        folder = Path(tmp).resolve()/"base"
        folder.mkdir()
        before, _, _ = prepare(folder)
        record(folder, before)
        groups = epochs(folder/"writes.log")
        changed = [i for i, group in enumerate(groups) if group]
        print("Writes between flushes", [[(o//4096, len(d)//4096) for o, d in g] for g in groups], flush=True)
        assert len(changed) == 2 and changed[1] < len(groups)-1, "expected contents, a flush, the commitment and a flush"
        disk, start = folder/"volume-0.img", (folder/"start.img").read_bytes()
        checked, seen, samples = 0, set(), []
        report_phase("power cut states")
        # Only the host enumerator uses scratch. All guest reopens use the original disk.
        with scratch(folder, len(start)) as sample:
            for step, at in enumerate(changed):
                for label, kept in survivors(groups[at]):
                    durable = [w for g in groups[:at] for w in g]
                    sample.write_bytes(start)
                    apply(sample, durable+kept)
                    try:
                        saved = revision(sample, before)
                    except Exception as error:
                        raise AssertionError(f"power cut in step {step}, {label}: {error}") from error
                    assert not saved or step == 1, "published before its contents were durable"
                    checked += 1
                    kind = (step, saved, "torn" in label)
                    if kind not in seen:
                        seen.add(kind)
                        samples.append((f"{step}-{'new' if saved else 'old'}{'-torn' if 'torn' in label else ''}", durable+kept, saved))
        assert {(0, False), (1, False), (1, True)} <= {k[:2] for k in seen}, seen
        write_image(disk, start)
        apply(disk, [w for g in groups for w in g])
        assert revision(disk, before), "an acknowledged save is missing"
        print("PASS power cut states", checked, flush=True)
        for name, writes, saved in samples:
            write_image(disk, start)
            apply(disk, writes)
            reopen(folder, name, saved, PACKAGE.read_bytes())
        writes = [len(group) for group in groups[:changed[1]+1]]
        steps = range(sum(writes)+len(writes))
        if "--every-step" not in sys.argv:
            steps = (0, *steps[writes[0]-1:])  # The other content writes fail the same way.
        for step in steps:
            write_image(disk, start)
            saved = lost_drive(folder, step, writes, before)
            # The same disk works again once it returns.
            reopen(folder, f"lost-{step}-returned", saved, PACKAGE.read_bytes())


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the power cut tests with Python assertions enabled")
    main()
