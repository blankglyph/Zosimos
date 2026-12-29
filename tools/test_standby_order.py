"""Recover the keyboard with three controllers and both foreground commands in use."""
import argparse
from collections import Counter
from pathlib import Path
import struct
import tempfile

from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from storage import encode_drive
from test_boot import memory, symbols, tasks
from test_grid import PROMPT, editor_rows
from test_hardware_move import A, profile
from test_input_recovery import (delay_keyboard, exit_on_reply, headers, independent,
                                 input_resources, window_guest)
from test_lifecycle import stopped_frame
from test_offline import NOTE, machine, stored
from test_offline_functional import blocked_pair, install, sibling
from test_recovery import label
from test_shared import Kit, beside, check_saved, digest, nvme, virtio, without_data
from test_system import button, point_at
from volume import Volume, create


class PendingPointer:
    """Let the coordinator accept the consultation but delay its first answer."""

    def control(self, plan):
        pass

    def retirement(self, plan):
        plan.stop("hwcoord", "$rdi == 4 && $rsi == 0 && *(long long*)0x401fe000 == 0x534712")
        plan.delay(1.5)


class LateAnswer:
    """Require the original pointer answer to be abandoned after keyboard loss."""

    def control(self, plan):
        pass

    def retirement(self, plan):
        plan.stop("hwcoord", "$rdi == 4 && $rsi == 0 && *(long long*)0x401fe000 == 0x534712")
        # Immediately after int 0x80 in the linked invoke stub. The kernel
        # must reject this exact reply, before any later selection can count.
        pc = plan.images["hwcoord"]["invoke"] + 17
        plan.commands.extend([f"thbreak *{pc} if {label('hwcoord')}", "continue",
                              f"if $pc != {pc} || (long)$rax != -11", "quit 5", "end",
                              'printf "Pointer choice abandoned\\n"'])


def click(g):
    button(g, True)
    button(g, False)


def recover(g, folder, images, link, case):
    kernel = images["kernel"]

    def read(address, size):
        return memory(g, folder, address, size)

    def together(stage):
        sibling(read, kernel)
        table = Counter(name for name, _ in tasks(read, kernel))
        assert table["block"] == table["persistent"] == 3, table
        # Reserving both foreground commands leaves this layout on the fixed pair.
        assert table["renderer"] == 0, table
        print(case, stage, "two terminals, greet waiting, three controllers", flush=True)

    left, right = blocked_pair(g)
    link.cancel(1)
    together("before")
    pointer = input_resources(g, folder, kernel, 11)
    replaced_pointer = case in ("active", "pending", "stall")
    if replaced_pointer:
        point_at(g, "before-pointer", 1020, 505, console=True)
        delay = PendingPointer() if case == "pending" else None
        exit_on_reply(folder, images, "pointer", lambda: button(g, True), observation=delay)
        if delay:
            assert (folder/"delayed").is_file()
            button(g, False)
        else:
            headers(g, "invite", "F11 spare pointer", left, right, 0, fixed=True)
            g.key("f11")
            g.verify_pair("accepted", 0, left, right)
            spare = input_resources(g, folder, kernel, 3)
            independent(pointer, spare)
            button(g, False)
            point_at(g, "fresh", 1020, 505, console=True)
            g.verify_pair("release", 0, left, right)
            click(g)
            g.verify_pair("other", 1, left, right)
            together("pointer replaced")
            point_at(g, "left", 300, 505, console=True)
            click(g)
            g.verify_pair("again", 0, left, right)

    def interrupt():
        g.key("ret")
        if case == "pending":
            g.verify_pixels("freeze", stopped_frame("Keyboard driver stopped", "Checking the standby keyboard..."))

    g.edge(True, "shift")
    keyboard = input_resources(g, folder, kernel, 9)
    observe = LateAnswer() if case == "pending" else None
    if case in ("delay", "stall"):
        delay_keyboard(g, folder, images, "keyboard", delayed=case == "delay")
    else:
        exit_on_reply(folder, images, "keyboard", interrupt, observation=observe)
    if observe:
        assert "Pointer choice abandoned" in (folder/"gdb.log").read_text()
        print("Old pointer answer abandoned during keyboard recovery", flush=True)
    if case == "delay":
        prompt = stopped_frame("Keyboard service stopped")
        g.verify_pixels("parked", prompt)
        assert input_resources(g, folder, kernel, 9) == keyboard
        assert not any(read(kernel["kernel::devices"]+120*6, 104))
        together("original parked")
    else:
        prompt = stopped_frame("Keyboard driver stopped", "Press and release F12 to use the spare keyboard.")
        g.verify_pixels("spare", prompt)
        assert input_resources(g, folder, kernel, 9, retired=True) == keyboard
        independent(keyboard, input_resources(g, folder, kernel, 2))
        if case == "stall":
            free, held = (struct.unpack("<Q", read(kernel["kernel::"+key], 8))[0]
                          for key in ("free_count", "held_frames"))
            assert free == held, (free, held)
        together("keyboard stopped")
    g.edge(False, "shift")
    g.edge(True, "f12")
    link.cancel(2)
    g.edge(False, "f12")
    g.verify_pixels("cancelled", prompt)
    g.key("f12")
    title = "F11 spare pointer" if case == "pending" else "Zosimos  /  Terminal"
    headers(g, "unfocused", title, left, right, None, fixed=True)
    link.cancel(3)
    g.type("bad\n")
    g.key("ctrl", "bracket_right")
    headers(g, "deliberate", title, left, right, 0, fixed=True)
    together("original resumed" if case == "delay" else "keyboard replaced")
    assert input_resources(g, folder, kernel, 11, retired=replaced_pointer) == pointer
    if case == "pending":
        assert not any(read(kernel["kernel::devices"]+120*7, 104))
        g.key("f11")
        g.verify_pair("confirmed", 0, left, right)
        independent(pointer, input_resources(g, folder, kernel, 3))
    elif replaced_pointer:
        assert input_resources(g, folder, kernel, 3) == spare

    g.type("new ")
    left[-6:] = editor_rows("my new base", column=7)
    g.verify_pair("continued", 0, left, right)
    g.key("ctrl", "s")
    left = left[:-6]+["saved revision 2 (durable)", PROMPT]
    g.verify_pair("saved", 0, left, right)
    together("saved")
    for place in ("documents", "archive"):
        command = f"write @{place}/three kept"
        g.type(command+"\n")
        left[-1] += command
        left = (left+["saved revision 1 (durable)", PROMPT])[-8:]
        g.verify_pair(place, 0, left, right)
        together(place)
    point_at(g, "right", 1020, 505, console=True)
    click(g)
    g.verify_pair("stop-ready", 1, left, right)
    g.key("ctrl", "c")
    right[-1:] = ["Command stopped. Check for changes.", PROMPT]
    g.verify_pair("stopped", 1, left, right)
    sibling(read, kernel, stopped=True)


def journey(base, before, case):
    name = "standby-"+case
    kit = Kit(base, name)
    folder = kit.folder
    third = folder/"volume-2.img"
    create(third)
    kit.record([encode_drive(kit.serial), encode_drive("DRIVE-B")], extra=Volume(third))
    drives = [*kit.files, third]
    ids = [Volume(f).identity for f in drives]
    boot = digest(folder/"boot.img")
    assert len(set(ids)) == 3 and ids[0] == before["volume"]
    print("Three-controller mount image", boot, "drives", ids, flush=True)
    args = profile(A)
    without_data(args)
    far = nvme(kit.serial, {1: (kit.files[0], 0)}, address="0b.0")
    args += virtio(kit.files[1], "DRIVE-B")+far+beside(third)
    images = {role: symbols(folder, role) for role in ("kernel", "pointer", "keyboard", "hwcoord", "init")}
    with window_guest(folder, name, args, enabled=True) as (g, vm, link):
        recover(g, folder, images, link, case)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    with machine(folder, name+"-cold", args) as (g, vm):
        g.submit("main", "read @"+NOTE, "my new base")
        g.submit("old", "read @documents/base", "beside")
        g.submit("second", "read @documents/three", "kept")
        g.submit("third", "read @archive/three", "kept")
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    assert digest(folder/"boot.img") == boot
    assert [Volume(f).identity for f in drives] == ids
    check_saved(before, stored(kit.files[0]), b"my new base")
    for path, place in zip(drives[1:], ("documents", "archive")):
        disk = Volume(path)
        disk.verify()
        assert disk.read(place+"/three") == b"kept"
        assert disk.entries[disk.paths[place+"/three"]][7] == 1
    print("PASS", name, "both commands, cancellation and cold reads on all three drives", flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--delays", action="store_true", help="exercise late and persistently stalled reads")
    cases = ("delay", "stall") if parser.parse_args().delays else ("keyboard", "active", "pending")
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        base = Path(tmp).resolve()/"base"
        base.mkdir()
        before, _, _ = install(base)
        for case in cases:
            journey(base, before, case)
