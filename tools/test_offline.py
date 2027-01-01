"""Run the sealed paired binaries. Only disposable images and local debugger faults."""
from contextlib import contextmanager
from hashlib import sha256
from io import BytesIO
import os
from pathlib import Path
import struct
import subprocess
import tarfile
import tempfile
import time
import zlib

from regression_timeline import phase as report_phase
from fixture_io import copy_image
from bundle import BUILD
from desk import CHANGED, CHECKING, KEPT, SAVED, WORDS, Desk
from mvp_vm import boot_channel, say
from test import recorded_drive, recorded_serial
from test_application import inventory
from test_boot import memory, symbols, tasks
from test_compute import NOTE, open_pair, prepare, stored
from test_display import monitor, verify_accel
from test_grid import Grid, editor_rows, picker_rows, PROMPT
from test_mvp import report_kit
from test_hardware_move import A, B, profile
from test_pci import inventory as pci_inventory
from test_recovery import Schedule, during_debug, generation, proof, schedule, stats, stop_sibling
from volume import Volume


def moved():
    # Put the boot controller in the old data slot. The relocated keyboard
    # needs both windows of one bridge. Extra unmarked tablets make the
    # optional pointer role ambiguous, leaving keyboard-only operation.
    args = profile(B)
    args = [arg.replace("addr=08.0", "addr=0e.0").replace("addr=05.0", "addr=0a.0")
            .replace("addr=0c.0", "addr=05.0").replace("addr=09.0", "bus=p1,addr=00.0")
            for arg in args]
    args[:0] = ["-device", "pcie-root-port,id=p1,chassis=1,slot=3,addr=03.0"]
    for dev in ("pci-testdev,addr=0c.0", "virtio-tablet-pci,disable-legacy=on,addr=0b.0",
                "virtio-tablet-pci,disable-legacy=on,addr=0d.0"):
        args.extend(["-device", dev])
    return args


@contextmanager
def machine(folder, name, args, *, debug=False, wait=True, stages=None, unlock=None, window=None):
    stages = [] if stages is None else stages
    with monitor() as (qmp, execute), boot_channel(notify=say, observe=stages.append, unlock=unlock) as channel:
        if any("drive=data0," in arg for arg in args):
            args = recorded_drive(args, folder/"boot.img")
        cmd = [os.environ["QEMU"], *args, *qmp, *channel, *(unlock.flags if unlock else [])]
        fds = list(unlock.fds) if unlock else []
        if window is not None:
            from interactive import notice_device
            fds.append(window.fileno())
            cmd.extend(notice_device(window.fileno()))
        if debug:
            cmd.extend(["-gdb", "unix:debug,server=on,wait=off"])
            if not wait:
                cmd.append("-S")
        with subprocess.Popen(cmd, cwd=folder, pass_fds=fds) as vm:
            try:
                g = Grid(during_debug(execute), "offline-"+name, single=wait, stages=stages)
                verify_accel(execute, "tcg")
                yield g, vm
            finally:
                if vm.poll() is None:
                    vm.kill()


def region_inventory(devices):
    for device in devices:
        address = 0x80000000 | device["bus"] << 16 | device["slot"] << 11 | device["function"] << 8
        yield address, {r["bar"]: (r["address"], r["address"] + r["size"])
                        for r in device["regions"] if r["type"] == "memory" and r["address"] >= 0}
        if "pci_bridge" in device:
            yield from region_inventory(device["pci_bridge"].get("devices", []))


def grant_check(g, read, k, changed=False, storage=True, failed=(), bridge=False, twin=False):
    bus, = g.execute("query-pci")
    inventory = list(pci_inventory(bus["devices"]))
    regions = dict(region_inventory(bus["devices"]))
    expected = {8: (0, 14 if changed else 8, 0x10501af4),
                9: (1, 0, 0x10521af4) if changed or bridge else (0, 9, 0x10521af4)}
    if not changed:
        expected[11] = (0, 0x15, 0x10521af4)
    if storage:
        expected[5] = (0, 10, 0x00101b36) if changed else (0, 5, 0x10421af4)
    if twin:
        expected[6] = (0, 11, 0x10421af4)
    claim = read(k["kernel::pci_claim"], 304)
    assert struct.unpack_from("<Q", claim)[0] == k["kernel::tasks"]
    grants = {}
    for slot in range(12):
        f, task, quarantined = struct.unpack_from("<QQB", claim, 8+24*slot)
        assert quarantined == (slot in failed), (slot, quarantined)
        if not task:
            continue
        bus, device, ident = expected[slot]
        address, = struct.unpack("<I", read(f+8, 4))
        assert address == 0x80000000 | bus << 16 | device << 11
        match, = [row for row in inventory if row[0] == address]
        assert match[2] == ident and bool(match[1]) == bool(bus)
        expected_task, index = {5: (b"block", 0), 6: (b"block", 1), 8: (b"display", 4),
                                9: (b"keyboard", 3), 11: (b"pointer", 5)}[slot]
        assert read(task+3088, 32).rstrip(b"\0") == expected_task
        dev = read(k["kernel::devices"]+120*index, 104)
        member, lifetime, info = struct.unpack_from("<QQQ", dev)
        assert member == k["kernel::pci_claim"]+8+24*slot and dev[88] == 1
        assert lifetime and lifetime == struct.unpack("<Q", read(f, 8))[0]
        bar = 0 if ident == 0x00101b36 else 4
        irq = 0 if bar == 0 else 1
        for number, offset in ((bar, 32), (irq, 64)):
            base, end = struct.unpack_from("<QQ", dev, offset)
            assert (base, end) == regions[address][number]
            for other, blocks in regions.items():
                for reg, (lo, hi) in blocks.items():
                    if (other, reg) != (address, number):
                        assert end <= lo or hi <= base, (address, number, other, reg)
        grants[slot] = (address, task, lifetime, info)
    assert grants.keys() == expected.keys(), grants
    print("QMP inventory", inventory, "direct grants", grants, flush=True)
    return grants


def coordinator(read, k, *, replacing=False):
    records = struct.iter_unpack("<4Q", read(k["kernel::reservations"], 32*32))
    slot, = [slot for key, _, _, slot in records if key == 17]
    root = k["kernel::tasks"]
    target, = struct.unpack("<Q", read(root+736+40*slot+16, 8))
    if replacing and not target:
        return None, 0
    assert root <= target < root+32*3424 and (target-root) % 3424 == 0
    assert read(target+3088, 8) == b"hwcoord\0"
    return target, struct.unpack("<Q", read(root+2016+8*slot, 8))[0]


def wait_coordinator(g, read, k, first):
    # Init may collect the old task between reads. Take one coherent
    # snapshot before following the replacement control capability.
    end = time.monotonic()+2
    while time.monotonic() < end:
        g.execute("stop")
        try:
            table = dict(tasks(read, k))
            if ("hwcoord" in table and table["hwcoord"][728] == 3 and
                    coordinator(read, k, replacing=True)[1] > first):
                return table
        finally:
            g.execute("cont")
        time.sleep(.01)
    raise AssertionError("no receiving replacement coordinator")


def lose_coordinator(plan, coord):
    """Schedule the existing paired-kit fault on the parked coordinator."""
    plan.commands.extend([f"if *(long long*)({coord}+728) != 3", "quit 21", "end",
                          f"set {{long long}}({coord}+648) = 0",
                          f"set {{long long}}({coord}+728) = 2"])


def replacement_plan(images, coord):
    plan = schedule(images, "crash")
    # At this stop the original provider has faulted after committing.
    # Its replacement is asleep before its first metadata read. Make
    # the parked coordinator resume at an unmapped user address.
    lose_coordinator(plan, coord)
    return plan


def interrupted(folder, images, before):
    k = images["kernel"]
    with machine(folder, "interrupted", profile(A), debug=True) as (g, vm):
        def read(address, size):
            return memory(g, folder, address, size)

        original = grant_check(g, read, k)
        old = generation(read, k)
        coord, first = coordinator(read, k)
        # As in test-system, leave a row for the optional Save As progress
        # frame so a slow write cannot scroll the banner out of the result.
        g.clear("before-copy")
        left, running, _ = open_pair(g)
        g.key("ctrl", "bracket_right")
        g.verify_pair("return", 0, left, running)
        plan = replacement_plan(images, coord)
        with plan.run(folder) as finish:
            g.key("ctrl", "s")
            progress = "Checking save... Keep editing."
            left[-6:] = editor_rows("my base", column=3, status=progress)
            g.verify_pair("checking", 0, left, running, timeout=5)
            # The polling below pauses QEMU, which would interrupt a debugger
            # still at work. Require the whole fault in place first.
            finish()
            token = proof(folder, before)
            table = wait_coordinator(g, read, k, first)
            assert table["persistent"][728] == 6 and generation(read, k) > old
            assert grant_check(g, read, k) == original
            print("Offline replacement", first, "->", coordinator(read, k)[1],
                  "provider", old, "->", generation(read, k), flush=True)
            start = time.monotonic()
            g.type("new ")
            left[-6:] = editor_rows("my new base", column=7, status=progress)
            g.verify_pair("fresh", 0, left, running, timeout=2)
            print("Four characters to checked frame", time.monotonic()-start, flush=True)
            right = stop_sibling(g, read, k, left, running)
            left[-6:] = editor_rows("my new base", column=7, status="Save unknown. ^S Check  ^K Save As")
            g.verify_pair("unknown", 0, left, right, timeout=6)
            held = stats(g)
            g.key("ctrl", "s")
            left[-6:] = editor_rows("my new base", column=7, status="Saved r2 durable. Unsaved edits.")
            g.verify_pair("checked", 0, left, right, timeout=6)
            assert stats(g)[1] == held[1]
        g.key("ctrl", "k")
        left[-6:] = picker_rows("@projects/note-copy.txt")
        g.verify_pair("picker", 0, left, right)
        g.type("@projects/final\n")
        g.quit_copy("final", left, "@projects/final", "my new base", 7, pane=0)
        left[-2:] = ["Save As > @projects/final", "saved revision 1 (durable)", PROMPT]
        g.verify_pair("saved", 0, left, right)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    state = stored(folder/"volume-0.img")
    assert state["generation"] == before["generation"]+2 and state["token"] == token
    assert state["text"] == b"my base" and state["revision"] == 2
    assert state["object"] == before["object"] and state["volume"] == before["volume"]
    assert state["registrations"] == before["registrations"]
    return state


def cold(folder, k, package, changed, *, command):
    with machine(folder, "move" if changed else "back", moved() if changed else profile(A)) as (g, vm):
        grant_check(g, lambda a, n: memory(g, folder, a, n), k, changed)
        g.submit("original", f"read @{NOTE}", "my base")
        g.submit("final", "read @projects/final", "my new base")
        g.submit("installed", "apps", *inventory(package, 1, command))
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0


def replace(boot, name, content):
    subprocess.run(["mcopy", "-o", "-i", boot, "-", "::/"+name], input=content, check=True)


def damaged(folder):
    boot = folder/"boot.img"
    disk = folder/"volume-0.img"
    old = sha256(disk.read_bytes()).digest()
    archive = subprocess.check_output(["mtype", "-i", boot, "::/BOOT.TAR"])
    data = BytesIO()
    with tarfile.open(fileobj=BytesIO(archive)) as src, tarfile.open(
            fileobj=data, mode="w", format=tarfile.USTAR_FORMAT) as dest:
        assert "keyboard" in src.getnames()
        for member in src:
            if member.name != "keyboard":
                dest.addfile(member, src.extractfile(member))
    # Make the CRC agree. Only the independent pin can detect substitution.
    for prefix in ("BOOT", "SAFE"):
        report_phase("missing keyboard "+prefix)
        replace(boot, prefix+".TAR", data.getvalue())
        replace(boot, prefix+".CRC", struct.pack("<I", zlib.crc32(data.getvalue())))
        stages = []
        with machine(folder, prefix, profile(A), wait=False, stages=stages) as (g, vm):
            if prefix == "BOOT":
                g.verify("boot")
                g.submit("surviving", "read @projects/final", "my new base")
                g.type("shutdown\n")
                assert vm.wait(timeout=15) == 0 and stages[:3] == [0xb0, 0xc1, 0xb3], stages
            else:
                end = time.monotonic()+10
                while 0xc2 not in stages:
                    assert time.monotonic() < end, stages
                    time.sleep(.02)
                assert 0xb3 not in stages and stats(g)[1] == 0
        assert sha256(disk.read_bytes()).digest() == old
        print("PASS missing keyboard", prefix, stages, flush=True)


def debug(folder, commands):
    script = folder/"offline.gdb"
    script.write_text("\n".join(commands + ["detach", "quit"])+"\n")
    subprocess.run(["gdb", "-nx", "-q", "-batch", "-x", script.name], cwd=folder, timeout=18, check=True)


def data_media(args, folder, case):
    """Remove the only data disk, or attach a second one that reports the same identity."""
    if case == "absent":
        i = args.index("if=none,format=raw,id=data0,file=volume-0.img")
        assert args[i-1] == "-drive" and args[i+1] == "-device" and "drive=data0" in args[i+2]
        del args[i-1:i+3]
    if case == "twins":
        disk, twin = folder/"volume-0.img", folder/"copy.img"
        # The low-memory search repeats this boot. Detect any stray write before reuse.
        if not twin.exists():
            copy_image(disk, twin)
        assert not twin.samefile(disk) and twin.read_bytes() == disk.read_bytes()
        args += ["-drive", "if=none,format=raw,id=copy,file=copy.img", "-device",
                 f"virtio-blk-pci,disable-legacy=on,drive=copy,serial={recorded_serial(folder/'boot.img')},addr=0b.0"]


def unavailable(folder, images, case):
    report_phase("storage refused "+case)
    # No firmware hint, absent or ambiguous data, or a startup failure.
    # Neither storage ambiguity nor the failed issuer can hide a good desktop.
    k = images["kernel"]
    disk = folder/"volume-0.img"
    before = disk.read_bytes()
    args = profile(A)
    data_media(args, folder, case)
    twin = folder/"copy.img"
    stages = []
    inject = case in ("origin", "block", "memory")
    with machine(folder, case, args, debug=inject, wait=False, stages=stages) as (g, vm):
        if inject:
            plan = Schedule(images)
            plan.commands += [f"thbreak *{k['kernel_main']}", "continue"]
            if case == "origin":
                plan.commands += ["if *(unsigned char*)($rdi+788) != 1", "quit 4", "end",
                                  "set {unsigned char}($rdi+788) = 0"]
            elif case == "block":
                plan.stop("block", "$rdi == 4 && *(long long*)0x401fe000 == 0x534711")
                plan.commands.append("set $pc = 0")
            elif case == "memory":
                # Withhold every general frame across the disk attachment.
                # The real capacity check refuses it. Then give them back.
                free, held = (f"*(long long*){k['kernel::'+n]}" for n in ("free_count", "held_frames"))
                plan.stop("init", "$rdi == 28 && $rdx == 5 && $rcx == 0")
                plan.commands += [f"set $spare = {free} - {held}", "if $spare <= 0", "quit 5", "end",
                                  f"set {held} += $spare"]
                plan.stop("init", "1")
                plan.commands.append(f"set {held} -= $spare")
            debug(folder, plan.commands)
        g.verify("boot")
        g.submit("refusal", f"read @{NOTE}", "provider unavailable", "Check available volumes with storage.")
        g.submit("temporary", "write @temporary/note safe", "saved revision 1 (volatile)")
        g.submit("read", "read @temporary/note", "safe")
        reason = {"absent": 0xc9, "twins": 0xca, "origin": 0xcb, "block": 0xcc, "memory": 0xcd}[case]
        assert stages == [0xb0, 0xb3, 0xb6, reason, 0xba, 0xbd], stages
        if case == "absent":
            media = [b["inserted"]["file"] for b in g.execute("query-block") if "inserted" in b]
            assert media == ["boot.img"], media
        else:
            assert stats(g)[1] == 0
        grant_check(g, lambda a, n: memory(g, folder, a, n), k, storage=case == "twins", twin=case == "twins",
                    failed=(5,) if case == "block" else ())  # Both twins wait, idle, for a person to choose.
        if case == "twins":
            assert twin.read_bytes() == before
        # No provider ever ran, so no disk holds Zosimos back. The only copy of the note needs a yes for exactly that note.
        # test_shutdown.py covers the rest, and what still refuses once a provider did run.
        desk = Desk(g)
        for word in WORDS:
            desk.asks(word)
            desk.says(["esc"], KEPT)
        desk.put("read @temporary/note", "safe")
        desk.asks("shutdown")
        desk.second()
        desk.put("write @temporary/note newer", SAVED.format(2))
        desk.turn()
        desk.put("yes", CHECKING, *CHANGED)
        desk.put("read @temporary/note", "newer")
        assert vm.poll() is None
        if case in ("absent", "block"):
            desk.asks("shutdown")
            desk.ends(vm.wait)
        else:
            # The next startup looks again. Only the two equal drives are still a problem then.
            desk.asks("reboot")
            desk.restarts()
            desk.put(f"read @{NOTE}", *(("provider unavailable", "Check available volumes with storage.") if case == "twins" else ("my base",)))
            desk.ends(vm.wait, "shutdown")
    assert disk.read_bytes() == before
    print("PASS storage refused", case, stages)


def supervision(folder, images):
    k = images["kernel"]
    stages = []
    report_phase("stalled match")
    with machine(folder, "supervision", profile(A), debug=True, wait=False, stages=stages) as (g, vm):
        plan = Schedule(images)
        plan.commands += [f"thbreak *{k['kernel_main']}", "continue"]
        # Stall the first accepted match, then lose the second coordinator
        # during its reply. Neither owns a grant. Only the third may succeed.
        plan.stop("hwcoord", "$rdi == 4")
        plan.delay(3)
        plan.stop("hwcoord", "$rdi == 4")
        plan.commands.append("set $pc = 0")
        debug(folder, plan.commands)
        g.verify("boot")

        def read(a, n):
            return memory(g, folder, a, n)

        coord, instance = coordinator(read, k)
        assert instance >= 4, instance
        original = grant_check(g, read, k)
        # Lose the last coordinator after admission. Check budget release,
        # no fourth instance, and the same three drivers still serving.
        plan = Schedule(images)
        plan.commands.extend([f"if *(long long*)({coord}+728) != 3", "quit 21", "end",
                              f"set {{long long}}({coord}+648) = 0",
                              f"set {{long long}}({coord}+728) = 2"])
        debug(folder, plan.commands)
        g.submit("alive", f"read @{NOTE}", "my base")
        assert 0xc4 in stages and "hwcoord" not in dict(tasks(read, k))
        assert all(key != 17 for key, *_ in struct.iter_unpack("<4Q", read(k["kernel::reservations"], 32*32)))
        assert grant_check(g, read, k) == original
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
        print("PASS stalled match, interrupted replacement, exhausted budget", stages)

    # A critical owner crash has a different outcome even during activation.
    # Fault init just as it asks for the keyboard. No regrant or BA/BD.
    stages = []
    old = (folder/"volume-0.img").read_bytes()
    report_phase("critical owner loss")
    with machine(folder, "owner", profile(A), debug=True, wait=False, stages=stages) as (g, vm):
        plan = Schedule(images)
        plan.commands += [f"thbreak *{k['kernel_main']}", "continue"]
        plan.stop("init", "$rdi == 28 && $rdx == 9")
        plan.commands.append("set $pc = 0")
        debug(folder, plan.commands)
        end = time.monotonic()+5
        while 0xbb not in stages:
            assert time.monotonic() < end, stages
            time.sleep(.01)
        assert stages == [0xb0, 0xb3, 0xb6, 0xbb] and vm.poll() is None
        assert "HLT=1" in g.execute("human-monitor-command", **{"command-line": "info registers"})
    assert (folder/"volume-0.img").read_bytes() == old
    print("PASS critical owner loss", stages)


def controls(folder, images, state, package, digest, *, command):
    for changed in (True, False):
        if not changed:
            unavailable(folder, images, "absent")
        report_phase("changed" if changed else "return")
        cold(folder, images["kernel"], package, changed, command=command)
        assert state == stored(folder/"volume-0.img")
        assert Volume(folder/"volume-0.img").read("projects/final") == b"my new base"
        assert sha256((folder/"boot.img").read_bytes()).digest() == digest
        print("PASS changed" if changed else "PASS return", flush=True)
    for case in ("origin", "twins", "block", "memory"):
        unavailable(folder, images, case)
    supervision(folder, images)
    damaged(folder)


def main():
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        folder = Path(tmp).resolve()
        before, package, digest = prepare(folder)
        images = {name: symbols(folder, name) for name in ("kernel", "filesystem", "shell", "block", "hwcoord", "init")}
        print("Boot SHA-256", digest.hex(), "volume", before["volume"], flush=True)
        report_kit(folder)
        report_phase("interrupted save")
        state = interrupted(folder, images, before)
        controls(folder, images, state, package, digest, command="compute")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with assertions enabled")
    main()
