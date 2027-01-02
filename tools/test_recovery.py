"""Interrupt editor publication on disposable copies of the paired kit."""
from contextlib import contextmanager
from hashlib import sha256
import os
import re
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import time

from fixture_io import copy_image
from bundle import BUILD
from mvp_vm import FUNCTIONAL, flags, select_profile
from test import recorded_drive
from test_boot import check_withheld, memory, symbols, tasks, worker_sample
from test_compute import NOTE, STOPPED, check_saved, guest, launch, open_pair, prepare, settle, stored
from test_display import monitor, terminal_grid, verify_accel
from test_grid import BANNER, PROMPT, Grid, editor_caret, editor_rows, picker_rows, publication_fault
from test_mvp import report_kit
from volume import Volume, append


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

                def finish():
                    # A script that stopped early has not set up its fault.
                    code = debugger.wait(timeout=10)
                    assert code == 0, f"debugger setup incomplete, exit {code}"
                yield finish
                finish()
            finally:
                if debugger.poll() is None:
                    debugger.kill()
                if debugger.wait() != 0:
                    print((folder/"gdb.log").read_text())


def stats(g):
    result = next(d["stats"] for name in ("data0", "d1") for d in g.execute("query-blockstats") if d["device"] == name)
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
RECOVERY = ("crash", "root", "late", "retry", "pages")
STALLED = ("handshake", "read", "collection", "mount")
FAILED = ("driver-read", "driver-irq", "driver-write", "driver-flush", "exhaust")
OFFLINE = STALLED + FAILED
UNPUBLISHED = ("root", "driver-write", "driver-flush")
REFUSED = ("root", "retry")  # The root write fails and nothing is published.
WAKE = ("irq", "timer", "both")
CASES = DELAYS + RECOVERY + OFFLINE + WAKE
# Three pages of distinct lines. A draft holds at most one page.
LARGE = "\r\n".join(f"line {i:03} of a document over three pages" for i in range(1, 221)).encode()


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
        # arm may be inlined into dispatch for both idle and running
        # tasks. Only scheduler writes also publish the alarm deadline.
        arms = re.findall(r"([0-9a-f]+):\s+mov\s+DWORD PTR ds:0x30000380,edx\n"
                          r"[^\n]*\bmov\s+QWORD PTR [^\n]*<kernel::alarm_ns>", code)
        assert len(arms) in (1, 2), arms
        cmd.append(f"set {{long long}}{kernel['kernel::alarm_ns']} = -1")
        cmd.extend(f"hbreak *0x{x}" for x in arms)
        valid = " || ".join(f"$pc == 0x{x}" for x in arms)
        cmd.extend(["continue", f"if !({valid}) || $edx == 0 || *(long long*)($task+728) != 7",
                    "quit 7", "end", "delete breakpoints", "set $edx = 0"])
    cmd.extend(["shell touch rung",
                f"thbreak *$after if {label('block')}", "continue",
                f"shell cp ../../recovery-{case}.log trace",
                "dump binary memory wake 0x401feeb8 0x401feed0",
                "if *(unsigned short*)0x48012002 != $expected || *(char*)0x48013010 != 0",
                "quit 8", "end"])
    if case != "timer":
        cmd.append("set {int}0x3020000c = 0")


def late_interrupt(plan, case):
    """Fault the driver while its own completion interrupt is still latched.

    The driver rings its ordinary doorbell in one debugger step and faults
    in the next. A step holds interrupts off, so the vector stays in the
    local APIC until the kernel has retired the driver and returned to
    another task. The request, device and guest code are all unchanged.
    """
    k = plan.images["kernel"]
    cmd = plan.commands
    service = k["kernel::service_interrupt"]
    log = f"../../recovery-{case}.log"

    def require(condition, code):
        cmd.extend([f"if !({condition})", f"quit {code}", "end"])

    def record(name):
        cmd.extend([f"dump binary memory {name}-device {k['kernel::devices']} {k['kernel::devices']+104}",
                    f"dump binary memory {name}-claim {k['kernel::pci_claim']} {k['kernel::pci_claim']+304}"])
        cmd.extend([f"echo APIC {name}\\n", "monitor info lapic", "echo APIC end\\n"])

    def stop(address, condition, code):
        cmd.extend([f"thbreak *{address} if {condition}", "continue"])
        require(f"$pc == {address}", code)

    def deliver(name, code):
        # Slot 05 owns vector 48. Return from the kernel's own handler.
        stop(service, "$rdi == 48", code)
        if name == "ordinary":
            # A polled completion can leave a previous notification set.
            # Observe a fresh transition without clearing it ourselves.
            # Never skip a late vector, even if its state is wrong.
            pending = f"*(unsigned char*){k['kernel::devices']+100}"
            cmd.extend([f"if {pending}", "echo Prior disk notification pending\\n"])
            stop(service, f"$rdi == 48 && !{pending}", code)
            cmd.append("end")
        cmd.append(f"set $task = {k['kernel::tasks']} + 3424 * *(long long*){k['kernel::current']}")
        record(name)
        cmd.extend(["set $back = *(unsigned long long*)$rsp", "thbreak *$back", "continue"])
        require("$pc == $back", code)
        record(name+"-served")

    # Control. The same probes must see an ordinary completion accepted.
    deliver("ordinary", 20)
    bell, = re.findall(r"mov\s+WORD PTR ds:0x48011002,ax\n.*\n.*<block::doorbell>\n\s*([0-9a-f]+):\s+mov\s+WORD PTR \[rax\],0x0\n",
                       plan.images["block_code"])
    bell = int(bell, 16)
    # The last metadata page of the new bank, as in driver-read.
    stop(bell, f"{label('block')} && *(long long*)0x401fe010 == 0 && *(long long*)0x401fe018 == 41", 21)
    cmd.append("set $expected = *(unsigned short*)0x48011002")
    require("(unsigned short)(*(unsigned short*)0x48012002+1) == $expected", 22)
    cmd.extend([f"shell cp {log} earlier", "stepi"])
    require(f"$pc == {bell+5}", 23)
    cmd.extend(["set $tries = 0", "while *(unsigned short*)0x48012002 != $expected && $tries < 200",
                "shell sleep .01", "set $tries = $tries+1", "end"])
    require("*(unsigned short*)0x48012002 == $expected", 24)
    require("($cs & 3) == 3 && ($eflags & 0x200) != 0", 25)
    cmd.append(f"shell cp {log} trace")
    record("latched")
    cmd.extend(["set $pc = 0", "stepi"])
    require(f"$pc == {k['isr14']} && ($eflags & 0x200) == 0", 26)
    stop(k["trap"], f"*(long long*)($rdi+120) == 14 && *(long long*)($rdi+136) == 0 && {label('block')}", 27)
    stop(k["kernel::dispatch"], "1", 28)
    record("retired")
    deliver("late", 29)
    cmd.extend(['printf "Interrupted %s\\n", (char*)($task+3088)', "shell touch retired"])


def check_late(folder, case, read, kernel):
    """Compare the recorded states, then the machine after the whole journey."""
    def state(device, claim):
        driver, quarantined = struct.unpack_from("<QB", claim, 16+24*5)
        return dict(driver=driver != 0, quarantined=bool(quarantined), active=bool(device[88]),
                    routed=any(device[92:96]), pending=bool(device[100]))

    def recorded(name):
        return state((folder/(name+"-device")).read_bytes(), (folder/(name+"-claim")).read_bytes())

    notes = (folder/"gdb.log").read_text()
    print("Prior disk notification pending at first interrupt:", "Prior disk notification pending" in notes, flush=True)

    def apic(name):
        section, = re.findall(rf"^APIC {name}$(.*?)^APIC end$", notes, re.M | re.S)
        return tuple("48" in re.search(rf"^{reg}\s+(.*)$", section, re.M)[1].replace("(level)", "").split()
                     for reg in ("IRR", "ISR"))

    live = dict(driver=True, quarantined=False, active=True, routed=True, pending=False)
    gone = dict(driver=False, quarantined=True, active=True, routed=False, pending=False)
    waiting, serving, clear = (True, False), (False, True), (False, False)
    # Name, driver state, then vector 48 requested and in service.
    for name, expected, vector in (("ordinary", live, serving), ("ordinary-served", {**live, "pending": True}, clear),
                                   ("latched", live, waiting), ("retired", gone, waiting),
                                   ("late", gone, serving), ("late-served", gone, clear)):
        actual = recorded(name), apic(name)
        print("Interrupt", name, *actual, flush=True)
        if name == "latched":
            # The driver polls first and only acknowledges after a wait. An
            # earlier completion may still be marked. Retirement clears it.
            expected = {**expected, "pending": actual[0]["pending"]}
        assert actual == (expected, vector), (name, actual)
    earlier, trace = ((folder/name).read_text() for name in ("earlier", "trace"))
    final = (BUILD/f"recovery-{case}.log").read_text()
    assert trace.startswith(earlier) and final.startswith(trace)
    raised = trace[len(earlier):]
    assert raised.count("virtio_blk_req_complete") == 1 and "status 0" in raised, raised
    assert raised.count("vector 48 ") == 1, raised
    # The retired function stays silent and its pages stay charged. The
    # keyboard still delivers its own interrupts for the typing that follows.
    after = final[len(trace):]
    assert "vector 48 " not in after and "virtio_blk_req_complete" not in after and "vector 51 " in after
    device = read(kernel["kernel::devices"], 104)
    assert device == (folder/"retired-device").read_bytes()
    assert state(device, read(kernel["kernel::pci_claim"], 304)) == gone
    info, exchange = struct.unpack_from("<2Q", device, 16)
    pinned = {info, exchange, *struct.unpack("<8Q", read(info+256, 64, physical=True))}
    assert len(pinned) == 10 and 0 not in pinned
    check_withheld(read, kernel, pinned)
    print(re.search(r"^Interrupted (.+)$", notes, re.M)[0], "with", len(pinned), "storage pages still withheld", flush=True)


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
        # The saved reply resumes at invoke itself. A breakpoint there
        # during the sleep can also trap the terminal's paint loop. Wait
        # at the caller for this same acknowledgement, before device I/O.
        plan.commands.append("set $resumed = *(long long*)$rsp")
        plan.delay(2)
        plan.commands.extend([f"thbreak *$resumed if {label('block')}", "continue",
                              "if $pc != $resumed || $rax != 0 || *(long long*)0x401fe010 != 2",
                              "quit 31", "end"])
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
        if case not in REFUSED:
            provider(commit)
            plan.commands.append("set $pc = 0")
        if case == "handshake":
            # The reply has replaced the request with Block_Info.
            driver(3, "$rsi > 0 && *(long long*)0x401fe018 == 1")
            plan.delay(10)
        elif case == "mount":
            # Three delays individually below the command budget. The
            # invoke address also falls inside the terminal's paint loop.
            # While the user edits, even a conditional stop there can
            # spend the whole test waiting for GDB. Match the block read
            # reply call site observed on the first read instead.
            driver(0, "*(long long*)0x401fe018 == 0")
            invoke = images["block"]["invoke"]
            plan.commands.extend(["set $site = *(long long*)$rsp-5",
                                  f"if *(unsigned char*)$site != 0xe8 || $site+5+*(int*)($site+1) != {invoke}",
                                  "quit 28", "end"])
            plan.delay(5.6)
            for index in (42, 1):
                plan.commands.extend([f"thbreak *$site if {label('block')} && $rdi == 4 && "
                                      f"*(long long*)0x401fe010 == 0 && *(long long*)0x401fe018 == {index}",
                                      "continue", "if $pc != $site", "quit 29", "end",
                                      "stepi", f"if $pc != {invoke}", "quit 30", "end"])
                plan.delay(5.6)
        elif case == "driver-irq":
            late_interrupt(plan, case)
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
    g.quit_copy("rescue", left, "@temporary/rescue", "my new base", 7, pane=0, volatile=True)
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


def reopen(g, read, kernel, left, right, case, before, replaced):
    """Open the original durable note in a new editor on the same desktop.

    The debugger has detached. Nothing here edits, saves or injects a fault.
    """
    text = "base" if case == "root" else "my base"
    revision = 1 if case == "root" else 2

    def sample(step, since=None, *, reads=None):
        now = stats(g)
        change = tuple(b-a for a, b in zip(since or now, now))
        print("Reopen", step, "counters", now, "change", change, flush=True)
        assert generation(read, kernel) == replaced
        assert change[1:] == (0, 0), change
        assert reads is None or (change[0] > 0) == reads, change
        return now

    # Load the worker before sampling. Its package comes from this disk.
    g.key("ctrl", "bracket_right")
    g.verify_pair("reopen-sibling", 1, left, right)
    running, done = launch(g, left, right, 2)
    g.key("ctrl", "bracket_right")
    settle(g, "reopen-return", 0, left, running, done)
    turns = worker_sample(g, read, kernel)
    # Type the command without Enter. An idle interval is the control.
    line = f"edit @{NOTE}"
    g.type(line)
    left[-1] += line
    settle(g, "reopen-typed", 0, left, running, done)
    idle = sample("before idle")
    time.sleep(.3)
    ready = sample("after idle", idle, reads=False)

    started = time.monotonic()
    g.type("\n")
    left[:] = (left + editor_rows(text))[-8:]
    frame = settle(g, "reopen-editor", 0, left, running, done, timeout=5)
    print("Reopen editor visible", time.monotonic()-started, "showing", repr(text), flush=True)
    opened = sample("editor open", ready, reads=True)
    # The same frame must reject both other versions of the text.
    for other in {"base", "my base", "my new base"} - {text}:
        rows = left[:-6] + editor_rows(other)
        wrong = terminal_grid(rows, True, caret=editor_caret(rows), area=(270, 368, 660, 344))
        assert any(frame[at:at+len(row)] != row for at, row in wrong), other
    later = worker_sample(g, read, kernel)
    print("Reopen compute turns", turns, later, flush=True)
    assert later > turns
    # Only the focused editor moves its caret. This leaves the draft clean.
    g.key("right")
    left[-6:] = editor_rows(text, column=1)
    settle(g, "reopen-caret", 0, left, running, done, timeout=5)

    # The worker finishes with its exact result while the editor stays open.
    g.key("ctrl", "bracket_right")
    g.verify_pair("reopen-finished", 1, left, done, timeout=30)
    print("Reopen compute finished", done[-2], flush=True)
    right[:] = done
    started = time.monotonic()
    g.type("echo fresh\n")
    right[-1] += "echo fresh"
    right[:] = (right + ["fresh", PROMPT])[-8:]
    g.verify_pair("reopen-echo", 1, left, right, timeout=5)
    print("Reopen sibling reply", time.monotonic()-started, flush=True)
    g.key("ctrl", "bracket_right")
    g.verify_pair("reopen-back", 0, left, right)
    # A clean editor closes on one Ctrl+Q. A changed draft asks again.
    g.key("ctrl", "q")
    left[-6:] = ["Closed without saving.", PROMPT]
    g.verify_pair("reopen-closed", 0, left, right)
    closed = sample("editor closed", opened)

    info = f"volume {before['volume']} object {before['object']} revision {revision} bytes {len(text)}"
    for step, line, output in (("read", f"read @{NOTE}", [text]),
                               ("info", f"info @{NOTE}", [info[i:i+44] for i in range(0, len(info), 44)])):
        g.type(line+"\n")
        left[-1] += line
        left[:] = (left + output + [PROMPT])[-8:]
        g.verify_pair("reopen-"+step, 0, left, right)
        closed = sample("shell "+step, closed)
    if case == "pages":
        g.type("read @projects/large\n")
        left[:] = (left + LARGE.decode().split("\r\n") + [PROMPT])[-8:]
        g.verify_pair("reopen-pages", 0, left, right)
        assert sample("all pages", closed, reads=True)[0]-closed[0] >= len(LARGE)
    print("PASS reopen", case, repr(text), "revision", revision, "provider generation", replaced, flush=True)


def journey(g, folder, images, case, before, lost=offline):
    kernel = images["kernel"]

    def read(address, size, *, physical=False):
        return memory(g, folder, address, size, physical=physical)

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
        if case not in ("driver-read", "driver-irq"):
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
            left[-6:] = editor_rows("my new base", column=7, status="Saved r2 durable. Unsaved edits.")
            g.verify_pair("wake", 0, left, running)
        if case == "driver-irq":
            while not (folder/"retired").exists():
                assert time.monotonic()-started < 12
                time.sleep(.01)
            turns = worker_sample(g, read, kernel)
            time.sleep(.3)
            assert worker_sample(g, read, kernel) > turns
        right = stop_sibling(g, read, kernel, left, running)
        if case in OFFLINE:
            lost(g, left, right, case, started, token, read, kernel)
            if case == "driver-irq":
                g.execute("stop")
                try:
                    check_late(folder, case, read, kernel)
                finally:
                    g.execute("cont")
            return token
        if case in RECOVERY:
            new = generation(read, kernel)
            assert new > old
            print("Provider generation", old, new, flush=True)
            left[-6:] = editor_rows("my new base", column=7, status="Save unknown. ^S Check  ^K Save As")
            g.verify_pair("unknown", 0, left, right, timeout=6)
            held = stats(g)
            print("Expiry", held, flush=True)
            g.key("ctrl", "s")
        message = "Not saved. ^S to retry." if case in REFUSED else "Saved r2 durable. Unsaved edits."
        left[-6:] = editor_rows("my new base", column=7, status=message)
        g.verify_pair("checked", 0, left, right, timeout=5)
        if case in RECOVERY:
            now = stats(g)
            assert (now[0] > held[0] or case == "late") and now[1] == held[1]
            assert now[2] == held[2]+int(case not in REFUSED), (held, now)
            print("After Ctrl+S", now, flush=True)
            if case == "late":
                old_slot, first = request_slot(folder/"first")
                new_slot, second = request_slot(folder/"second")
                print("Request slot and generation", old_slot, first, new_slot, second, flush=True)
                assert old_slot == new_slot and first < second
        else:
            assert generation(read, kernel) == old
    if case == "retry":
        # The draft is still open and the driver works again. One more
        # ordinary save must publish all of it through the replacement.
        g.save_and_quit()
        left[-6:] = ["saved revision 2 (durable)", PROMPT]
        g.verify_pair("retried", 0, left, right, timeout=5)
        done = stats(g)
        print("After the second save", now, done, flush=True)
        assert done[1] > now[1] and done[2] > now[2] and generation(read, kernel) == new
        g.type("reboot\n")
        g.lines = [BANNER, PROMPT]
        g.verify("boot", timeout=25)
        g.submit("disk", f"read @{NOTE}", "my new base")
        g.type("shutdown\n")
        return token
    g.key("ctrl", "k")
    left[-6:] = picker_rows("@projects/note-copy.txt")
    g.verify_pair("picker", 0, left, right)
    g.type("@temporary/rescue\n")
    g.quit_copy("rescue", left, "@temporary/rescue", "my new base", 7, pane=0, volatile=True)
    left[-2:] = ["Save As > @temporary/rescue", "saved revision 1 (volatile)", PROMPT]
    g.verify_pair("rescued", 0, left, right)
    g.type("read @temporary/rescue\n")
    left[-1] += "read @temporary/rescue"
    left[:] = (left + ["my new base", PROMPT])[-8:]
    g.verify_pair("rescue-text", 0, left, right)
    if case in RECOVERY:
        reopen(g, read, kernel, left, right, case, before, new)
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
        report_kit(base)
        for case in cases:
            assert case in CASES
            print("Starting", case, flush=True)
            folder = root/case
            folder.mkdir()
            for name in ("boot.img", "volume-0.img"):
                copy_image(base/name, folder/name)
            disk = folder/"volume-0.img"
            start = before
            if case == "pages":
                append(Volume(disk), "projects/large", LARGE)
                start = stored(disk)
            profile = flags(FUNCTIONAL, paired=True, headless=True)
            profile = [arg.replace("file=volume-0.img", f"file={disk}") for arg in profile]
            if case in REFUSED:
                profile = publication_fault(folder, profile, Volume(disk), False)
            events = []
            with monitor(events=events) as (qmp, execute), (BUILD/f"recovery-{case}.log").open("wb") as log:
                cmd = [os.environ["QEMU"], *recorded_drive(profile, folder/"boot.img"), *qmp, "-gdb", "unix:debug,server=on,wait=off"]
                if case in WAKE + ("driver-irq",):
                    cmd += ["-trace", "apic_deliver_irq", "-trace", "virtio_blk_req_complete", "-msg", "timestamp=on"]
                with subprocess.Popen(cmd, cwd=folder, stdout=log, stderr=subprocess.STDOUT) as vm:
                    try:
                        g = Grid(during_debug(execute), "recovery-"+case)
                        verify_accel(execute, FUNCTIONAL)
                        token = journey(g, folder, images, case, start)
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
            if case == "retry":
                # A new attempt has its own token. The first left no trace.
                check_saved(start, after, b"my new base")
                assert token != after["token"]
            elif case not in UNPUBLISHED:
                check_saved(start, after)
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
