"""Interrupt sealed paired selection on ordinary, disposable Q35 boots."""
from hashlib import sha256
from pathlib import Path
import struct
import subprocess
import tempfile
import time
import zipfile

from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_boot import memory, symbols
from test_mvp import ARCHIVE, extract_kit, report_kit
from test_hardware_move import A, profile
from test_offline import coordinator, debug, grant_check, machine
from test_recovery import Schedule, stats


def boot_plan(images):
    plan = Schedule(images)
    plan.commands += [f"thbreak *{images['kernel']['kernel_main']}", "continue"]
    return plan


def withdraw(folder, images, remaining):
    # A controlled owner policy change while a valid choice is pending.
    # No driver has the ability to set these bits. Only withdraw approvals.
    plan = boot_plan(images)
    plan.stop("init", "$rdi == 28 && $rdx == 8")
    selection = images["init"]["init::selection"]
    mask = images["init"]["init::keyboard_modes"]
    plan.commands += [f"if *(int*){selection+20} != 2 || *(int*){selection+36} != 3 || *(int*){mask} != 3",
                      "quit 45", "end", f"set {{unsigned int}}{mask} = {remaining}"]
    debug(folder, plan.commands)


def check_keyboard(g, folder, grant, count):
    # Observe the immutable grant, actual descriptor ring AND the executable
    # in the granted task. Neither a selector reply nor a label suffices.
    _, task, _, info = grant

    def read(addr, n):
        return memory(g, folder, addr, n, physical=True)

    mode, = struct.unpack("<Q", read(info+4056, 8))
    assert mode == count
    desc, _, _, events = struct.unpack("<4Q", read(info+256, 32))
    ring = list(struct.iter_unpack("<QIHH", read(desc, 4096)))
    assert ring[:count] == [(events+i*8, 8, 2, 0) for i in range(count)]
    assert not any(any(row) for row in ring[count:])
    leaves, = struct.unpack("<Q", memory(g, folder, task+712, 8))
    entries = struct.unpack("<512Q", read(leaves, 4096))
    binaries = {}
    for n, key in ((64, "keyboard"), (32, "keyboard32")):
        text = folder/(key+".text")
        subprocess.run(["objcopy", "-O", "binary", "-j", ".text", folder/key, text], check=True)
        binaries[n] = text.read_bytes()
    expected = binaries[count]
    assert expected and expected != binaries[96-count]
    for i in range(0, len(expected), 4096):
        page = entries[i//4096]
        assert page & ((1 << 63) | 7) == 5
        block = expected[i:i+4096]
        assert read(page & 0x000ffffffffff000, len(block)) == block
    print("Verified keyboard text", sha256(expected).hexdigest(), "descriptors", count, flush=True)


def check_hold(plan, k, keyboard, disk):
    h = k["kernel::paired_hold"]
    plan.commands += [f"if *(long long*){h} != {keyboard} || *(long long*){h+8} != {disk}",
                      "quit 52", "end"]


def polling(folder, images):
    # Leave the unreserved child's 16 stack and two startup pages free.
    # Its polling mode must now fit entirely inside the disk hold.
    k = images["kernel"]
    plan = boot_plan(images)
    plan.stop("init", "$rdi == 28 && $rdx == 5 && $rcx == 0")
    check_hold(plan, k, 11, 11)
    free = f"*(long long*){k['kernel::free_count']}"
    held = f"*(long long*){k['kernel::held_frames']}"
    plan.commands += [f"set $spare = {free} - {held} - 18", "if $spare <= 0", "quit 53", "end",
                      f"set {held} += $spare"]
    plan.stop("init", "1")
    check_hold(plan, k, 11, 0)
    plan.commands += [f"set {held} -= $spare"]
    debug(folder, plan.commands)


def lose_selection(plan):
    # Let the real coordinator fault and exit while init is asleep. Resume
    # at the exact interrupted syscall. Do not inject an exit result.
    plan.commands += ["if *(long long*)($co+728) != 3 && *(long long*)($co+728) != 2", "quit 23", "end",
                      "set {long long}($co+648) = 0", "set {long long}($co+728) = 2"]
    plan.delay(.05)
    plan.stop("init", "*(long long*)($co+728) == 8")


def exhaust(folder, images):
    # Three replies, each followed by loss after the last user-space
    # check. A fourth coordinator must not be started to finish this grant.
    k = images["kernel"]
    plan = boot_plan(images)
    for _ in range(3):
        plan.stop("hwcoord", "$rdi == 4 && $rsi == 0")
        plan.commands += [f"set $co = {k['kernel::tasks']} + 3424 * *(long long*){k['kernel::current']}"]
        plan.stop("init", "$rdi == 28 && $rdx == 9 && $rcx == 0")
        check_hold(plan, k, 11, 0)
        lose_selection(plan)
    debug(folder, plan.commands)


def interrupt(folder, images, slot, after):
    k = images["kernel"]
    plan = boot_plan(images)
    plan.stop("hwcoord", "$rdi == 4 && $rsi == 0")
    plan.commands += [f"set $co = {k['kernel::tasks']} + 3424 * *(long long*){k['kernel::current']}"]
    if after:
        plan.stop("init", f"$rdi == 28 && $rdx == {slot} && $rcx == 0")
    else:
        if slot != 8:
            plan.stop("init", f"$rdi == 28 && $rdx == {8 if slot == 5 else 5} && $rcx == 0")
        h = images["init"]["init::coord_control"]
        plan.stop("init", f"$rdi == 17 && $rsi == 1 && $rdx == 0 && *(long long*)0x401feed0 == *(long long*){h}")
    holds = {8: (0, 0), 5: (11, 11), 9: (11, 0)}[slot]
    check_hold(plan, k, *holds)
    prior = {8: (), 5: (4,), 9: (4, 0)}[slot]
    for index in prior:
        dev = k["kernel::devices"]+index*120
        for offset in (0, 8, 16):
            plan.commands.append(f"set $saved{index}_{offset} = *(long long*){dev+offset}")
    lose_selection(plan)
    # A second actual selection must precede the next direct grant.
    plan.stop("hwcoord", "$rdi == 4 && $rsi == 0")
    plan.stop("init", f"$rdi == 28 && $rdx == {slot} && $rcx == 0")
    check_hold(plan, k, *holds)
    for index in prior:
        dev = k["kernel::devices"]+index*120
        for offset in (0, 8, 16):
            plan.commands += [f"if *(long long*){dev+offset} != $saved{index}_{offset}", "quit 25", "end"]
    debug(folder, plan.commands)


def exercise(folder, images, name, slot):
    stages = []
    args = profile(A)
    args[args.index("-m")+1] = "96M"
    if name == "bridge":
        args = [a.replace("addr=09.0", "bus=p1,addr=00.0") for a in args]
        args[:0] = ["-device", "pcie-root-port,id=p1,chassis=1,slot=3,addr=03.0"]
    k = images["kernel"]
    with machine(folder, f"activation-{name}-{slot}", args, debug=True, wait=False, stages=stages) as (g, vm):
        if name == "bridge":
            g.execute("cont")
        elif name == "exhaust":
            exhaust(folder, images)
        elif name == "polling":
            polling(folder, images)
        elif name == "withdraw":
            withdraw(folder, images, 0)
        else:
            interrupt(folder, images, slot, name == "after")

        def read(a, n):
            return memory(g, folder, a, n)

        if name in ("withdraw", "exhaust"):
            end = time.monotonic()+8
            while 0xc8 not in stages and time.monotonic() < end:
                time.sleep(.05)
            extra = [0xc4] if name == "exhaust" else []
            assert stages == [0xb0, 0xb3, 0xb6, *extra, 0xc8], stages
            if extra:
                records = struct.iter_unpack("<4Q", read(k["kernel::reservations"], 32*32))
                assert all(key != 17 for key, *_ in records)
            claim = read(k["kernel::pci_claim"], 304)
            assert struct.unpack_from("<QB", claim, 16+24*9) == (0, 0)
            assert struct.unpack_from("<QB", claim, 16+24*8) == (0, 1)
            assert struct.unpack_from("<Q", claim, 16+24*5)[0]
        else:
            g.verify("boot")
            g.submit("alive", "echo live", "live")
            assert stages == [0xb0, 0xb3, 0xb6, 0xba, 0xbd], stages
            grants = grant_check(g, read, k, bridge=name == "bridge")
            check_keyboard(g, folder, grants[9], 64)
            disk = grants[5][3]
            vectors, = struct.unpack("<Q", memory(g, folder, disk+4088, 8, physical=True))
            irq, = struct.unpack("<I", read(k["kernel::devices"]+92, 4))
            assert vectors == int(name != "polling") == bool(irq)
            assert stats(g)[0] > 0
            if slot:
                assert coordinator(read, k)[1] == 2
        assert read(k["kernel::paired_hold"], 32) == bytes(32)
        assert stats(g)[1:] == (0, 0)
        print("PASS", name, slot, stages, flush=True)


def main():
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        folder = Path(tmp).resolve()
        with zipfile.ZipFile(ARCHIVE) as kit:
            extract_kit(kit, folder)
        images = {n: symbols(folder, n) for n in ("kernel", "init", "hwcoord", "keyboard", "keyboard32")}

        def hashes():
            return [sha256((folder/name).read_bytes()).hexdigest() for name in ("boot.img", "volume-0.img")]

        before = hashes()
        print("Kit and data", before)
        report_kit(folder)
        for case, slot in (("before", 8), ("before", 5), ("before", 9), ("after", 9),
                           ("withdraw", 0), ("exhaust", 0), ("polling", 0), ("bridge", 0)):
            print("Starting activation", case, slot, flush=True)
            exercise(folder, images, case, slot)
            assert hashes() == before


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    main()
