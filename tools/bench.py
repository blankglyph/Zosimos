"""Time verified Q35 commands or profile the same work in a separate TCG run."""
import argparse
from bisect import bisect_right
from collections import Counter
from pathlib import Path
from statistics import median
import subprocess
import tempfile
import time

from storage import APPS, GRID_APPS, GRID_DEVICES, prepare, provision
from test import BUILD, boot
from test_display import configure_q35, monitor
from test_grid import Grid, PROMPT
from volume import Volume, append, check


def profile(counters, run, workload):
    # Each user program has the same virtual base. Attribute only kernel text
    # to individual symbols and aggregate all user programs in the last bin.
    lines = subprocess.check_output(["nm", "-n", "--defined-only", BUILD / "kernel.elf"], text=True)
    symbols = {}
    for row in lines.splitlines():
        addr, kind, name = row.split(maxsplit=2)
        if kind in ("t", "T"):
            symbols[int(addr, 16)] = name
    addresses = sorted(symbols)
    base = addresses[0]

    def snapshot():
        return memoryview(counters.read_bytes()).cast("Q")

    before = snapshot()
    check(base == 0x04000000 and addresses[-1] < base + len(before)-1, "unexpected kernel text range")
    for line, output in workload:
        run(line, output)
        after = snapshot()
        counts = Counter()
        for i, (a, b) in enumerate(zip(before, after)):
            if b != a:
                name = "userspace"
                if i != len(after)-1:
                    name = symbols[addresses[bisect_right(addresses, base+i)-1]]
                counts[name] += b-a
        total = sum(counts.values())
        check(total > 0, "no TCG counts")
        top = "  ".join(f"{k} {v/total:.1%}" for k, v in counts.most_common(6))
        print(f"{line:16} {total:12,d} estimated instructions  {top}", flush=True)
        before = after


def cpu_clock(pid):
    # Grid verification includes host sleeps and QMP screenshots. Also report
    # Linux thread CPU time for the one vCPU running Zosimos, when available.
    for path in Path(f"/proc/{pid}/task").glob("*/comm"):
        try:
            if path.read_text().strip() == "CPU 0/TCG":
                stats = path.with_name("schedstat")
                if int(stats.read_text().split()[0]) > 0:
                    return lambda: int(stats.read_text().split()[0])
        except (FileNotFoundError, PermissionError):
            continue  # Thread exited, or this host restricts thread statistics.


def commands(i):
    return [(f"echo ok{i}", [f"ok{i}"]),
            (f"write n yes{i}", [f"saved revision {i+1} (durable)"]),
            ("read n", [f"yes{i}"]), (f"copy src d{i}", [])]


def bench(graphical, instrument):
    configure_q35(serial="none" if graphical else "stdio")
    name = "bench-grid" if graphical else "bench-serial"
    print(f"{name} (Q35, Virtio)", flush=True)
    data = bytes(range(256))*1024 + b"!"
    rounds = 2 if instrument else 8
    samples = {}
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, monitor() as (flags, execute):
        folder = Path(tmp)
        state = provision(folder, ["virtio"])
        disk = folder / "volume-0.img"
        append(Volume(disk), "home/src", data)
        image = folder / "boot.img"
        devices = prepare(folder, state, image, GRID_APPS if graphical else APPS)
        if graphical:
            devices += GRID_DEVICES + flags
        if instrument:
            counters = folder / "counts"
            devices += ["-plugin", f"{BUILD}/blocks.so,out={counters}"]
        with boot(name, image, devices) as session:
            if graphical:
                grid = Grid(execute, name)

                def run(line, output):
                    grid.lines[-1] += line
                    grid.lines = (grid.lines + output + [PROMPT])[-8:]
                    grid.burst(line + "\n")
                    grid.verify("command")
            else:
                session.prompt()

                def run(line, output):
                    session.command(line, "".join(x+"\r\n" for x in output))

            for line, output in commands(0):
                run(line, output)  # Warm up all four paths and fill the grid.
            if instrument:
                profile(counters, run, commands(1))
            else:
                cpu = cpu_clock(session.process.pid)
                for i in range(1, rounds):
                    for line, output in commands(i):
                        op = line.split()[0]
                        if cpu:
                            start_cpu = cpu()
                        start = time.perf_counter_ns()
                        run(line, output)
                        wall = time.perf_counter_ns() - start
                        if cpu:
                            samples.setdefault("cpu-"+op, []).append((cpu()-start_cpu)/1e6)
                        samples.setdefault("wall-"+op, []).append(wall/1e6)

        volume = Volume(disk)
        volume.verify()
        check(volume.read("home/n") == f"yes{rounds-1}".encode(), "wrong final save")
        for i in range(rounds):
            check(volume.read(f"home/d{i}") == data, "copy mismatch")
    if samples:
        print(f"{name}    median ms   samples (ms)")
        for op, values in samples.items():
            print(f"{op:12} {median(values):8.3f}   " + " ".join(f"{x:.3f}" for x in values))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", action="store_true", help="count translated blocks instead of timing")
    args = parser.parse_args()
    for grid in (False, True):
        bench(grid, args.profile)
