"""Interrupt editor publication on disposable copies of the paired kit."""
from contextlib import contextmanager
from hashlib import sha256
import os
import re
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import time

from bundle import BUILD
from mvp_vm import FUNCTIONAL, flags, select_profile
from test_boot import memory, symbols, tasks
from test_compute import NOTE, STOPPED, check_saved, guest, open_pair, prepare, stored
from test_display import monitor, verify_accel
from test_grid import BANNER, PROMPT, Grid, editor_rows, picker_rows, publication_fault
from volume import Volume


def label(name):
    return f"*(unsigned long long*)0x401ff020 == {int.from_bytes(name.encode()[:8], 'little')}"


class Schedule:
    """Stop at invoke before the syscall wrapper moves the arguments."""

    def __init__(self, images):
        self.images = images
        self.commands = ["set architecture i386:x86-64", "set confirm off", "set pagination off",
                         "target remote debug"]

    def stop(self, image, condition, owner=None):
        pc = self.images[image]["invoke"]
        self.commands.extend([f"thbreak *{pc} if {label(owner or image)} && ({condition})",
                              "continue", f"if $pc != {pc}", "quit 2", "end"])

    def delay(self, seconds):
        # Use one real sleep, then resume at the original syscall with
        # the same arguments. See tools/boot_layout for the frame offsets.
        k = self.images["kernel"]
        for reg in ("rdi", "rsi", "rdx", "rcx", "rip"):
            self.commands.append(f"set $saved_{reg} = ${reg}")
        self.commands.extend([f"set $task = {k['kernel::tasks']} + 3424 * *(long long*){k['kernel::current']}",
                              "set $rdi = 13", f"thbreak *{k['kernel::dispatch']} if *(long long*)($task+728) == 6",
                              "continue", "if *(long long*)($task+728) != 6", "quit 3", "end",
                              f"set {{long long}}($task+3408) += {int(seconds*1e9)}"])
        for reg, offset in zip(("rdi", "rsi", "rdx", "rcx", "rip"), (592, 584, 600, 608, 648)):
            self.commands.append(f"set {{long long}}($task+{offset}) = $saved_{reg}")

        self.commands.append("shell touch delayed")

    @contextmanager
    def run(self, folder):
        script = folder/"schedule.gdb"
        self.commands.insert(self.commands.index("continue"), "shell touch armed")
        script.write_text("\n".join(self.commands+["detach", "quit"])+"\n")
        with (folder/"gdb.log").open("wb") as log, subprocess.Popen(
                ["gdb", "-nx", "-q", "-batch", "-x", script.name], cwd=folder,
                stdout=log, stderr=subprocess.STDOUT) as debugger:
            try:
                end = time.monotonic()+5
                while not (folder/"armed").exists():
                    assert debugger.poll() is None and time.monotonic() < end
                    time.sleep(.01)
                yield
                assert debugger.wait(timeout=10) == 0
            finally:
                if debugger.poll() is None:
                    debugger.kill()
                if debugger.wait() != 0:
                    print((folder/"gdb.log").read_text())


def stats(g):
    result, = [d["stats"] for d in g.execute("query-blockstats") if d["device"] == "data0"]
    return (result["rd_bytes"], result["wr_bytes"], result["flush_operations"])


def proof(folder, before):
    raw = (folder/"receipt").read_bytes()
    version, action, write, directory, durable, root, size, rev, oid, volume, token = struct.unpack("<5B3x6Q", raw)
    print("Pre-write receipt", root, size, rev, oid, volume, token, flush=True)
    assert action == 43
    assert (version, write, directory, durable, root, size, rev, oid, volume) == (
        11, 0, 0, 1, 3, 7, 1, before["object"], before["volume"])
    assert token == (1 << 63) | ((before["next_id"]//4+1)*4)
    return token


def generation(read, kernel):
    reservations = read(kernel["kernel::reservations"], 32*32)
    slot, = [slot for key, _, _, slot in struct.iter_unpack("<4Q", reservations) if key == 9]
    return struct.unpack("<Q", read(kernel["kernel::tasks"]+2016+8*slot, 8))[0]


DELAYS = ("submit", "accept", "commit", "barrier", "reply", "collect")
RECOVERY = ("crash", "root", "late")
STALLED = ("handshake", "read", "collection", "mount")
FAILED = ("driver-read", "driver-write", "driver-flush", "exhaust")
OFFLINE = STALLED + FAILED
UNPUBLISHED = ("root", "driver-write", "driver-flush")
WAKE = ("irq", "timer", "both")
CASES = DELAYS + RECOVERY + OFFLINE + WAKE


def wake_fault(plan, case):
    # Delay the actual Virtio doorbell until the driver has parked.
    # This removes the early-completion race from all three schedules.
    kernel = plan.images["kernel"]
    bell = plan.images["block"]["block::doorbell"]
    cmd = plan.commands
    # QEMU can rescan queues on debugger resume even without a kick.
    # Defer exposing the descriptor until the wait is installed.
    avail, = re.findall(r"([0-9a-f]+):\s+mov\s+WORD PTR ds:0x48011002,ax", plan.images["block_code"])
    cmd.extend([f"thbreak *0x{avail} if {label('block')}", "continue",
                "set $expected = $ax", "set $ax = $ax-1"])
    cmd.extend([f"set $bell = *(long long*){bell}", f"set {{long long}}{bell} = 0x48011ff0"])
    plan.stop("block", "$rdi == 17")
    cmd.extend([f"set {{long long}}{bell} = $bell", "set $after = *(long long*)$rsp",
                "if *(int*)0x48013000 != 4 || *(unsigned short*)0x48012002+1 != $expected",
                "quit 6", "end",
                f"set $task = {kernel['kernel::tasks']} + 3424 * *(long long*){kernel['kernel::current']}",
                f"thbreak *{kernel['trap']} if *(long long*)($rdi+120) == 128 && *(long long*)($rdi+112) == 17 && {label('block')}",
                "continue", f"set {{char}}{kernel['kernel::devices']+100} = 0",
                f"thbreak *{kernel['kernel::dispatch']}", "continue", "p/d *(long long*)($task+728)",
                "if *(long long*)($task+728) != 7", "quit 9", "end"])
    if case != "timer":
        # Slot 05 uses the first kernel MSI-X table. Mask at the
        # interrupt source, leaving the descriptor and completion intact.
        cmd.extend(["if *(int*)0x30200008 != 48 || *(int*)0x3020000c != 0", "quit 12", "end",
                    "set {int}0x3020000c = 1", "if *(int*)0x3020000c != 1", "quit 13", "end"])
    cmd.extend([f"shell cp ../../recovery-{case}.log earlier",
                "if *(unsigned short*)0x48012002+1 != $expected", "quit 14", "end",
                "set {unsigned short}0x48011002 = $expected", "set {unsigned short}$bell = 0"])
    if case != "irq":
        # Force a fresh arm, then lose exactly that one alarm. Later
        # independent interrupts and subsequent timer arms remain possible.
        code = plan.images["code"]
        arm, = [int(x, 16) for x in re.findall(r"([0-9a-f]+):\s+mov\s+DWORD PTR ds:0x30000380,edx", code)
                if 0 <= int(x, 16)-kernel["kernel::arm"] < 160]
        cmd.extend([f"set {{long long}}{kernel['kernel::alarm_ns']} = -1",
                    f"thbreak *{arm}", "continue", "if $edx == 0 || *(long long*)($task+728) != 7", "quit 7", "end", "set $edx = 0"])
    cmd.extend(["shell touch rung",
                f"thbreak *$after if {label('block')}", "continue",
                f"shell cp ../../recovery-{case}.log trace",
                "dump binary memory wake 0x401feeb8 0x401feed0",
                "if *(unsigned short*)0x48012002 != $expected || *(char*)0x48013010 != 0",
                "quit 8", "end"])
    if case != "timer":
        cmd.append("set {int}0x3020000c = 0")


def schedule(images, case):
    plan = Schedule(images)
    plan.stop("shell", "$rdi == 2 && *(long long*)0x401fe000 == 0x44520002 && *(char*)0x401fe011 == 5")
    plan.commands.append("dump binary memory receipt 0x401fe01a 0x401fe052")

    def provider(condition):
        plan.stop("filesystem", condition, "persistent")

    def disk(op):
        provider(f"$rdi == 38 && *(long long*)0x401fe000 == 0x424c4b && *(long long*)0x401fe010 == {op}")

    commit = "$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 12"

    def driver(op, condition="1"):
        plan.stop("block", f"$rdi == 4 && *(long long*)0x401fe010 == {op} && ({condition})")

    if case in WAKE:
        driver(2)
        driver(2)
        plan.delay(2)
        driver(2)
        wake_fault(plan, case)
    elif case in ("driver-write", "driver-flush"):
        driver(1 if case == "driver-write" else 2)
        plan.delay(2)
        plan.commands.append("set {long long}($task+648) = 0")
    elif case in DELAYS:
        if case == "submit":
            disk(1)  # First data write has not been submitted.
        elif case == "accept":
            provider("$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 11")
            provider("$rdi == 3")
        elif case == "commit":
            provider("$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 11")
            disk(1)
        elif case == "barrier":
            disk(2)
        elif case == "reply":
            provider(commit)
        elif case == "collect":
            disk(4)
        plan.delay(2)
        if case == "submit":
            # Fill the single peer slot. Replay only the submission
            # syscall while its first request is still uncollected.
            site = images["filesystem"]["invoke"]
            returned = f"thbreak *{site+17} if {label('persistent')}"
            plan.commands.extend([returned, "continue", "if (long long)$rax <= 0", "quit 10", "end",
                                  "set $request = $rax", f"set $pc = {site}", "set $rdi = 38",
                                  "set $rsi = $saved_rsi", "set $rdx = 1", "set $rcx = 0",
                                  returned, "continue", "if (long long)$rax != -3", "quit 11", "end",
                                  "set $rax = $request"])
    else:
        if case != "root":
            provider(commit)
            plan.commands.append("set $pc = 0")
        if case == "handshake":
            # The reply has replaced the request with Block_Info.
            driver(3, "$rsi > 0 && *(long long*)0x401fe018 == 1")
            plan.delay(10)
        elif case == "mount":
            # Three delays individually below the command budget.
            for index in (0, 42, 1):
                driver(0, f"*(long long*)0x401fe018 == {index}")
                plan.delay(5.6)
        elif case in ("read", "collection", "driver-read"):
            # Last metadata page of the newly published odd bank.
            driver(0, "*(long long*)0x401fe018 == 41")
            if case == "collection":
                driver(4)
            if case == "driver-read":
                plan.commands.append("set $pc = 0")
            else:
                plan.delay(10)
        elif case == "exhaust":
            for attempt in range(1, 4):
                disk(0)
                if attempt == 1:
                    plan.delay(2)
                    disk(0)
                plan.commands.extend([f"if *(unsigned char*)0x401ff237 != {attempt}", "quit 5", "end",
                                      "set $pc = 0"])
        elif case == "late":
            # The old reply must fail even after a second check has
            # reused the shell's request slot. Observe the actual return.
            # Skip the replacement scan before looking for the reply.
            site = images["filesystem"]["filesystem::mount_disk"]
            plan.commands.extend([f"thbreak *{site} if {label('persistent')}", "continue",
                                  "thbreak **(unsigned long long*)$rsp", "continue"])
            provider("$rdi == 4 && $rdx > 0 && *(char*)0x401fe011 == 44")
            k = images["kernel"]
            plan.commands.extend([f"set $server = {k['kernel::tasks']} + 3424 * *(long long*){k['kernel::current']}",
                                  "set $client = *(long long*)($server+2280)",
                                  "dump binary memory first $client $client+3424"])
            plan.delay(4.5)
            provider("$rdi == 4")
            plan.commands.append("dump binary memory second $client $client+3424")
            plan.commands.extend([f"thbreak *{images['filesystem']['invoke']+17} if {label('persistent')}",
                                  "continue", "if (long long)$rax != -11", "quit 4", "end"])
        else:
            disk(0)
            plan.delay(4.5)
    return plan


def stop_sibling(g, read, kernel, left, running):
    g.key("ctrl", "bracket_right")
    g.verify_pair("other", 1, left, running)
    assert "compute" in dict(tasks(read, kernel))
    start = time.monotonic()
    g.key("ctrl", "c")
    while "compute" in dict(tasks(read, kernel)):
        assert time.monotonic()-start < 2
    print("Sibling task gone", time.monotonic()-start, flush=True)
    right = running[:-1] + [STOPPED, PROMPT]
    g.verify_pair("stopped", 1, left, right, timeout=2)
    print("Visible sibling stop", time.monotonic()-start, flush=True)
    g.type("reboot\n")
    right[-1] += "reboot"
    right[:] = (right + ["Checking jobs and flushing storage...", "Busy. Finish other commands first.", PROMPT])[-8:]
    g.verify_pair("busy", 1, left, right, timeout=2)
    g.key("ctrl", "bracket_right")
    return right


def offline(g, left, right, case, started, token, read, kernel):
    unknown = case != "driver-write"
    status = "Save unknown. ^S Check  ^K Save As" if unknown else "Not saved. ^K Save As elsewhere."
    left[-6:] = editor_rows("my new base", column=7, status=status)
    g.verify_pair("unresolved", 0, left, right, timeout=8)
    if case.startswith("driver-"):
        claim = read(kernel["kernel::pci_claim"], 304)
        assert struct.unpack_from("<QB", claim, 16+24*5) == (0, 1)
    held = stats(g)
    print("Before rescue", held, flush=True)
    g.key("ctrl", "k")
    left[-6:] = picker_rows("@projects/note-copy.txt")
    g.verify_pair("picker", 0, left, right)
    g.type("@temporary/rescue\n")
    left[-2:] = ["Save As > @temporary/rescue", "saved revision 1 (volatile)"]
    if unknown:
        left.append("Original save still uncertain.")
    left.append(PROMPT)
    g.verify_pair("rescued", 0, left, right)

    def command(step, line, *output):
        g.type(line+"\n")
        left[-1] += line
        left[:] = (left+[*output, PROMPT])[-8:]
        g.verify_pair(step, 0, left, right, timeout=20)

    command("rescue-text", "read @temporary/rescue", "my new base")
    if case == "exhaust":
        command("offline", f"read @{NOTE}", "Provider restart limit reached.", "Use storage to find another volume.")
        refusal = "Storage restart limit. System still on."
    else:
        command("offline", f"read @{NOTE}", "provider unavailable", "Check available volumes with storage.")
        refusal = "Storage unavailable. Check and retry."
    elapsed = time.monotonic()-started
    print("Read refused after", elapsed, "host s including interaction", stats(g), flush=True)
    if case in STALLED:
        # The guest must give up before the driver wakes. Wall time
        # includes debugger stops and cannot establish that ordering.
        blocked = dict(tasks(read, kernel))["block"]
        assert blocked[728] == 6
        assert stats(g)[0]-held[0] == (8192 if case == "mount" else 0)
    for action in ("reboot", "shutdown"):
        command(action, action, "Checking jobs and flushing storage...", refusal)
    command("alive", "echo alive", "alive")
    if case in STALLED:
        # Let the old reply return. It cannot reactivate an offline mount.
        end = time.monotonic()+8
        while dict(tasks(read, kernel))["block"][728] != 3:
            assert time.monotonic() < end
            time.sleep(.05)
        command("late", f"read @{NOTE}", "provider unavailable", "Check available volumes with storage.")
        assert stats(g)[1:] == held[1:]
    return token


def request_slot(path):
    task = path.read_bytes()
    assert task[3088:3093] == b"shell"
    slot, = [i for i in range(32) if task[736+40*i] == 8]
    return slot, struct.unpack_from("<Q", task, 2016+8*slot)[0]


def journey(g, folder, images, case, before):
    kernel = images["kernel"]

    def read(address, size):
        return memory(g, folder, address, size)

    old = generation(read, kernel)
    left, running, _ = open_pair(g)
    g.key("ctrl", "bracket_right")
    g.verify_pair("return", 0, left, running)
    plan = schedule(images, case)
    started = time.monotonic()
    saving = case in DELAYS + WAKE + ("driver-write", "driver-flush")
    progress = "Saving... You can keep editing." if saving else "Checking save... Keep editing."
    with plan.run(folder):
        g.key("ctrl", "s")
        if case != "driver-read":
            while not (folder/"delayed").exists() or not g.execute("query-status")["running"]:
                assert time.monotonic()-started < 12
                time.sleep(.01)
        left[-6:] = editor_rows("my base", column=3, status=progress)
        g.verify_pair("checking", 0, left, running, timeout=5)
        token = proof(folder, before)
        g.type("new ")
        left[-6:] = editor_rows("my new base", column=7, status=progress)
        g.verify_pair("edited", 0, left, running, timeout=2)
        if case in WAKE:
            while not (folder/"rung").exists():
                assert time.monotonic()-started < 12
                time.sleep(.01)
            if case == "both":
                time.sleep(.3)
                if not (folder/"wake").exists():
                    g.key("shift")
                    print("External keyboard wake", flush=True)
            while not (folder/"wake").exists():
                assert time.monotonic()-started < 13
                time.sleep(.01)
            ready, closed, expired = struct.unpack("<3Q", (folder/"wake").read_bytes())
            trace = (folder/"trace").read_text()
            earlier = (folder/"earlier").read_text()
            assert trace.startswith(earlier)
            completion = trace[len(earlier):]
            assert completion.count("virtio_blk_req_complete") == 1 and "status 0" in completion
            irq = "vector 48 " in completion
            print("Block wait", ready, closed, expired, "IRQ delivered", irq, flush=True)
            # The IRQ can arrive after expiry. Check delivery independently
            # of which bits the kernel included in the wait snapshot.
            assert irq == (case == "timer")
            assert not closed and (expired or ready) and (irq or not ready)
            left[-6:] = editor_rows("my new base", column=7, status="Saved (durable). New edits unsaved.")
            g.verify_pair("wake", 0, left, running)
        right = stop_sibling(g, read, kernel, left, running)
        if case in OFFLINE:
            return offline(g, left, right, case, started, token, read, kernel)
        if case in RECOVERY:
            new = generation(read, kernel)
            assert new > old
            print("Provider generation", old, new, flush=True)
            left[-6:] = editor_rows("my new base", column=7, status="Save unknown. ^S Check  ^K Save As")
            g.verify_pair("unknown", 0, left, right, timeout=6)
            held = stats(g)
            print("Expiry", held, flush=True)
            g.key("ctrl", "s")
        message = "Not saved. ^S to retry." if case == "root" else "Saved (durable). New edits unsaved."
        left[-6:] = editor_rows("my new base", column=7, status=message)
        g.verify_pair("checked", 0, left, right, timeout=5)
        if case in RECOVERY:
            now = stats(g)
            assert (now[0] > held[0] or case == "late") and now[1] == held[1]
            assert now[2] == held[2]+int(case != "root"), (held, now)
            print("After Ctrl+S", now, flush=True)
            if case == "late":
                old_slot, first = request_slot(folder/"first")
                new_slot, second = request_slot(folder/"second")
                print("Request slot and generation", old_slot, first, new_slot, second, flush=True)
                assert old_slot == new_slot and first < second
        else:
            assert generation(read, kernel) == old
    g.key("ctrl", "k")
    left[-6:] = picker_rows("@projects/note-copy.txt")
    g.verify_pair("picker", 0, left, right)
    g.type("@temporary/rescue\n")
    left[-2:] = ["Save As > @temporary/rescue", "saved revision 1 (volatile)", PROMPT]
    g.verify_pair("rescued", 0, left, right)
    g.type("read @temporary/rescue\n")
    left[-1] += "read @temporary/rescue"
    left[:] = (left + ["my new base", PROMPT])[-8:]
    g.verify_pair("rescue-text", 0, left, right)
    g.type("reboot\n")
    g.lines = [BANNER, PROMPT]
    g.verify("boot", timeout=25)
    g.submit("disk", f"read @{NOTE}", "base" if case == "root" else "my base")
    g.submit("volatile-gone", "read @temporary/rescue", "not found", "Check names with ls or collections.")
    g.type("shutdown\n")
    return token


def during_debug(execute):
    # QEMU refuses an input event while a conditional breakpoint is
    # being evaluated. Only retry an explicitly rejected QMP command.
    def send(command, **args):
        end = time.monotonic()+3
        while True:
            try:
                return execute(command, **args)
            except AssertionError as error:
                if command != "input-send-event" or "VM not running" not in str(error) or time.monotonic() >= end:
                    raise
                time.sleep(.01)
    return send


def main(cases):
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        root = Path(tmp).resolve()
        base = root/"base"
        base.mkdir()
        before, _, digest = prepare(base)
        images = {n: symbols(root, n) for n in ("kernel", "filesystem", "shell", "files", "block")}
        images["block_code"] = subprocess.check_output(
            ["objdump", "-d", "-Mintel", "--no-show-raw-insn", root/"block"], text=True)
        images["code"] = subprocess.check_output(
            ["objdump", "-d", "-Mintel", "--no-show-raw-insn", root/"kernel"], text=True)
        print("Kit", digest.hex(), "data", sha256((base/"volume-0.img").read_bytes()).hexdigest(), flush=True)
        for case in cases:
            assert case in CASES
            print("Starting", case, flush=True)
            folder = root/case
            folder.mkdir()
            for name in ("boot.img", "volume-0.img"):
                shutil.copyfile(base/name, folder/name)
            disk = folder/"volume-0.img"
            profile = flags(FUNCTIONAL, paired=True, headless=True)
            profile = [arg.replace("file=volume-0.img", f"file={disk}") for arg in profile]
            if case == "root":
                profile = publication_fault(folder, profile, Volume(disk), False)
            events = []
            with monitor(events=events) as (qmp, execute), (BUILD/f"recovery-{case}.log").open("wb") as log:
                cmd = [os.environ["QEMU"], *profile, *qmp, "-gdb", "unix:debug,server=on,wait=off"]
                if case in WAKE:
                    cmd += ["-trace", "apic_deliver_irq", "-trace", "virtio_blk_req_complete", "-msg", "timestamp=on"]
                with subprocess.Popen(cmd, cwd=folder, stdout=log, stderr=subprocess.STDOUT) as vm:
                    try:
                        g = Grid(during_debug(execute), "recovery-"+case)
                        verify_accel(execute, FUNCTIONAL)
                        token = journey(g, folder, images, case, before)
                        if case in OFFLINE:
                            assert vm.poll() is None
                        else:
                            assert vm.wait(timeout=15) == 0
                    finally:
                        if vm.poll() is None:
                            vm.kill()
            power = [e["data"]["reason"] for e in events if e["event"] in ("RESET", "SHUTDOWN")]
            if case in OFFLINE:
                assert not power, power
                with guest(folder, "cold-"+case) as g:
                    g.submit("disk", f"read @{NOTE}", "base" if case in UNPUBLISHED else "my base")
                    g.submit("gone", "read @temporary/rescue", "not found", "Check names with ls or collections.")
            else:
                assert power == ["guest-reset", "guest-shutdown"], power
            after = stored(disk)
            if case not in UNPUBLISHED:
                check_saved(before, after)
                assert token == after["token"]
            else:
                assert before == after
            assert sha256((folder/"boot.img").read_bytes()).digest() == digest
            print("PASS recovery", case, flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with assertions enabled")
    select_profile(FUNCTIONAL)
    main(sys.argv[1:] or CASES)
