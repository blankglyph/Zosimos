"""Lose spare capacity between repaints on a disposable, normal paired kit."""
from hashlib import sha256
import struct
import tempfile
import time
from pathlib import Path

from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_activation import check_keyboard, withdraw
from test_boot import memory, symbols, worker_sample
from test_compute import NOTE, SAVED, check_saved, guest, open_pair, prepare, stored
from test_grid import PROMPT, editor_rows
from test_mvp import report_kit
from test_hardware_move import A, profile
from test_layout import ADDRESS, inspect_loan
from test_offline import coordinator, debug, grant_check, machine, wait_coordinator
from test_recovery import Schedule, stop_sibling


def fronts(read, k):
    objects = read(k["kernel::bulk_store"]+8, 12*840)
    return {struct.unpack_from("<6Q", objects, i) for i in range(0, len(objects), 840)
            if struct.unpack_from("<Q", objects, i+16)[0] == 333}


def replace_scene(g, folder, k, read, counts, display_credit, available):
    # The display service is asleep at its staging reply. Wake the
    # waiting compositor with a user fault, leaving its IPC and all
    # ownership records for ordinary kernel teardown and init recovery.
    def pages(table):
        data = memory(g, folder, table, 333*8, physical=True)
        return {v & ADDRESS for v in struct.unpack("<333Q", data)} | {table}

    (owner, ident, _, first, _, table), = fronts(read, k)
    old = pages(table)
    assert len(old) == 334
    scene = owner-688
    debug(folder, ["set architecture i386:x86-64", "set confirm off", "set pagination off", "target remote debug",
                   f"if *(long long*){scene+728} != 7 && *(long long*){scene+728} != 2", "quit 54", "end",
                   f"set {{long long}}{scene+648} = 0", f"set {{long long}}{scene+728} = 2"])
    end = time.monotonic()+1
    while True:
        g.execute("stop")
        try:
            active = fronts(read, k)
            if len(active) == 2 and not any(row[4] for row in active):
                retiring, = [row for row in active if row[1] == ident]
                fresh, = active-{retiring}
                assert retiring[0] != owner and retiring[3:] == (first, 0, table)
                assert fresh[0] == owner and fresh[1] != ident and fresh[3] != first
                new = pages(fresh[-1])
                assert pages(table) == old and len(new) == 334 and new.isdisjoint(old)
                assert counts() == (available-334,)*2 and display_credit() == 0
                print("Live old and replacement fronts", ident, fresh[1], "disjoint, 334 held", flush=True)
                return fresh
        finally:
            g.execute("cont")
        assert time.monotonic() < end, active
        time.sleep(.01)


def pressure(folder, images, args, variation, high=False):
    k = images["kernel"]
    short = "96M" in args
    with machine(folder, variation, args, debug=True, wait=not short) as (g, vm):
        if short:
            withdraw(folder, images, 2)
            g.verify("boot")
        def read(addr, size):
            return memory(g, folder, addr, size)

        def counts():
            return tuple(struct.unpack("<Q", read(k["kernel::"+n], 8))[0]
                         for n in ("free_count", "held_frames"))

        def display_credit():
            records = struct.iter_unpack("<4Q", read(k["kernel::reservations"], 32*32))
            held, = [held for key, _, held, _ in records if key == 5]
            return held

        original = grant_check(g, read, k)
        check_keyboard(g, folder, original[9], 32 if short else 64)
        coord, first = coordinator(read, k)
        assert first == (2 if short else 0)
        left, running, _ = open_pair(g)
        g.key("ctrl", "bracket_right")
        g.verify_pair("draft", 0, left, running)
        # Fault injection only. At the next asynchronous submission the
        # previous read has retired. Fence off exactly the spare capacity.
        # Leave all real reservations, page tables and free entries intact.
        plan = Schedule(images)
        plan.stop("grid", "$rdi == 0x425506", "scene")
        free = f"*(long long*){k['kernel::free_count']}"
        held = f"*(long long*){k['kernel::held_frames']}"
        plan.commands += [f"set $spare = {free} - {held}", "if $spare <= 0", "quit 11", "end",
                          f"set {held} = {free}", 'printf "Spare withheld %ld\\n", $spare']
        # Hold an actual display read across coordinator replacement. The
        # service retains its mapping until it replies after the sleep.
        plan.stop("display", "$rdi == 0x425503")
        plan.stop("display", "$rdi == 4")
        plan.commands += ['printf "Display reply %ld\\n", $rsi',
                          "if $rsi != 0", "shell touch refused", "quit 12", "end",
                          f"if *(long long*)({coord}+728) != 3", "quit 13", "end",
                          f"set {{long long}}({coord}+648) = 0",
                          f"set {{long long}}({coord}+728) = 2"]
        plan.delay(2.5 if high else 1.5)
        with plan.run(folder):
            g.type("a")
            end = time.monotonic()+5
            while not (folder/"delayed").exists():
                assert not (folder/"refused").exists(), "display refused the staging read"
                assert time.monotonic() < end
                time.sleep(.01)
        print((folder/"gdb.log").read_text().split("Spare withheld ")[-1].splitlines()[0],
              "spare frames withheld", flush=True)
        wait_coordinator(g, read, k, first)
        assert display_credit() == 0
        available, reserved = counts()
        assert available == reserved
        assert grant_check(g, read, k) == original
        g.execute("stop")
        try:
            inspect_loan(g, folder, k, original, high, "96M" in args)
        finally:
            g.execute("cont")
        turns = worker_sample(g, read, k)
        left[-6:] = editor_rows("my abase", column=4)
        if high:
            fresh = replace_scene(g, folder, k, read, counts, display_credit, available)
            g.verify_pair("restored", None, left, running, timeout=6)
            assert fronts(read, k) == {fresh}
            assert counts() == (available, reserved) and display_credit() == 334
            g.key("ctrl", "bracket_right")
        g.verify_pair("retained", 0, left, running, timeout=4)
        assert worker_sample(g, read, k) > turns
        assert display_credit() == 334
        g.key("backspace")
        left[-6:] = editor_rows("my base", column=3)
        g.verify_pair("repaint", 0, left, running)
        assert counts() == (available, reserved) and display_credit() == 334
        right = stop_sibling(g, read, k, left, running)
        g.verify_pair("return", 0, left, right)
        g.key("ctrl", "s")
        left = left[:-6] + [SAVED, PROMPT]
        g.verify_pair("saved", 0, left, right)
        assert grant_check(g, read, k) == original
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0


def exercise(size):
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        folder = Path(tmp).resolve()
        before, _, digest = prepare(folder)
        print("Boot SHA-256", digest.hex(), "volume", before["volume"], flush=True)
        report_kit(folder)
        images = {n: symbols(folder, n) for n in ("kernel", "grid", "display", "init", "keyboard", "keyboard32")}
        args = profile(A)
        args[args.index("-m")+1] = size
        high = size == "512M"
        if high:
            # Same amount of low RAM as the small guest, then a hole
            # through 4 GiB and 256 MiB of high RAM.
            args[args.index("-machine")+1] += ",max-ram-below-4g=256M"
        variation = f"pressure-{size}-{'split' if high else 'flat'}"
        print("Starting", variation, flush=True)
        pressure(folder, images, args, variation, high)
        with guest(folder, variation+"-cold") as g:
            g.submit("saved", f"read @{NOTE}", "my base")
        check_saved(before, stored(folder/"volume-0.img"))
        assert sha256((folder/"boot.img").read_bytes()).digest() == digest
        print("PASS", variation, "repaint, replacement, sibling, escape and cold save under pressure", flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    for size in ("512M", "96M", "256M"):
        exercise(size)
