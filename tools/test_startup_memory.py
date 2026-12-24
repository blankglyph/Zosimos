"""Boot the ordinary paired kit with too little, just enough and normal memory.

A shortage must refuse startup before the display is attached and name
memory. Every admitted guest must reach a prompt that accepts input. No
debugger or fault is used. Media are disposable.
"""
from contextlib import contextmanager, redirect_stderr
from hashlib import sha256
from io import StringIO
from pathlib import Path
import shutil
import struct
import sys
import tempfile
import time

from bundle import BUILD
from mvp_vm import FAILURES, FUNCTIONAL, INTERACTIVE, select_profile
import test_boot
from test_boot import SUBJECT, memory, refused, symbols, tasks
from test_compute import NOTE, SAVED, check_saved, open_pair, prepare, stored
from test_grid import PROMPT
from test_offline import grant_check
from test_recovery import stop_sibling

REFUSED = [0xb0, 0xb3, 0xb6, 0xce]
PROMPTED = [0xb0, 0xb3, 0xb6, 0xba, 0xbd]
SHORT = [f"{n}M" for n in range(80, 88)]
JOURNEYS = ("88M", "96M", "256M", "2G")
# Every code that ends startup. B3, B6 and BA only mark progress.
FINAL = {*FAILURES, INTERACTIVE}


@contextmanager
def boot(folder, size, *, cold=False):
    notices, stages = [], []
    label = "ram-"+size+("-cold" if cold else "")
    with test_boot.machine(folder, label, None, notices, stages, ram=size) as (g, vm, _):
        end = time.monotonic()+20
        while not FINAL & set(stages) and vm.poll() is None and time.monotonic() < end:
            time.sleep(.02)
        # Admission followed by silence is a failure too.
        assert FINAL & set(stages), (size, [hex(s) for s in stages])
        time.sleep(.3)
        yield g, vm, notices, stages


def spare(read, k):
    return [struct.unpack("<Q", read(k["kernel::"+n], 8))[0] for n in ("free_count", "held_frames")]


def refuse(folder, k, size):
    with boot(folder, size) as (g, vm, notices, stages):
        assert stages == REFUSED, (size, [hex(s) for s in stages])
        assert len(notices) == 1 and "(CE)" in notices[0] and SUBJECT["CE"] in notices[0], notices
        assert not any(SUBJECT[c] in notices[0] for c in ("B7", "B8", "B9")), notices

        def read(address, count, *, physical=False):
            return memory(g, folder, address, count, physical=physical)

        refused(g, read, k, "CE", "ram-"+size)
        print("PASS refused", size, "free", spare(read, k)[0], flush=True)


def tiny(folder, k):
    # Too little even for the disk service. Both notices must name memory.
    log = StringIO()
    with redirect_stderr(log), boot(folder, "64M") as (g, vm, notices, stages):
        assert stages == [*REFUSED[:3], 0xcd, 0xce], [hex(s) for s in stages]
        g.execute("stop")
        read = lambda address, count: memory(g, folder, address, count)
        live = sorted(label for label, _ in tasks(read, k))
        assert "init" in live and not {"display", "keyboard", "persistent"} & set(live), live
        assert not any(read(k["kernel::devices"]+4*104, 104))
    text = log.getvalue()
    assert len(notices) == 1 and SUBJECT["CE"] in notices[0], notices
    assert "(CD). There was not enough free memory" in text and "controller" not in text, text
    print("PASS refused 64M with storage", live, flush=True)


def prompts(folder, k, size):
    """Return whether this size starts. Refuse every outcome in between."""
    with boot(folder, size) as (g, vm, notices, stages):
        assert stages in (REFUSED, PROMPTED), (size, [hex(s) for s in stages])
        if stages == REFUSED:
            return False
        assert not notices, notices
        g.verify("boot")
        g.submit("saved", f"read @{NOTE}", "base")
        free, held = spare(lambda a, n: memory(g, folder, a, n), k)
        print(size, "prompt accepted input, unreserved frames", free-held, flush=True)
        return True


def boundary(folder, k):
    # Close in on the first size that starts. Partial failures used to hide
    # between two sizes that each looked consistent on their own.
    low, high = 87*1024, 88*1024
    while high-low > 8:
        mid = (low+high)//16*8
        if prompts(folder, k, f"{mid}K"):
            high = mid
        else:
            low = mid
    print(f"PASS boundary {low}K refused, {high}K starts", flush=True)


def journey(folder, k, before, size):
    # Draft beside a live worker, escape and stop it, save, then reopen cold.
    with boot(folder, size) as (g, vm, notices, stages):
        def read(address, count):
            return memory(g, folder, address, count)

        assert stages == PROMPTED and not notices, (size, [hex(s) for s in stages], notices)
        g.verify("boot")
        grant_check(g, read, k)
        left, running, _ = open_pair(g)
        g.key("ctrl", "bracket_right")
        g.verify_pair("back", 0, left, running)
        right = stop_sibling(g, read, k, left, running)
        g.verify_pair("escaped", 0, left, right)
        g.key("ctrl", "s")
        left = left[:-6]+[SAVED, PROMPT]
        g.verify_pair("saved", 0, left, right)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    check_saved(before, stored(folder/"volume-0.img"))
    with boot(folder, size, cold=True) as (g, vm, notices, stages):
        assert stages == PROMPTED, stages
        g.verify("boot")
        g.submit("cold", f"read @{NOTE}", "my base")
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    print("PASS journey", size, flush=True)


def main(names):
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        folder = Path(tmp).resolve()
        before, _, digest = prepare(folder)
        disk = folder/"volume-0.img"
        shutil.copyfile(disk, folder/"pristine.img")
        original = sha256(disk.read_bytes()).digest()
        print("Boot SHA-256", digest.hex(), "volume", before["volume"], flush=True)
        k = symbols(folder, "kernel")
        for name in names:
            if name == "64M":
                tiny(folder, k)
            elif name == "boundary":
                boundary(folder, k)
            elif name in SHORT:
                refuse(folder, k, name)
            else:
                journey(folder, k, before, name)
                shutil.copyfile(folder/"pristine.img", disk)
            assert sha256(disk.read_bytes()).digest() == original, name
            assert sha256((folder/"boot.img").read_bytes()).digest() == digest


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    main(sys.argv[1:] or ["64M", *SHORT, "boundary", *JOURNEYS])
