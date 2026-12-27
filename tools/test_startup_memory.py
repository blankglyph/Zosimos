"""Boot the ordinary paired kit with too little, just enough and normal memory.

A shortage must refuse startup before the display is attached and name
memory. Every admitted guest must reach a prompt that accepts input. No
debugger or fault is used. Media are disposable.
"""
from contextlib import contextmanager, redirect_stderr
from hashlib import sha256
from io import StringIO
from pathlib import Path
import struct
import sys
import tempfile
import time

from regression_timeline import phase as report_phase
from fixture_io import copy_image
from bundle import BUILD
from mvp_vm import FAILURES, FUNCTIONAL, INTERACTIVE, select_profile
import test_boot
from test_boot import SUBJECT, memory, refused, symbols, tasks
from test_compute import NOTE, SAVED, check_saved, open_pair, prepare, stored
from test_grid import PROMPT
from test_mvp import report_kit, workflow
from test_offline import data_media, grant_check
from test_recovery import stop_sibling
from volume import Volume

REFUSED = [0xb0, 0xb3, 0xb6, 0xce]
PROMPTED = [0xb0, 0xb3, 0xb6, 0xba, 0xbd]
SHORT = [f"{n}M" for n in range(80, 88)]
JOURNEYS = ("88M", "96M", "256M", "2G")
LIMITS = ("absent", "twins")
# Every code that ends startup. B3, B6 and BA only mark progress.
FINAL = {*FAILURES, INTERACTIVE}


@contextmanager
def boot(folder, size, *, cold=False, media=None, case="ram"):
    notices, stages = [], []
    label = case+"-"+size+("-cold" if cold else "")
    with test_boot.machine(folder, label, None, notices, stages, ram=size, media=media) as (g, vm, _):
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
        assert not any(read(k["kernel::devices"]+4*120, 104))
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
    input_priority(folder, k, high)
    print(f"PASS boundary {low}K refused, {high}K starts", flush=True)


def input_priority(folder, k, minimum):
    """Find the small interval with a primary pointer but no spare-key hold."""
    from test_system import point_at

    def observe(size):
        with boot(folder, f"{size}K") as (g, _, notices, stages):
            assert stages == PROMPTED and not notices
            g.verify("boot")
            g.submit("saved", f"read @{NOTE}", "base")
            def read(addr, n):
                return memory(g, folder, addr, n)

            pointing = read(k["kernel::devices"]+120*5+88, 1)[0]
            standby, = struct.unpack("<Q", read(k["kernel::key_hold"], 8))
            free, held = spare(read, k)
            assert not any(read(k["kernel::devices"]+120*6, 240))
            if pointing:
                point_at(g, "pointer", 300, 505)
            print(f"{size}K pointer {pointing}, keyboard reserve {standby}, free {free-held}", flush=True)
            return bool(pointing), bool(standby), free-held

    low, high = minimum, 88*1024
    assert observe(high)[:2] == (True, True)
    while high-low > 8:
        mid = (low+high)//16*8
        pointing, protected, left = observe(mid)
        if not pointing:
            low = mid
        elif protected:
            high = mid
        else:
            assert 0 <= left < 11
            return
    raise AssertionError("no usable pointer before the keyboard hold")


def limit(folder, k, case):
    """At the first size that starts, name the disk problem that can be known there.

    Nothing is left there to try the disk service. More memory cannot supply
    a missing disk. Two attached drives must each be asked, so until both
    fit the shortage is the answer. By 88 MiB the match itself is reported.
    """
    absent = case == "absent"
    before = (folder/"volume-0.img").read_bytes()

    def attempt(size):
        with boot(folder, f"{size}K", media=lambda args: data_media(args, folder, case)) as (g, vm, notices, stages):
            reason = stages[3] if len(stages) > 3 else 0
            assert reason in ((0xc9,) if absent else (0xcd, 0xca)), (case, size, [hex(s) for s in stages])
            assert stages in ([*REFUSED[:3], reason, 0xce], [*PROMPTED[:3], reason, 0xba, 0xbd]), \
                (case, size, [hex(s) for s in stages])
            if stages[-1] == 0xce:
                return 0, 0
            assert not notices, notices
            g.verify("boot")
            g.submit("offline", f"read @{NOTE}", "provider unavailable", "Check available volumes with storage.")
            free, held = spare(lambda a, n: memory(g, folder, a, n), k)
            return reason, free-held

    def first(low, high, wanted):
        # The known result at high is part of the claim, not an assumption.
        found, spares = attempt(high)
        assert wanted(found), (case, high, hex(found))
        while high-low > 8:
            size = (low+high)//16*8
            reason, left = attempt(size)
            if wanted(reason): high, spares = size, left
            else: low = size
        return low, high, spares

    low, high, spares = first(85*1024, 88*1024, bool)
    print(case, f"{low}K refused, {high}K starts, unreserved frames", spares, flush=True)
    if not absent:
        short, both, spares = first(low, 88*1024, lambda reason: reason == 0xca)
        print(case, f"{short}K cannot ask both, {both}K names the match, unreserved frames", spares, flush=True)
    assert all((folder/name).read_bytes() == before for name in
               ("volume-0.img", *(() if absent else ("copy.img",))))
    print("PASS limit", case, flush=True)


def application(folder, before):
    # Reaching the prompt and installing a package can both succeed even
    # when the installed app no longer fits beside the second terminal.
    disk = folder/"volume-0.img"
    path = "projects/demo/note"
    with boot(folder, "88M", case="application") as (g, vm, notices, stages):
        assert stages == PROMPTED and not notices, (stages, notices)
        assert g.execute("query-memory-size-summary")["base-memory"] == 88 << 20
        g.verify("boot")
        expected = workflow(g)
        assert expected == b"first second"
        assert vm.wait(timeout=15) == 0

    def saved_object():
        volume = Volume(disk)
        volume.verify()
        assert volume.identity == before["volume"]
        oid = volume.paths[path]
        assert volume.entries[oid][7] == 2 and volume.read(path) == b"first second"
        return oid

    saved = saved_object()
    with boot(folder, "88M", cold=True, case="application") as (g, vm, notices, stages):
        assert stages == PROMPTED and not notices, (stages, notices)
        g.verify("boot")
        g.submit("read", "read @projects/demo/note", "first second")
        g.submit("run", "greet", "Hello from a local application!")
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    assert saved_object() == saved
    print("PASS installed app, cancellation and cold launch at 88M", flush=True)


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
        copy_image(disk, folder/"pristine.img")
        original = sha256(disk.read_bytes()).digest()
        print("Boot SHA-256", digest.hex(), "volume", before["volume"], flush=True)
        report_kit(folder)
        k = symbols(folder, "kernel")
        for name in names:
            if name == "64M":
                report_phase("refused "+name)
                tiny(folder, k)
            elif name == "boundary":
                report_phase(name)
                boundary(folder, k)
            elif name in LIMITS:
                report_phase("limit "+name)
                limit(folder, k, name)
            elif name in SHORT:
                report_phase("refused "+name)
                refuse(folder, k, name)
            else:
                if name == "application":
                    report_phase("installed app at 88M")
                    application(folder, before)
                else:
                    report_phase("journey "+name)
                    journey(folder, k, before, name)
                restored = folder/"restore.img"
                copy_image(folder/"pristine.img", restored)
                restored.replace(disk)
            assert sha256(disk.read_bytes()).digest() == original, name
            assert sha256((folder/"boot.img").read_bytes()).digest() == digest


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    main(sys.argv[1:] or ["64M", *SHORT, "boundary", *LIMITS, "application", *JOURNEYS])
