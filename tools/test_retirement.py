"""Observe real keyboard, tablet and GPU interrupts on both sides of driver exit."""
from hashlib import sha256
import json
from pathlib import Path
import re
import struct
import subprocess
import tempfile
import time
import zipfile

from bundle import BUILD
from mvp import ARCHIVE
from mvp_vm import FUNCTIONAL, INTERACTIVE, OUTPUT_STOPPED, select_profile
from provision import settle
from regression_timeline import phase
from storage import exclusive
from test_boot import check_withheld, display_pages, memory, symbols, tasks
from test_grid import BANNER, PROMPT, editor_rows, move_pointer
from test_hardware_move import A, profile
from test_input_recovery import exit_on_reply, keyboard_replacement, pointer_replacement
from test_mvp import extract_kit, report_kit
from test_offline import machine
from test_recovery import Schedule, label, stats
from test_system import button, guest
from volume import Volume


class Interrupt:
    def __init__(self, role):
        self.role = role
        self.index, self.slot = {"keyboard": (3, 9), "display": (4, 8), "pointer": (5, 11)}[role]
        self.vector = 48+self.index

    def addresses(self, kernel):
        return kernel["kernel::devices"]+120*self.index, kernel["kernel::pci_claim"]+8+24*self.slot

    def record(self, plan, name):
        device, member = self.addresses(plan.images["kernel"])
        plan.commands += [f"dump binary memory {name}.device {device} {device+104}",
                          f"dump binary memory {name}.member {member} {member+24}",
                          f"echo APIC {name}\\n", "monitor info lapic", "echo APIC end\\n"]

    def delivery(self, plan, name):
        pc = plan.images["kernel"]["kernel::service_interrupt"]
        plan.commands += [f"thbreak *{pc} if $rdi == {self.vector}", "continue",
                          f"if $pc != {pc}", "quit 18", "end"]
        self.record(plan, name)
        plan.commands += ["set $back = *(unsigned long long*)$rsp", "thbreak *$back", "continue",
                          "if $pc != $back", "quit 19", "end"]
        self.record(plan, name+"-served")

    def control(self, plan):
        self.delivery(plan, "ordinary")

    def retirement(self, plan):
        k = plan.images["kernel"]
        _, member = self.addresses(k)
        if self.role != "display":
            plan.commands.append("shell touch observe-teardown")
        pc = k["kernel::dispatch"]
        plan.commands += [f"thbreak *{pc} if *(unsigned char*){member+16} == 1", "continue",
                          f"if $pc != {pc}", "quit 20", "end"]
        self.record(plan, "retired")
        self.delivery(plan, "late")

    def check(self, folder, earlier=""):
        notes = earlier+(folder/"gdb.log").read_text()

        def state(name):
            raw = (folder/(name+".device")).read_bytes()
            member = (folder/(name+".member")).read_bytes()
            section, = re.findall(rf"^APIC {name}$(.*?)^APIC end$", notes, re.M | re.S)
            def present(reg):
                line = re.search(rf"^{reg}\s+(.*)$", section, re.M)[1]
                return str(self.vector) in line.replace("(level)", "").split()
            driver, quarantine = struct.unpack_from("<QB", member, 8)
            assert raw[88] == 1  # Still charged, including after retirement.
            result = bool(driver), quarantine, any(raw[92:96]), raw[100], present("IRR"), present("ISR")
            print(name, *result, flush=True)
            return result

        print(self.role, self.vector, "driver quarantine route pending queued servicing", flush=True)
        assert state("ordinary") == (True, 0, True, 0, False, True)
        assert state("ordinary-served") == (True, 0, True, 1, False, False)
        if self.role == "display":
            live, quarantine, route, _, queued, serving = state("completed")
            assert (live, quarantine, route, queued, serving) == (True, 0, True, True, False)
        assert state("retired") == (False, 1, False, 0, True, False)
        assert state("late") == (False, 1, False, 0, False, True)
        assert state("late-served") == (False, 1, False, 0, False, False)
        for field in ("device", "member"):
            old = (folder/("retired."+field)).read_bytes()
            assert old == (folder/("late."+field)).read_bytes() == (folder/("late-served."+field)).read_bytes()

    def held(self, g, folder, kernel, pages):
        def read(address, length, *, physical=False):
            return memory(g, folder, address, length, physical=physical)
        # Take one consistent sample after the surviving work completes.
        g.execute("stop")
        try:
            device, member = self.addresses(kernel)
            assert read(device, 104) == (folder/"retired.device").read_bytes()
            assert read(member, 24) == (folder/"retired.member").read_bytes()
            check_withheld(read, kernel, pages, detached=True)
            print(self.role, len(pages), "pages still withheld", flush=True)
        finally:
            g.execute("cont")


class Release(Interrupt):
    def fixture(self, folder, kernel):
        plugin = folder/"retirement.so"
        flags = subprocess.check_output(["pkg-config", "--cflags", "glib-2.0"], text=True).split()
        subprocess.run(["cc", "-fPIC", "-shared", "-O2", "-Wall", *flags,
                        f"-DZOSIMOS_DETACH={kernel['kernel::detach']}ULL",
                        "tools/test_retirement_window.c", "-o", plugin], check=True)
        return ["-plugin", str(plugin)]

    def exit(self, g, folder, images):
        edge = (lambda down: g.edge(down, "ret")) if self.role == "keyboard" else (lambda down: button(g, down))

        def press_and_release():
            edge(True)
            end = time.monotonic()+3
            while not (folder/"in-teardown").exists():
                assert time.monotonic() < end, "missed driver exit"
                time.sleep(.001)
            edge(False)
            (folder/"release-sent").touch()

        exit_on_reply(folder, images, self.role, press_and_release, observation=self)
        self.check(folder)


def last_transfer(folder, images, irq):
    # Match the ordinary fenced TRANSFER_2D doorbell and wait_used's first
    # clock call. As in test_recovery, debugger steps choose when the guest
    # can take the interrupt. Neither the request nor the vector is synthetic.
    plan = Schedule(images)
    listing = subprocess.check_output(["objdump", "-d", "-Mintel", folder/"display"], text=True)
    command = listing.split("<display::command>:\n")[1].split("\n\n")[0]
    invoke = images["display"]["invoke"]
    # A TCG single-step stop can leave us on the final call rather than
    # inside it. Recognize just that instruction on the verified path.
    (bell, clock_call), = re.findall(
        r"^\s*([0-9a-f]+):.*mov\s+WORD PTR \[rax\],0x0\n.*mov\s+edi,0x20\n"
        rf"(?:.*\n){{4}}\s*([0-9a-f]+):.*\bcall\s+{invoke:x} <invoke>$", command, re.M)
    entry = images["kernel"]["isr128"]
    plan.commands += [f'thbreak *0x{bell} if {label("display")} && *(unsigned int*)0x48013000 == 0x105',
                      "continue", f"if $pc != 0x{bell}", "quit 21", "end",
                      "set $published = *(unsigned short*)0x48011002",
                      "if $published == *(unsigned short*)0x48012002", "quit 22", "end",
                      "stepi 7", f'if $pc == 0x{clock_call} && {label("display")} && $rdi == 32',
                      "stepi", "end",
                      f"if $pc != {invoke} || $rdi != 32 || *(unsigned short*)0x48012002 != $published",
                      "quit 23", "end"]
    irq.record(plan, "completed")
    # Same cooperative driver exit as exit_on_reply, at the clock call.
    plan.commands += ["set $rdi = 1", "stepi 6", f"if $pc != {entry}", "quit 24", "end"]
    irq.retirement(plan)
    return plan


def display_loss(folder):
    phase("late display completion during save")
    irq = Interrupt("display")
    images = {n: symbols(folder, n) for n in ("kernel", "display")}
    kernel = images["kernel"]
    path = "@projects/watch.txt"
    unseen = "@projects/unseen.txt"
    stages = []
    with machine(folder, "late-gpu", profile(A), debug=True, wait=False, stages=stages) as (g, vm):
        def read(address, length, *, physical=False):
            return memory(g, folder, address, length, physical=physical)

        def throttle(rate):
            g.execute("block_set_io_throttle", device="data0", bps=0, bps_rd=0, bps_wr=0,
                      iops=0, iops_rd=0, iops_wr=rate)

        # The driver can poll a completion before clearing its IRQ. Use
        # the first one to prove that a clear pending bit actually changes.
        control = Schedule(images)
        irq.control(control)
        with control.run(folder):
            pass
        (folder/"armed").unlink()
        earlier = (folder/"gdb.log").read_text()
        g.verify("boot")
        g.submit("prepare", f"write {path} base", "saved revision 1 (durable)")
        g.clear("clean")
        g.edit("editor", f"edit {path}", "base")
        g.type("new ")
        left = g.lines
        left[-6:] = editor_rows("new base", column=4)
        g.verify("edited")
        g.key("ctrl", "ret")
        right = [BANNER, PROMPT]
        g.verify_pair("second", 1, left, right)
        draft = f"write {unseen} sibling"
        g.type(draft)
        right[-1] += draft
        g.verify_pair("draft", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("return", 0, left, right)
        plan = last_transfer(folder, images, irq)
        throttle(4)
        start = stats(g)
        g.key("ctrl", "s")
        pending = left[:-6]+editor_rows("new base", column=4, status="Saving... You can keep editing.")
        g.verify_pair("publishing", 0, pending, right)
        with plan.run(folder):
            move_pointer(g, 300, 505)
        irq.check(folder, earlier)
        after = stats(g)
        throttle(0)
        deadline = time.monotonic()+5
        while True:
            done = stats(g)
            table = [(name, t[728]) for name, t in tasks(read, kernel)]
            if (OUTPUT_STOPPED in stages and done[2] == start[2]+2 and ("display", 8) in table and
                    table.count(("terminal", 7)) == table.count(("shell", 7)) == 2):
                break
            assert time.monotonic() < deadline, (table, start, after, done)
            time.sleep(.02)
        print("Disk before save, after retirement and after both flushes", start, after, done, flush=True)
        assert start[1] < after[1] < done[1]
        assert stages.index(INTERACTIVE) < stages.index(OUTPUT_STOPPED) and stages.count(OUTPUT_STOPPED) == 1
        assert all(name != "display" or state == 8 for name, state in table)
        device, _ = irq.addresses(kernel)
        info, = struct.unpack("<Q", read(device+16, 8))
        pages = display_pages(read, info)
        irq.held(g, folder, kernel, pages)
        # A keyboard-only host may still send keys to the virtual hardware.
        # Neither an attempted return nor a fresh save may act on a stale
        # picture. Exercise both the command line and the previous editor.
        g.key("f12")
        g.key("ctrl", "bracket_right")
        g.key("ret")
        g.key("ctrl", "bracket_right")
        g.key("x")
        g.key("ctrl", "s")
        time.sleep(.5)
        assert vm.poll() is None and stats(g)[1:] == done[1:]
    assert stages.count(OUTPUT_STOPPED) == 1
    with guest(folder, "late-gpu-reopen", A) as (g, vm):
        g.submit("read", f"read {path}", "new base")
        g.submit("unseen", f"read {unseen}", "not found", "Check names with ls or collections.")
        g.submit("visible", draft, "saved revision 1 (durable)")
        g.submit("confirmed", f"read {unseen}", "sibling")
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    print("PASS late display completion during save and cold read", flush=True)


def run():
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp).resolve()
        extract_kit(kit, folder)
        with exclusive(folder):
            settle(folder, json.loads((folder/"mounts.json").read_text()))
        boot, disk = folder/"boot.img", folder/"volume-0.img"
        digest = sha256(boot.read_bytes()).hexdigest()
        identity = Volume(disk).identity
        print(f"Boot SHA-256 {digest}, volume {identity}", flush=True)
        report_kit(folder)
        for name, journey in (("keyboard", keyboard_replacement), ("pointer", pointer_replacement)):
            journey(folder, observation=Release(name))
            for marker in ("in-teardown", "observe-teardown", "release-sent"):
                (folder/marker).unlink()
        display_loss(folder)
        assert sha256(boot.read_bytes()).hexdigest() == digest and Volume(disk).identity == identity


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with assertions enabled")
    run()
