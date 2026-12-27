"""Exercise the paired kit with disposable media and a private QEMU debugger.

The driver and kernel are the shipped, stripped programs. Resolve breakpoints
from the same objects, checking that relinking leaves loadable bytes intact.
"""
from contextlib import contextmanager
from dataclasses import dataclass
from hashlib import sha256
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
import time

from regression_timeline import phase as report_phase
from fixture_io import scratch
from bundle import BUILD
from mvp import PAIRED_BUILD
from mvp_vm import FUNCTIONAL, boot_channel, flags, paired_inputs, select_profile
from test_display import monitor, verify_accel
from test_grid import Grid
from test_mvp import report_kit
from test_compute import check_saved, overlap, prepare, stored
from test import Serial, recorded_drive


# Both readers must still be asleep after the host has obtained a full
# prompt frame and sent the early keys. Leave room for slow screendumps.
READER_HOLD_SECONDS = 8


def symbols(folder, name):
    kernel = name == "kernel"
    elf = folder / name
    subprocess.run(["ld.lld", "-nostdlib", "-static", "--wrap=memcpy", "-T",
                    "arch/x86_64/kernel.ld" if kernel else "arch/x86_64/user.ld",
                    "-o", elf, PAIRED_BUILD / (name+".o"),
                    BUILD / ("cpu.o" if kernel else "syscall.o"), BUILD / "memcpy.o"], check=True)
    binaries = []
    for source in (elf, PAIRED_BUILD / (name+".elf")):
        subprocess.run(["objcopy", "-O", "binary", source, folder/"flat"], check=True)
        binaries.append((folder/"flat").read_bytes())
    assert binaries[0] == binaries[1]
    return {label: int(address, 16) for address, _, label in
            (line.split() for line in subprocess.check_output(["nm", elf], text=True).splitlines())}


def inject(folder, name, kernel, display, init, keyboard, shell, grid, filesystem):
    # Hardware breakpoints only. Stop first at kernel handoff so no
    # firmware use of the same virtual addresses can trigger a fault.
    commands = ["set architecture i386:x86-64", "set confirm off", "set pagination off",
                "target remote debug", f"thbreak *{kernel['kernel_main']}", "continue"]

    def check(expr):
        commands.extend([f"if !({expr})", f'echo Failed: {expr}\\n', "quit 2", "end"])

    def stop(address, condition="1"):
        commands.extend([f"thbreak *{address} if {condition}", "continue"])
        check(f"$pc == {address}")

    def enter():
        # Reach the kernel before any other task can run. QEMU holds
        # interrupts during a step and the kernel keeps them off. With a
        # plain continue, a pending tick can take another task past its
        # stop while that stop is not armed yet.
        commands.extend(["while ($cs & 3) == 3", "stepi", "end"])
        check("($eflags & 0x200) == 0")

    def fault():
        commands.append("set $pc = 0")
        enter()
        stop(kernel["trap"], "*(long long*)($rdi+120) == 14 && *(long long*)($rdi+136) == 0")

    def delay(seconds=3):
        # Substitute SLEEP_TICK and extend the sleep before the scheduler
        # scans. A pending IRQ must not end it.
        commands.extend(["set $rdi = 13", f"set $task = {kernel['kernel::tasks']} + "
                         f"3424 * *(long long*){kernel['kernel::current']}"])
        enter()
        stop(kernel["kernel::dispatch"], "*(long long*)($task+728) == 6")
        commands.append(f"set {{long long}}($task+3408) += {seconds*1_000_000_000}")

    check("*(unsigned long long*)$rdi == 0x4f44494e4f533031")
    if name in ("ecam", "root"):
        check("*(unsigned long long*)($rdi+736) != 0")
        commands.append(f"set {{unsigned long long}}($rdi+736) = {0 if name == 'ecam' else 0x10000000}")
    elif name in ("short-dma", "short-pair"):
        stop(init["invoke"], "*(unsigned int*)0x401ff020 == 0x74696e69 && $rdi == 28 && $rdx == 8")
        # One reachable page short for the GPU alone, or for the whole
        # set. All ordinary RAM and every entry on the stack remain intact.
        check(f"*(long long*){kernel['kernel::unissued']} >= 4120")
        cap = 4103 if name == "short-dma" else 4119
        commands.append(f"set {{long long}}{kernel['kernel::unissued']} = {cap}")
    elif name in ("short-keyboard", "reserved-keyboard"):
        # Withhold general frames at primary keyboard attachment. Only
        # the configuration with the retained task budget can finish on
        # its own protected pages. Return general capacity after ATTACH.
        caller = "*(unsigned int*)0x401ff020 == 0x74696e69"
        stop(init["invoke"], f"{caller} && $rdi == 28 && $rdx == 9 && $rcx == 0")
        free, held = (f"*(long long*){kernel['kernel::'+n]}" for n in ("free_count", "held_frames"))
        commands.append(f"set $spare = {free} - {held}")
        check("$spare > 0")
        commands.append(f"set {{long long}}{kernel['kernel::held_frames']} += $spare")
        stop(init["invoke"], caller)
        commands.append(f"set {{long long}}{kernel['kernel::held_frames']} -= $spare")
    elif name == "bad-map":
        # Fail closed on a partial descriptor, before accepting frames.
        check("*(unsigned long long*)($rdi+24) > 40")
        commands.append("set {unsigned long long}($rdi+24) -= 1")
    elif name == "version":
        commands.append("set {unsigned long long}($rdi+8) = 0x100000016")
    elif name in ("missing", "frozen"):
        # abi.Boot.pm_timer. Port 0x3f8 reads a constant with no UART.
        check("*(unsigned int*)($rdi+744) != 0")
        commands.append(f"set {{unsigned int}}($rdi+744) = {0 if name == 'missing' else 0x3f8}")
    elif name == "masked":
        # The debugger has no CPU-local APIC mapping. Skip only the
        # unmask store. Leave the actual count programming and timer intact.
        code = subprocess.check_output(["objdump", "-d", "-Mintel", "--no-show-raw-insn",
                                        folder/"kernel"], text=True)
        (site, resume), = re.findall(r"([0-9a-f]+):\s+mov\s+DWORD PTR ds:0x30000320,0x20\n\s*([0-9a-f]+):", code)
        stop(int(site, 16))
        commands.append(f"set $pc = 0x{resume}")
    elif name == "storage":
        # Schedule both holds in either order. Let the original provider mount
        # first so even a stalled recovery would have positive disk counters.
        stop(kernel["kernel::bootstrap"])
        reply = "(*(unsigned long long*)0x401ff020 == 0x79616c70736964 && $rdi == 4 && $rsi == 0)"
        # Only the service loop waits forever. Disk I/O uses timed waits.
        label = int.from_bytes(b"persiste", "little")
        wait = f"(*(unsigned long long*)0x401ff020 == {label} && $rdi == 17 && $rdx == -1)"

        def hold_provider():
            delay(5)
            # Exit on wake, after the display probe deadline. Init must
            # collect and relaunch the provider through its ordinary path.
            check("*(long long*)($task+656)%4 == 3")
            commands.append("set {long long}($task+648) = 0")

        commands.extend([f"hbreak *{display['invoke']} if {reply}", f"hbreak *{filesystem['invoke']} if {wait}",
                         "continue", "delete breakpoints", f"if {reply}"])
        check("*(unsigned short*)0x48012002 == 5")
        delay()
        stop(filesystem["invoke"], wait)
        hold_provider()
        commands.append("else")
        check(wait)
        hold_provider()
        stop(display["invoke"], reply)
        check("*(unsigned short*)0x48012002 == 5")
        delay()
        commands.append("end")
    elif name == "slow-reader":
        # Hold both shells after printing the prompt. Let the real scene
        # finish focus and scanout. Resume at the original READ on wake.
        stop(kernel["kernel::bootstrap"])
        # A shell that wakes repeats the same READ. It is not the other one.
        commands.append("set $first = 0")
        current = f"{kernel['kernel::tasks']} + 3424 * *(long long*){kernel['kernel::current']}"
        for held in range(2):
            stop(shell["invoke"], "*(unsigned long long*)0x401ff020 == 0x6c6c656873 && $rdi == 2 && "
                 f"*(long long*)0x401fe000 == 1 && *(long long*)0x401fe008 == 1 && {current} != $first")
            check("$rdx == 0 && $rcx == 1 && $r8 == 0")
            commands.append("set $input = $rsi")
            delay(READER_HOLD_SECONDS)
            check("*(long long*)($task+656)%4 == 3")
            commands.extend(["set {long long}($task+592) = 2", "set {long long}($task+584) = $input",
                             "set {long long}($task+600) = 0", "set {long long}($task+608) = 1",
                             f"set {{long long}}($task+648) = {shell['invoke']}"])
            if not held:
                commands.append("set $first = $task")
        # Both must be asleep together, not one after the other.
        check("*(long long*)($first+728) == 6")
    elif name == "desktop-stop":
        stop(kernel["kernel::bootstrap"])
        for label in [b"desktop"] + [b"desktop-"]*3:
            stop(grid["invoke"], f"*(unsigned long long*)0x401ff020 == {int.from_bytes(label, 'little')}")
            fault()
    else:
        stop(kernel["kernel::bootstrap"])
        # Startup.label is private to each task. Only intercept the display.
        owner = "*(unsigned long long*)0x401ff020 == 0x79616c70736964"
        stop(display["display::command"], owner)
        queue = display["display::queue"]
        check(f"*(unsigned short*){queue+8} == 0")
        if name == "key-crash":
            # First stream reset after admission, before input activation.
            stop(keyboard["invoke"], "$rdi == 4 && $rsi > 0 && *(unsigned long long*)0x401ff020 == 0x6472616f6279656b")
            check(f"*(unsigned char*){kernel['kernel::admission_reported']} == 1")
            fault()
        elif name in ("reply-crash", "serial-crash", "key-reply"):
            # The reply survives its owner. Stop on return from REPLY,
            # then verify the exact refusal at the attempted commit.
            driver = display if name != "key-reply" else keyboard
            if driver is keyboard:
                owner = "*(unsigned long long*)0x401ff020 == 0x6472616f6279656b"
            stop(driver["invoke"], f"$rdi == 4 && $rsi == 0 && {owner}")
            # Verify publication at the dispatch boundary. Init can
            # otherwise run before the replying driver returns to user mode.
            stop(kernel["trap"], f"*(long long*)($rdi+120) == 128 && *(long long*)($rdi+112) == 4 && {owner}")
            stop(kernel["kernel::dispatch"])
            commands.append(f"set $driver = {kernel['kernel::tasks']} + 3424 * *(long long*){kernel['kernel::current']}")
            check("*(long long*)($driver+624) == 0")
            check(f"*(long long*)($driver+648) == {driver['invoke']+17}")
            if driver is display:
                check("*(unsigned short*)0x48012002 == 5")
                check(f"*(unsigned long long*){kernel['kernel::pci_claim']+16+24*9} == 0")
            # Allow init to finish collecting the real probe reply. Delaying
            # an arbitrary syscall here can interfere with the probe deadline.
            # If init wins the race to admission, park it only at BOOT_STATUS.
            caller = "*(unsigned int*)0x401ff020 == 0x74696e69"
            report = f"$rdi == 0x425301 && {caller}"
            commands.extend([f"hbreak *{driver['invoke']+17} if {owner}", f"hbreak *{init['invoke']} if {report}",
                             "continue", "delete breakpoints", f"if {caller}"])
            check("$rdx == 0xba && $rcx > 0 && $r8 > 0 && $rcx != $r8")
            # The syscall wrapper preserves R8. Resume the original call.
            for reg in ("rdi", "rsi", "rdx", "rcx", "rip"):
                commands.append(f"set $saved_{reg} = ${reg}")
            delay(1)
            for reg, offset in zip(("rdi", "rsi", "rdx", "rcx", "rip"), (592, 584, 600, 608, 648)):
                commands.append(f"set {{long long}}($task+{offset}) = $saved_{reg}")
            stop(driver["invoke"]+17, owner)
            commands.append("end")
            check(f"$pc == {driver['invoke']+17} && $rax == 0 && {owner}")
            fault()
            stop(init["invoke"], report)
            check("$rdx == 0xba && $rcx > 0 && $r8 > 0 && $rcx != $r8")
            stop(init["invoke"]+17, caller)
            check(f"$rax == 0x{CASES[name]}")
            check(f"*(unsigned char*){kernel['kernel::admission_reported']} == 0")
        elif name == "first-transfer":
            stop(display["display::command"], f"{owner} && *(unsigned short*)0x48012002 == 5")
            check("*(unsigned short*)0x48012002 == 5")
            check(f"*(unsigned char*){kernel['kernel::admission_reported']} == 1")
            fault()
        elif name == "late":
            # Move the already submitted probe deadline to the reply edge.
            # Verify a real successful reply alongside expiry, then refusal.
            # A timer can run between user invoke and INT 0x80. Stop
            # with interrupts masked, after REPLY and before scan_waits.
            stop(kernel["trap"], f"*(long long*)($rdi+120) == 128 && *(long long*)($rdi+112) == 4 && {owner}")
            stop(kernel["kernel::dispatch"])
            root = kernel["kernel::tasks"]
            caller = "*(unsigned int*)0x401ff020 == 0x74696e69"
            commands.append(f"if *(long long*){root+728} == 7")
            commands.append(f"set {{long long}}{root+3408} = 1")
            commands.append("else")
            # A quick service can run before init enters WAIT_ANY.
            check(f"*(long long*){root+728} == 2")
            stop(init["invoke"], f"$rdi == 17 && $r8 == 1 && {caller}")
            commands.extend(["set $rdx = 0", "end"])
            stop(init["invoke"], f"$rdi == 39 && {caller}")
            check("$rdx == 1 && *(long long*)0x401feeb8 != 0 && *(long long*)0x401feec8 == 1")
            commands.append("set $return_pc = *(unsigned long long*)$rsp")
            stop("$return_pc", caller)
            check("$rax == 0 && *(long long*)0x401feea8 == 1 && *(long long*)0x401feeb0 == 0")
        elif name in ("unread", "accepted", "key-delay"):
            op = 3 if name == "unread" else 4
            if name == "key-delay":
                stop(keyboard["invoke"], f"$rdi == {op} && *(long long*)0x401ff020 == 0x6472616f6279656b")
            else:
                stop(display["invoke"], f"$rdi == {op} && {owner}")
                check("*(unsigned short*)0x48012002 == 5")
            # Stall before receive or before replying to the accepted probe.
            delay()
        else:
            # Defer the doorbell to WAIT_ANY so the first used-index sample
            # always sees an empty slot. Leave it unrung for the incomplete
            # case. Otherwise ask the real device to suppress the interrupt.
            commands.extend([f"set $bell = *(unsigned long long*){queue}",
                             f"set {{unsigned long long}}{queue} = 0x48011ff0"])
            stop(display["invoke"], f"$rdi == 17 && {owner}")
            check("*(unsigned short*)0x48011002 == 1 && *(unsigned short*)0x48012002 == 0")
            commands.append(f"set {{unsigned long long}}{queue} = $bell")
            commands.append("set $after = *(unsigned long long*)$rsp")
            commands.append(f"set $task = {kernel['kernel::tasks']} + "
                            f"3424 * *(long long*){kernel['kernel::current']}")
            stop(kernel["kernel::dispatch"], "*(long long*)($task+728) == 7")
            if name != "incomplete":
                commands.extend(["set {unsigned short}0x48011000 = 1", "set {unsigned short}$bell = 0"])
            # Check the actual return from the wait before user code reads it.
            stop("$after", owner)
            check("*(long long*)0x401feeb8 == 0 && *(long long*)0x401feec0 == 0 && *(long long*)0x401feec8 == 1")
            check(f"*(unsigned short*)0x48012002 == {int(name != 'incomplete')}")
            commands.append("set {unsigned short}0x48011000 = 0")
            if name == "stale":
                check("*(long long*)0x48014008 == 1")
                commands.append("set {long long}0x48014008 = 0")
    commands.extend(["detach", "quit"])
    (folder/"fault.gdb").write_text("\n".join(commands)+"\n")
    result = subprocess.run(["gdb", "-nx", "-q", "-batch", "-x", "fault.gdb"], cwd=folder,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=25)
    if result.returncode:
        raise AssertionError(result.stdout)
    print("Injected", name, flush=True)


@contextmanager
def machine(folder, name, images, notices, stages, ram=None, media=None):
    profile = flags(FUNCTIONAL, paired=True, headless=True)
    if media:
        media(profile)
    if ram:
        profile[profile.index("-m")+1] = ram
    if name == "scarce":
        profile[profile.index("-m")+1] = "56M"
    if name in MASKS:
        profile[profile.index("max")] = f"max,-{name}"
    if name == "apic":
        # Root ports require MSI-X in QEMU, so this CPU cannot even
        # reach firmware with the standby branches attached. Keep both
        # primary devices and require the same guest CPU refusal.
        inputs = paired_inputs()
        at = profile.index(inputs[1]) - 1
        assert profile[at:at+len(inputs)] == inputs
        del profile[at+2:at+len(inputs)]
    if name in ("keyboard", "serial"):
        at = profile.index(next(arg for arg in profile if arg.startswith("virtio-keyboard")))
        del profile[at-1:at+1]
    if name == "short-keyboard":
        at, = [i for i, value in enumerate(profile)
               if value.startswith("virtio-keyboard-pci") and "bus=keys," in value]
        assert profile[at-1] == "-device"
        del profile[at-1:at+1]
    if name in ("serial", "serial-crash"):
        profile[profile.index("-serial")+1] = "stdio"
    debug = images and name not in MASKS and name not in ("keyboard", "serial", "scarce")
    if debug:
        profile += ["-S", "-gdb", "unix:debug,server=on,wait=off"]
    with monitor() as (qmp, execute), boot_channel(notices.append, observe=stages.append) as channel, \
            (BUILD/f"boot-{name}.log").open("wb") as log:
        cmd = [os.environ["QEMU"], *recorded_drive(profile, folder/"boot.img"), *channel, *qmp]
        with subprocess.Popen(cmd, cwd=folder, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log) as vm:
            try:
                g = Grid(execute, "boot-"+name, single=False)
                verify_accel(execute, FUNCTIONAL)
                if debug:
                    inject(folder, name, *images)
                yield g, vm, Serial(vm, log)
            finally:
                if vm.poll() is None:
                    vm.kill()


# These offsets are checked against the paired structures by boot_layout.
def memory(g, folder, address, size, *, physical=False):
    with scratch(folder, size) as path:
        g.execute("pmemsave" if physical else "memsave", val=address, size=size, filename=str(path))
        raw = path.read_bytes()
    assert len(raw) == size
    return raw


def tasks(read, kernel):
    data = read(kernel["kernel::tasks"], 32*3424)
    for slot in range(32):
        task = data[slot*3424:(slot+1)*3424]
        if struct.unpack_from("<Q", task, 728)[0]:
            yield task[3088:3120].rstrip(b"\0").decode(), task


def worker_sample(g, read, kernel):
    for _ in range(20):
        g.execute("stop")
        try:
            table = dict(tasks(read, kernel))
            assert "compute" in table, list(table)
            task = table["compute"]
            vector, _, pc, cs = struct.unpack_from("<4Q", task, 512+15*8)
            if vector == 32 and cs & 3 == 3:
                count, = struct.unpack_from("<Q", task, 3064)
                print(f"Timer interrupted compute at {pc:#x}, exhausted turns {count}", flush=True)
                return count
        finally:
            g.execute("cont")
        time.sleep(.01)
    raise AssertionError("no user-mode timer interrupt sampled in compute")


def block_completions(read, devices):
    block, = struct.unpack_from("<Q", devices, 16)
    used, = struct.unpack("<Q", read(block+256+16, 8, physical=True))
    return struct.unpack("<H", read(used+2, 2, physical=True))[0]


@dataclass(frozen=True)
class StorageSample:
    generation: int
    state: int
    due_ns: int
    completions: int
    read_bytes: int

    def recovered_since(self, old):
        return (self.state == 7 and self.due_ns == -1 and self.generation > old.generation and
                self.completions > old.completions and self.read_bytes > old.read_bytes)


def check_storage_recovery(g, read, kernel):
    # Init reuses both slots for persistent (PROVIDER_KEY + 0). Follow its
    # handle generation across collection and replacement in that same slot.
    def sample():
        g.execute("stop")
        try:
            reservations = read(kernel["kernel::reservations"], 32*32)
            (index, slot), = [(i, slot) for i, (key, _, _, slot) in
                              enumerate(struct.iter_unpack("<4Q", reservations)) if key == 9]
            assert 0 < slot < 32
            root = kernel["kernel::tasks"]
            generation, = struct.unpack("<Q", read(root+2016+8*slot, 8))
            task = read(root+3424*index, 3424)
            if task[728] in (6, 7):
                assert task[3088:3120].rstrip(b"\0") == b"persistent"
            count = block_completions(read, read(kernel["kernel::devices"], 104))
            stats, = [d["stats"] for d in g.execute("query-blockstats") if d["device"] == "data0"]
            assert stats["wr_bytes"] == 0, stats
            due, = struct.unpack_from("<q", task, 3408)
            return (index, slot), StorageSample(generation, task[728], due, count, stats["rd_bytes"])
        finally:
            g.execute("cont")

    slots, before = sample()
    assert before.state == 6 and before.completions > 0 and before.read_bytes > 0, before
    g.type("\nwrite @projects/new.txt wrong\n")
    same, held = sample()
    assert same == slots and held == before and not held.recovered_since(before), (before, held)
    print("Storage held at B8", slots, held, flush=True)
    current = held
    end = time.monotonic()+8
    while time.monotonic() < end:
        time.sleep(.15)
        same, current = sample()
        assert same == slots, (slots, same)
        if current.recovered_since(before):
            print("Storage replaced after B8", current, flush=True)
            return
    raise AssertionError(("no storage recovery after B8", before, current))


def check_withheld(read, kernel, pinned, *, detached=False):
    """No quarantined page may be available for another allocation."""
    count, = struct.unpack("<Q", read(kernel["kernel::free_count"], 8))
    name = "kernel::free_list"
    if name in kernel:
        stack, capacity = struct.unpack("<QQ", read(kernel[name], 16))
    else:
        # The optimizer may split a slice into two independent globals.
        stack, capacity = (struct.unpack("<Q", read(kernel[f"{name}.{i}"], 8))[0]
                           for i in range(2))
    assert 0 < count <= capacity

    # Reproduce alloc's pop order without modifying the stack. Only the top
    # of a returned object leaf is valid. Its low bits count data frames.
    # Boot refusal and disk recovery still require a plain stack.
    mask = 0x000f_ffff_ffff_f000
    end = count
    while end:
        n = min(65536, end)
        first = end-n
        free = struct.unpack(f"<{n}Q", read(stack+first*8, n*8))
        while end > first:
            end -= 1
            top = free[end-first]
            frame, pages = top & mask, top & 4095
            assert frame and frame not in pinned and top == frame + pages
            if pages:
                assert detached and pages <= min(512, end)
                entries = struct.unpack(f"<{pages}Q", read(frame, pages*8, physical=True))
                assert all(p & 1 and p & mask and (p & mask) not in pinned for p in entries)
                end -= pages


def display_pages(read, info):
    grant = read(info, 4096, physical=True)
    pinned = {info, *struct.unpack_from("<8Q", grant, 256)}
    runs, = struct.unpack_from("<I", grant, 340)
    for i in range(runs):
        base, size = struct.unpack_from("<QI", grant, 344+16*i)
        pinned.update(range(base, base+size, 4096))
    assert len(pinned) == 4105 and 0 not in pinned
    return pinned


def refused(g, read, kernel, code, name):
    # Give any pending probes or spurious input a chance to wake a task.
    if code in ("B1", "BC", "B2"):
        return  # Loader refused before kernel entry.
    held_keyboard = name in ("key-delay", "reply-crash", "key-reply")
    if held_keyboard:
        g.type("\nwrite @projects/new.txt wrong\n")
    for _ in range(2):
        if name != "keyboard":  # QEMU has no input handler without the device.
            g.key("a")
        time.sleep(.4)
        registers = g.execute("human-monitor-command", **{"command-line": "info registers"})
        assert "HLT=1" in registers, registers
        for reg, mask in (("CR0", 1 << 16), ("CR4", 0x600), ("EFER", 1 << 11)):
            actual = int(re.search(fr"{reg}=([0-9a-fA-F]+)", registers)[1], 16)
            assert actual & mask == mask, (reg, actual)
    g.execute("stop")
    live = sorted(label for label, _ in tasks(read, kernel))
    if code in ("B4", "B5", "C5", "C6", "C7"):
        assert not live, live
        return
    assert live == ["block", "hwcoord", "init", "persistent", "temporary"], live
    # Only the running services keep a share. The desktop's holds and every
    # setup hold must have been returned.
    reservations = {key: held for key, _, held, _ in
                    struct.iter_unpack("<4Q", read(kernel["kernel::reservations"], 32*32)) if key}
    assert reservations.keys() == {9, 12, 17}, reservations
    assert struct.unpack("<Q", read(kernel["kernel::held_frames"], 8))[0] == sum(reservations.values()), reservations
    assert read(kernel["kernel::paired_hold"], 32) == bytes(32)
    withheld = name in ("short-dma", "short-pair") or name.startswith("ram-")
    claim = read(kernel["kernel::pci_claim"], 304)
    for slot in (8, 9):
        driver, quarantined = struct.unpack_from("<QB", claim, 8+24*slot+8)
        assert driver == 0 and quarantined == ((slot == 8 and not withheld) or held_keyboard), (slot, driver, quarantined)
    devices = read(kernel["kernel::devices"], 6*120)
    # Ordinary idle refusals may have completed all their I/O before refusal.
    reads = block_completions(read, devices)
    assert reads > 0
    gpu = devices[4*120:5*120]
    assert not any(gpu[92:96]) and gpu[100] == 0
    if withheld:
        assert not any(gpu)
        if name.startswith("short-"):
            remaining, = struct.unpack("<Q", read(kernel["kernel::unissued"], 8))
            assert remaining == (4103 if name == "short-dma" else 4119)-8  # Only the working disk received a queue.
        print("GPU withheld before issue, storage served", reads, "completions")
        return
    info, = struct.unpack_from("<Q", gpu, 16)
    pinned = display_pages(read, info)
    if held_keyboard:
        keys = devices[3*120:4*120]
        assert not any(keys[92:96]) and keys[100] == 0
        info, = struct.unpack_from("<Q", keys, 16)
        pinned.update([info, *struct.unpack("<8Q", read(info+256, 64, physical=True))])
        assert len(pinned) == 4114 and 0 not in pinned
    check_withheld(read, kernel, pinned)
    print(f"Idle, {reads} block completions, {len(pinned)} pages quarantined, tasks {live}")


MASKS = {"nx": "B1", "tsc": "BC", "msr": "BC", "apic": "BC"}
CASES = {**MASKS, "scarce": "B2", "ecam": "C5", "root": "C6", "version": "C7", "bad-map": "C7",
         "short-dma": "CE", "short-pair": "CE", "short-keyboard": "CE", "reserved-keyboard": None,
         "missing": "B4", "frozen": "B4", "masked": "B5",
         "incomplete": "B7", "stale": "B7", "unread": "B8", "accepted": "B8",
         "late": "B8", "keyboard": "B9", "key-delay": "B9", "serial": "B9",
         "reply-crash": "B7", "serial-crash": "B7", "key-reply": "B9",
         "first-transfer": "BE", "key-crash": "BF", "desktop-stop": "C0",
         "storage": "B8", "slow-reader": None, "lost": None}

# What each device or memory refusal tells the user to look at. A notice
# must not send them to another part.
SUBJECT = {"CE": "usable memory", "B7": "Virtio GPU", "B8": "GPU interrupts", "B9": "Virtio keyboard"}


def main(names):
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        folder = Path(tmp).resolve()
        before, package, boot_hash = prepare(folder)
        disk = folder/"volume-0.img"
        print(f"Kit boot {boot_hash.hex()}, prepared disk {sha256(disk.read_bytes()).hexdigest()}", flush=True)
        report_kit(folder)
        images = [symbols(folder, name) for name in
                  ("kernel", "display", "init", "keyboard", "shell", "grid", "filesystem")]
        kernel = images[0]
        for name in names:
            report_phase("boot "+name)
            code = CASES[name]
            notices, stages = [], []
            old = sha256(disk.read_bytes()).digest()
            start = time.monotonic()
            with machine(folder, name, images, notices, stages) as (g, vm, serial):
                def read(address, size, *, physical=False):
                    return memory(g, folder, address, size, physical=physical)

                if not code:
                    g.verify("boot")
                    if name == "slow-reader":
                        def check_readers():
                            states = [t[728] for label, t in tasks(read, kernel) if label == "shell"]
                            assert states == [6, 6] and stages == [0xb0, 0xb3, 0xb6, 0xba], (states, stages)

                        check_readers()
                        g.type("abc")
                        check_readers()
                        g.verify("early-input", timeout=2)
                        check_readers()
                    end = time.monotonic() + (READER_HOLD_SECONDS+4 if name == "slow-reader" else 6)
                    while 0xbd not in stages and time.monotonic() < end:
                        time.sleep(.02)
                    assert stages == [0xb0, 0xb3, 0xb6, 0xba, 0xbd], stages
                    if name == "reserved-keyboard":
                        assert any(read(kernel["kernel::key_hold"], 8))
                        g.submit("ready", "echo protected", "protected")
                    elif name == "slow-reader":
                        g.submit("fresh", "echo live", "live")
                    else:
                        samples = []
                        overlap(g, before["volume"], before["object"], package,
                                lambda: samples.append(worker_sample(g, read, kernel)))
                        assert samples[1] > samples[0], samples
                    g.type("shutdown\n")
                    assert vm.wait(timeout=15) == 0
                    assert not notices, notices
                else:
                    end = time.monotonic()+12
                    while not notices and time.monotonic() < end:
                        time.sleep(.05)
                    assert len(notices) == 1 and f"({code})" in notices[0], notices
                    if code in SUBJECT:
                        assert [c for c, subject in SUBJECT.items() if subject in notices[0]] == [code], notices
                    print(f"After {time.monotonic()-start:.3f}s including firmware and injection", notices[0], flush=True)
                    if code in ("BE", "BF", "C0"):
                        g.type("\nwrite @projects/new.txt wrong\n")
                        time.sleep(.5)
                        if code != "C0":
                            claim = read(kernel["kernel::pci_claim"], 304)
                            slot = 8 if code == "BE" else 9
                            assert struct.unpack_from("<QB", claim, 8+24*slot+8) == (0, 1)
                    elif name in ("serial", "serial-crash"):
                        serial.prompt()
                        serial.command("echo serial", "serial\r\n")
                        serial.command("read @projects/note.txt", "base\r\n")
                    else:
                        if name == "storage":
                            check_storage_recovery(g, read, kernel)
                        refused(g, read, kernel, code, name)
            expected = [0xb0]
            if code not in ("B1", "BC", "B2"):
                expected.append(0xb3)
                if code not in ("B4", "B5", "C5", "C6", "C7"):
                    expected.append(0xb6)
            if not code or code in ("BE", "BF", "C0"):
                expected.append(0xba)
            expected.append(int(code, 16) if code else 0xbd)
            if not code:
                # The kernel's last word names each end that Zosimos chose itself.
                expected = [*expected, 0xd4, *expected, 0xd3] if name == "lost" else [*expected, 0xd3]
            assert stages == expected, stages
            if name != "lost":
                assert sha256(disk.read_bytes()).digest() == old
            else:
                check_saved(before, stored(disk))
            assert sha256((folder/"boot.img").read_bytes()).digest() == boot_hash
            print("PASS boot", name, flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with assertions enabled")
    select_profile(FUNCTIONAL)
    main(sys.argv[1:] or CASES)
