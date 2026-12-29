"""Input continuity in the unmodified paired kit on disposable Q35 media."""
from contextlib import contextmanager
import socket
import struct
import time

from desktop_pixels import bar_row, label
from regression_timeline import phase as report_phase
from test_boot import memory, symbols
from test_cursor import DESKTOP
from test_display import terminal_grid
from test_grid import BANNER, PROMPT, editor_caret, editor_rows, move_pointer, pointer_tip
from test_hardware_move import A, profile
from test_offline import machine
from test_recovery import Schedule
from test_system import button, guest, point_at, scroll_history
from volume import Volume


@contextmanager
def window_guest(folder, name, args, *, enabled, wait=True):
    from interactive import WindowLink
    channel, device = socket.socketpair()
    with channel, device, machine(folder, name, args, debug=True, wait=wait,
                                  window=device if enabled else None) as (g, vm):
        device.close()
        yield g, vm, WindowLink(channel) if enabled else None


def exit_on_reply(folder, images, driver, trigger, *, label=None, observation=None):
    # Schedule a cooperative SYS_EXIT instead of the next driver reply.
    # Nothing edits a device, task table, request or status in the guest.
    plan = Schedule(images)
    if observation:
        observation.control(plan)
    plan.stop(driver, "$rdi == 4", label)
    plan.commands.append("set $rdi = 1")
    if observation:
        observation.retirement(plan)
    with plan.run(folder) as finish:
        trigger()
        finish()
    (folder/"armed").unlink()


def input_resources(g, folder, kernel, slot, *, retired=False, descriptors=None):
    index, label = {9: (3, b"keyboard"), 11: (5, b"pointer"),
                    2: (6, b"keyboard"), 3: (7, b"pointer")}[slot]
    member = kernel["kernel::pci_claim"]+8+24*slot
    function, task, quarantined = struct.unpack("<QQB", memory(g, folder, member, 17))
    dev = memory(g, folder, kernel["kernel::devices"]+120*index, 104)
    claim, lifetime, info = struct.unpack_from("<QQQ", dev)
    assert claim == member and lifetime and info and dev[88] == 1
    irq, = struct.unpack_from("<I", dev, 92)
    assert bool(irq) != retired and bool(task) != retired and quarantined == retired
    if task:
        assert memory(g, folder, task+3088, 32).rstrip(b"\0") == label
    identity, address = struct.unpack("<QI", memory(g, folder, function, 12))
    assert identity == lifetime
    if descriptors:
        from test_activation import check_keyboard
        check_keyboard(g, folder, (address, task, lifetime, info), descriptors)
    dma = struct.unpack("<8Q", memory(g, folder, info+256, 64, physical=True))
    assert all(dma) and len(set(dma+(info,))) == 9
    ranges = tuple(struct.unpack_from("<QQ", dev, off) for off in (32, 64))
    return address, lifetime, set(dma+(info,)), ranges


def independent(old, new):
    assert old[0] != new[0] and old[1] != new[1] and old[2].isdisjoint(new[2])
    for base, end in old[3]:
        for start, limit in new[3]:
            assert base < end and start < limit and (limit <= base or end <= start)


def headers(g, step, title, left, right, active, *, fixed=False):
    expected = []
    for slot, lines in enumerate((left, right)):
        expected.extend(terminal_grid(lines, active == slot, title=title, caret=editor_caret(lines),
                                      area=(270+720*slot, 368, 660, 344)))
    # The fixed desktop has only the two title warnings and no task strip.
    if fixed:
        expected.append((1052*1920*3, DESKTOP * (1920*28)))
        return g.verify_pixels(step, expected)
    # Recovery can temporarily use the space beside the two task entries.
    # Once the invitation ends, even its background must disappear.
    if title in ("Zosimos  /  Terminal", "Pointer offline"):
        rows = [bar_row(y)*260 for y in range(6, 34)]
    else:
        rows = label(title.ljust(20), (23, 37, 53), (227, 235, 249))
    for y, pixels in enumerate(rows, 1046):
        expected.append(((1920*y+1342)*3, pixels))
    return g.verify_pixels(step, expected)


def late_pointer_reply(folder, images, trigger):
    # One ordinary accepted reply arrives after the reader's deadline.
    # The existing scheduler delays the original reply without changing it.
    plan = Schedule(images)
    plan.stop("pointer", "$rdi == 4")
    plan.delay(.145)
    with plan.run(folder) as finish:
        trigger()
        finish()
    assert (folder/"delayed").is_file()
    for name in ("armed", "delayed"):
        (folder/name).unlink()


def late_button(g, folder, images):
    late_pointer_reply(folder, images, lambda: button(g, True))


def pointer_stall(folder):
    report_phase("pointer recovery")
    images = {name: symbols(folder, name) for name in ("kernel", "pointer")}
    with machine(folder, "pointer-stall", profile(A), debug=True) as (g, vm):
        g.submit("prepare", "write @projects/recovery.txt base", "saved revision 1 (durable)")
        g.clear("clean")
        g.edit("edit", "edit @projects/recovery.txt", "base")
        g.type("old ")
        left = g.lines
        left[-6:] = editor_rows("old base", column=4)
        g.verify("before-loss")
        g.key("ctrl", "ret")
        right = [BANNER, PROMPT]
        g.verify_pair("second", 1, left, right)
        point_at(g, "ready", 300, 505)
        g.edge(True, "f11")
        late_button(g, folder, images)
        headers(g, "held", "Release buttons", left, right, 1)
        button(g, False)
        headers(g, "fresh", "F11 resume pointer", left, right, 1)
        g.edge(False, "f11")
        g.type("echo keys")
        right[-1] += "echo keys"
        headers(g, "held-f11-rejected", "F11 resume pointer", left, right, 1)
        g.key("f11")
        headers(g, "reactivated", "Zosimos  /  Terminal", left, right, 1)
        point_at(g, "intentional", 300, 505)
        button(g, True)
        button(g, False)
        g.verify_pair("fresh-click", 0, left, right)
        point_at(g, "other", 1020, 505)
        late_button(g, folder, images)
        headers(g, "budget", "Pointer offline", left, right, 0)
        button(g, False)
        g.key("f11")
        g.type("new ")
        left[-6:] = editor_rows("old new base", column=8)
        headers(g, "typing", "Pointer offline", left, right, 0)
        g.key("ctrl", "s")
        left = left[:-6]+["saved revision 2 (durable)", PROMPT]
        headers(g, "saved", "Pointer offline", left, right, 0)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    with guest(folder, "pointer-reopen", A) as (g, vm):
        g.submit("read", "read @projects/recovery.txt", "old new base")
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    print("PASS pointer stall, consumed recovery and continued keyboard access", flush=True)


def pointer_replacement(folder, *, observation=None):
    report_phase("standby pointing")
    images = {name: symbols(folder, name) for name in ("kernel", "pointer")}
    k = images["kernel"]
    name = "pointer-spare"
    args = profile(A)
    if observation:
        args += observation.fixture(folder, k)
        name += "-late"
    with machine(folder, name, args, debug=True) as (g, vm):
        g.submit("prepare", "write @projects/spare.txt base", "saved revision 1 (durable)")
        g.clear("clean")
        g.edit("edit", "edit @projects/spare.txt", "base")
        g.type("old ")
        left = g.lines
        left[-6:] = editor_rows("old base", column=4)
        g.verify("before-loss")
        g.key("ctrl", "ret")
        right = [BANNER, PROMPT]
        g.verify_pair("second", 1, left, right)
        original = input_resources(g, folder, k, 11)
        point_at(g, "ready", 300, 505)
        g.edge(True, "f11")
        if observation:
            observation.exit(g, folder, images)
        else:
            exit_on_reply(folder, images, "pointer", lambda: button(g, True))
        headers(g, "invite", "F11 spare pointer", left, right, 1)
        g.edge(False, "f11")
        g.type("echo keys")
        right[-1] += "echo keys"
        headers(g, "held-key", "F11 spare pointer", left, right, 1)
        assert input_resources(g, folder, k, 11, retired=True) == original
        assert not any(memory(g, folder, k["kernel::devices"]+120*7, 104))
        g.key("f11")
        headers(g, "replacement", "Zosimos  /  Terminal", left, right, 1)
        replacement = input_resources(g, folder, k, 3)
        independent(original, replacement)
        button(g, False)
        point_at(g, "routed", 300, 505)
        headers(g, "release-only", "Zosimos  /  Terminal", left, right, 1)
        button(g, True)
        button(g, False)
        g.verify_pair("fresh-click", 0, left, right)
        point_at(g, "other", 1020, 505)
        exit_on_reply(folder, images, "pointer", lambda: button(g, True))
        headers(g, "exhausted", "Pointer offline", left, right, 0)
        button(g, False)
        g.key("f11")
        g.type("new ")
        left[-6:] = editor_rows("old new base", column=8)
        headers(g, "typing", "Pointer offline", left, right, 0)
        assert input_resources(g, folder, k, 11, retired=True) == original
        assert input_resources(g, folder, k, 3, retired=True) == replacement
        g.key("ctrl", "s")
        left = left[:-6]+["saved revision 2 (durable)", PROMPT]
        headers(g, "saved", "Pointer offline", left, right, 0)
        if observation:
            observation.held(g, folder, k, original[2])
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    with guest(folder, "spare-reopen-late" if observation else "spare-reopen", A) as (g, vm):
        g.submit("read", "read @projects/spare.txt", "old new base")
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    if observation:
        print("PASS late pointer release, fresh click and cold save", flush=True)
    else:
        print("PASS independent standby pointer, fresh click and saved draft after both exits", flush=True)


def local_invitation(standby, *, confirm=False):
    """Expected full emergency frame without an ordered host focus link."""
    from test_lifecycle import stopped_frame

    title = "Keyboard driver stopped" if standby else "Keyboard service stopped"
    detail = "Press and release F12 for the next step."
    if confirm:
        detail = ("Press F11 to confirm the spare keyboard." if standby else
                  "Press F11 to confirm desktop recovery.")
    return stopped_frame(title, detail)


def local_confirmation(g, standby):
    expected = local_invitation(standby, confirm=True)
    g.verify_pixels("second-prompt", expected)
    # Neither a release of the early key, a repeated F12 nor typing is approval.
    g.edge(False, "f11")
    g.key("f12")
    g.type("bad\n")
    g.verify_pixels("still-confirming", expected)
    g.key("f11")


def delay_keyboard(g, folder, images, driver, *, delayed):
    """Make an accepted read late. For a persistent stall withhold all spare pages."""
    k = images["kernel"]
    plan = Schedule(images)
    plan.stop(driver, "$rdi == 4", "keyboard")
    if not delayed:
        # Use the same budget fixture as test_pressure. No
        # unreserved page can help the keyboard switch.
        free = f"*(long long*){k['kernel::free_count']}"
        held_pages = f"*(long long*){k['kernel::held_frames']}"
        plan.commands += [f"if {free} <= {held_pages}", "quit 11", "end", f"set {held_pages} = {free}"]
    plan.delay(.245 if delayed else 5)
    if not delayed:
        # destroy_space returns exactly the old task's device page
        # table. Keep that page out of the replacement budget too.
        plan.stop("init", "$rdi == 28 && $rdx == 2")
        plan.commands += [f"if {free} - {held_pages} != 1", "quit 12", "end",
                          f"set {held_pages} = {free}"]
    with plan.run(folder):
        g.key("ret")
    for name in ("armed", "delayed"):
        (folder/name).unlink()


def keyboard_replacement(folder, fault="exit", *, observation=None):
    from test_activation import withdraw
    from test_lifecycle import stopped_frame

    assert fault in ("exit", "delay", "stall", "short")
    report_phase(f"keyboard {fault}")
    images = {name: symbols(folder, name) for name in ("kernel", "init", "keyboard", "keyboard32")}
    k = images["kernel"]
    case = "keys-"+fault
    delayed = fault == "delay"
    path = f"@projects/{case}.txt"
    short = fault == "short"
    driver = "keyboard32" if short else "keyboard"
    count = 32 if short else 64
    args = profile(A)
    if observation:
        assert fault == "exit"
        args += observation.fixture(folder, k)
        case += "-late"
    if short:
        args[args.index("-m")+1] = "96M"
    with window_guest(folder, case, args, enabled=fault == "exit", wait=not short) as (g, vm, link):
        if short:
            withdraw(folder, images, 2)
            g.verify("boot")
        g.submit("prepare", f"write {path} base", "saved revision 1 (durable)")
        g.clear("clean")
        g.edit("edit", f"edit {path}", "base")
        g.type("old ")
        left = g.lines
        left[-6:] = editor_rows("old base", column=4)
        g.verify("before-loss")
        g.key("ctrl", "ret")
        right = [BANNER, PROMPT]
        g.verify_pair("second", 1, left, right)
        g.type("echo right")
        right[-1] += "echo right"
        g.edge(True, "f12")
        g.edge(True, "shift")
        g.verify_pair("drafts", 1, left, right)
        if link:
            link.cancel(1)  # A pointer exit preserves keyboard authority.
            assert link.cancel(4) == link.cancel(5) == 0
        point_at(g, "before-stop", 300, 505, console=bool(link))
        original = input_resources(g, folder, k, 9, descriptors=count)

        def reserve():
            return struct.unpack("<Q", memory(g, folder, k["kernel::key_hold"], 8))[0]

        held = reserve()
        assert held and held != original[1]
        assert not any(memory(g, folder, k["kernel::devices"]+120*6, 104))
        if fault in ("delay", "stall", "short"):
            delay_keyboard(g, folder, images, driver, delayed=delayed)
        elif observation:
            observation.exit(g, folder, images)
        else:
            exit_on_reply(folder, images, "keyboard", lambda: g.key("ret"))
        expected = (stopped_frame("Keyboard driver stopped", "Press and release F12 to use the spare keyboard.")
                    if link else local_invitation(not delayed))
        g.verify_pixels("invitation", expected)
        assert input_resources(g, folder, k, 9, retired=not delayed) == original
        if delayed:
            assert reserve() == held
            assert not any(memory(g, folder, k["kernel::devices"]+120*6, 104))
        else:
            replacement = input_resources(g, folder, k, 2, descriptors=count)
            assert reserve() == 0 and held == replacement[1]
            independent(original, replacement)
            if fault in ("stall", "short"):
                available, reserved = (struct.unpack("<Q", memory(g, folder, k["kernel::"+n], 8))[0]
                                       for n in ("free_count", "held_frames"))
                assert available == reserved, (available, reserved)
        g.edge(False, "f12")
        g.edge(False, "shift")
        g.type("bad\n")
        button(g, True)
        button(g, False)
        g.verify_pixels("old-release", expected)
        g.edge(True, "f12")
        g.verify_pixels("new-press", expected)
        if link:
            # The parked keyboard can confirm room only for its own ring.
            assert link.cancel(4) == 0 and link.cancel(5) == 2
            link.cancel(2)  # Focus loss cancels the first half of F12.
            g.edge(False, "f12")
            time.sleep(.2)
            g.verify_pixels("blurred", expected)
            g.edge(True, "f12")
            link.cancel(1)
            assert link.cancel(4) == 0
        else:
            g.edge(True, "f11")
        g.edge(False, "f12")
        if not link:
            local_confirmation(g, not delayed)
        g.verify_pair("unfocused", None, left, right)
        if link:
            link.cancel(3)  # The rebuilt input owner must answer again.
            assert link.cancel(5) == link.cancel(4) == 0
        g.type("bad\n")
        g.key("ctrl", "bracket_right")
        g.verify_pair("focused", 0, left, right)
        g.type("new ")
        left[-6:] = editor_rows("old new base", column=8)
        g.verify_pair("continued", 0, left, right)
        g.key("ctrl", "s")
        left = left[:-6]+["saved revision 2 (durable)", PROMPT]
        g.verify_pair("saved", 0, left, right)
        point_at(g, "pointing", 1020, 505, console=bool(link))
        button(g, True)
        button(g, False)
        g.verify_pair("right", 1, left, right)
        if delayed:
            g.key("ret")
            g.verify_pair("right-ran-once", 1, left, right+["right", PROMPT])
            g.type("shutdown\n")
        else:
            exit_on_reply(folder, images, driver, lambda: g.key("ret"), label="keyboard")
            disabled = stopped_frame("Keyboard unavailable", "Input is disabled for this boot.")
            g.verify_pixels("exhausted", disabled)
            g.key("f12")
            g.verify_pixels("no-retry", disabled)
            assert input_resources(g, folder, k, 9, retired=True) == original
            assert input_resources(g, folder, k, 2, retired=True) == replacement
            if observation:
                observation.held(g, folder, k, original[2])
            g.execute("quit")
        assert vm.wait(timeout=15) == 0
    with guest(folder, case+"-reopen", A) as (g, vm):
        g.submit("read", f"read {path}", "old new base")
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    if observation:
        print("PASS late keyboard release, two drafts and cold save", flush=True)
    elif delayed:
        print("PASS delayed keyboard, fresh F12 and no repeated Enter on the original driver", flush=True)
    elif fault == "stall":
        print("PASS persistent keyboard stall, one verified stop and protected F12 recovery", flush=True)
    elif short:
        print("PASS short keyboard, protected replacement and saved draft at 96 MiB", flush=True)
    else:
        print("PASS standby keyboard, displayed F12 and two drafts across driver exit", flush=True)


def combined_recovery(folder, standby):
    """A new input owner inherits neither consent nor another resync."""

    case = "standby" if standby else "resumed"
    report_phase("rebuild with "+case+" pointer")
    images = {name: symbols(folder, name) for name in ("kernel", "pointer", "keyboard")}
    with machine(folder, "combined-"+case, profile(A), debug=True) as (g, vm):
        g.clear("clean")
        g.type("echo left")
        left = g.lines
        left[-1] += "echo left"
        g.verify("before-loss")
        g.key("ctrl", "ret")
        right = [BANNER, PROMPT]
        g.verify_pair("second", 1, left, right)
        g.type("echo right")
        right[-1] += "echo right"
        g.verify_pair("both", 1, left, right)
        point_at(g, "ready", 300, 505)
        if standby:
            exit_on_reply(folder, images, "pointer", lambda: button(g, True))
            title = "F11 spare pointer"
            headers(g, "offered", title, left, right, 1)
            button(g, False)
            g.edge(True, "f11")
        else:
            late_button(g, folder, images)
            headers(g, "held", "Release buttons", left, right, 1)
            button(g, False)
            headers(g, "invited", "F11 resume pointer", left, right, 1)
            g.key("f11")
            title = "Zosimos  /  Terminal"
            headers(g, "resumed", title, left, right, 1)
        exit_on_reply(folder, images, "keyboard", lambda: g.key("ret"))
        g.verify_pixels("invitation", local_invitation(True))
        if standby:
            g.edge(False, "f11")
        g.edge(True, "f11")
        g.key("f12")
        local_confirmation(g, True)
        headers(g, "rebuilt", title, left, right, None)
        g.key("ctrl", "bracket_right")
        headers(g, "focus", title, left, right, 0)
        if standby:
            assert not any(memory(g, folder, images["kernel"]["kernel::devices"]+120*7, 104))
            g.key("f11")
            g.verify_pair("confirmed", 0, left, right)
        point_at(g, "aim", 1020, 505)
        button(g, True)
        button(g, False)
        g.verify_pair("fresh", 1, left, right)
        if not standby:
            point_at(g, "other", 300, 505)
            late_button(g, folder, images)
            headers(g, "spent", "Pointer offline", left, right, 1)
            button(g, False)
        g.key("ret")
        headers(g, "once", "Zosimos  /  Terminal" if standby else "Pointer offline",
                left, right+["right", PROMPT], 1)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    print(f"PASS {case} pointer across keyboard replacement, both drafts and fresh aim", flush=True)


def owner_loss(folder, role):
    assert role in ("scene", "desktop")
    scene = role == "scene"
    name = "owner-" + role
    report_phase(name)
    images = {n: symbols(folder, n) for n in ("kernel", "grid")}
    path = f"@projects/{role}.txt"
    with window_guest(folder, name, profile(A), enabled=False) as (g, vm, _):
        command = f"write {path} after"
        g.type(command)
        left, history = [BANNER, PROMPT+command], [BANNER, PROMPT]
        g.key("ctrl", "ret")
        g.verify_pair("both", 1, left, history)
        for word in ("one", "two", "three", "four", "five"):
            g.type("echo "+word+"\n")
            history[-1] += "echo "+word
            history += [word, PROMPT]
            g.verify_pair(word, 1, left, history[-8:])
        g.type("echo right")
        history[-1] += "echo right"
        right = history[-8:]
        g.verify_pair("drafts", 1, left, right)

        # Hold Shift across a cooperative service exit. The new route must
        # accept a lowercase z before the old Shift is physically released.
        # boot_layout/selection.odin checks both message layouts.
        g.edge(True, "shift")
        plan = Schedule(images)
        if scene:
            point_at(g, "grip", 1626, 640)
            button(g, True)
            point_at(g, "drag", 1626, 495)
            right = history[:6]+["-- earlier output / live below --", history[-1]]
            g.verify_pair("held", 1, left, right)
            # Stop before returning the next targeting answer for this drag.
            plan.stop("grid", "$rdi == 38 && *(long long*)0x401fe000 == 23 && *(long long*)0x401fe008 == 424", role)
        else:
            point_at(g, "aim", 300, 505)
            # Stop before collecting the selection of the other window.
            plan.stop("grid", "$rdi == 2 && *(long long*)0x401fe000 == 24", role)
        plan.commands.append("set $rdi = 1")  # SYS_EXIT, as in exit_on_reply
        with plan.run(folder):
            if scene:
                move_pointer(g, 1626, 510)
            else:
                button(g, True)
        (folder/"armed").unlink()
        g.verify_pair("unfocused", None, left, right, timeout=4)
        point_at(g, "old-hold", 1626, 640)
        button(g, False)
        g.type("bad\n")
        g.verify_pair("ignored", None, left, right, timeout=2)
        g.key("ctrl", "bracket_right")
        g.verify_pair("deliberate", 1 if scene else 0, left, right, timeout=2)
        if not scene:
            point_at(g, "other", 1020, 505)
            button(g, True)
            button(g, False)
            # This was the source of an untaken selection. It cannot
            # silently accept keys after the desktop lost the request.
            g.verify_pair("uncertain", None, left, right, lost=1, timeout=3)
            g.type("bad\n")
            g.verify_pair("still-blocked", None, left, right, lost=1)
            g.key("ctrl", "bracket_right")
            g.verify_pair("approved", 1, left, right)
        g.key("z")
        history[-1] += "z"
        right[-1] = history[-1]
        g.verify_pair("settled", 1, left, right, timeout=3)
        g.edge(False, "shift")
        g.key("shift", "pgdn")
        g.verify_pair("live", 1, left, history[-8:], timeout=2)
        g.key("ret")
        right = history[-6:]+["rightz", PROMPT]
        g.verify_pair("once", 1, left, right, timeout=2)
        point_at(g, "fresh-aim", 300, 505)
        button(g, True)
        button(g, False)
        g.verify_pair("fresh", 0, left, right, timeout=2)
        g.key("ret")
        left += ["saved revision 1 (durable)", PROMPT]
        g.verify_pair("saved", 0, left, right)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    with guest(folder, name+"-cold", A) as (g, vm):
        g.submit("read", f"read {path}", "after")
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    print(f"PASS {role} exit, old gesture suppressed and cold read", flush=True)


def scroll_drafts(g, path):
    command = "write @"+path+" proof"
    g.type(command)
    left = [BANNER, PROMPT+command]
    g.lines = left
    g.verify("draft")
    history = scroll_history(g, left)
    g.verify_pair("drafts", 1, left, history[-8:])
    return left, history


def save_after_remap(g, vm, left, right):
    # A stale Enter, a crossed character or a duplicate save changes the
    # expected revision or content. Keep the sibling visible until shutdown.
    g.verify_pair("primary", 0, left, right)
    g.key("ret")
    g.verify_pair("durable", 0, left+["saved revision 1 (durable)", PROMPT], right)
    g.type("shutdown\n")
    assert vm.wait(timeout=15) == 0


def reopen_after_remap(folder, path, name, identity):
    with guest(folder, name+"-cold", A) as (g, vm):
        g.submit("read", "read @"+path, "proofx")
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    saved = Volume(folder/"volume-0.img")
    saved.verify()
    assert saved.identity == identity and saved.read(path) == b"proofx"
    assert saved.entries[saved.paths[path]][7] == 1


def remap_drag(folder):
    """Close and restore the dragged window with the button still down."""
    name, path = "remap-drag", "projects/remap"
    identity = Volume(folder/"volume-0.img").identity
    with guest(folder, name, A) as (g, vm):
        left, history = scroll_drafts(g, path)
        live = history[-8:]
        oldest = history[:6]+["-- earlier output / live below --", history[-1]]
        point_at(g, "thumb", 1626, 640)
        button(g, True)
        point_at(g, "drag", 1626, 495)
        g.verify_pair("applied", 1, left, oldest)
        g.key("ctrl", "w")
        point_at(g, "vacant", 1730, 505)
        g.centered("closed", left, True)
        g.type("x")
        left[-1] += "x"
        g.centered("typed", left, True)
        point_at(g, "old-track", 1626, 640)
        g.key("ctrl", "ret")
        g.verify_pair("reopened", None, left, oldest)
        # The track is back at the same pixel. Neither the old release
        # nor the next selecting click can move it to the bottom.
        point_at(g, "return", 1626, 495)
        point_at(g, "bottom", 1626, 640)
        button(g, False)
        g.verify_pair("no-drop", None, left, oldest)
        button(g, True)
        button(g, False)
        g.verify_pair("select", 1, left, oldest)
        g.type("z")
        live[-1] += "z"
        oldest[-1] += "z"
        g.verify_pair("right-only", 1, left, oldest)
        point_at(g, "fresh", 1626, 505)
        button(g, True)
        point_at(g, "restored", 1626, 646)
        button(g, False)
        g.verify_pair("live", 1, left, live)
        g.key("ret")
        right = live[2:]+["rightz", PROMPT]
        g.verify_pair("once", 1, left, right)
        g.key("ctrl", "bracket_right")
        save_after_remap(g, vm, left, right)
    reopen_after_remap(folder, path, name, identity)
    print("PASS closed track, cancelled drag, fresh gesture and cold save", flush=True)


def delayed_wheel(images, *, witness_return=False):
    # Right INPUT_READ (32), one Wheel (7), POINTER_WHEEL (8).
    # Delay only its terminal at the status check, leaving the
    # returned packet unchanged. This view has no keyboard focus.
    plan = Schedule(images)
    check = ("$rdi == 17 && $rsi == 2 && *(long long*)0x401fe000 == 32"
             " && *(unsigned int*)0x401fe014 == 1 && *(unsigned short*)0x401fe018 == 7"
             " && *(unsigned short*)0x401fe01a == 8")
    plan.stop("grid-view", check, "terminal")
    plan.delay(1.25)
    if witness_return:
        # Mark the original check before the recipient can consume its copy.
        plan.stop("grid-view", check, "terminal")
        plan.commands.append("shell touch resumed")
    return plan


def remap_wheel(folder):
    """Change the layout while an inactive reader holds a copied wheel event."""
    name, path = "remap-wheel", "projects/scroll"
    report_phase(name)
    identity = Volume(folder/"volume-0.img").identity
    images = {role: symbols(folder, role) for role in ("kernel", "grid", "grid-view")}
    with machine(folder, name, profile(A), debug=True) as (g, vm):
        left, history = scroll_drafts(g, path)
        live = history[-8:]
        earlier = history[-9:-3]+["-- earlier output / live below --", history[-1]]
        g.key("ctrl", "bracket_right")
        g.verify_pair("left", 0, left, live)
        point_at(g, "inactive", 1020, 505)
        with delayed_wheel(images).run(folder):
            button(g, True, "wheel-up")
            button(g, False, "wheel-up")
        for marker in ("armed", "delayed"):
            (folder/marker).unlink()
        point_at(g, "away", 300, 270)
        g.type("x")
        left[-1] += "x"
        g.verify_pair("independent", 0, left, live)
        # The side margin becomes text without any host movement.
        point_at(g, "before-center", 1020, 505)
        g.key("ctrl", "w")
        g.verify_pixels("center-hover", pointer_tip(1020, 505, text=True))
        point_at(g, "clear-center", 300, 270)
        g.centered("center", live, True)
        g.type("z")
        live[-1] += "z"
        earlier[-1] += "z"
        g.centered("new-status", live, True)
        # The old window's right edge is now over empty desktop. Only
        # the last, newly aimed wheel step can change the visible rows.
        point_at(g, "empty", 1580, 505)
        button(g, True, "wheel-up")
        button(g, False, "wheel-up")
        point_at(g, "centered-track", 660, 505)
        g.centered("no-redirect", live, True)
        button(g, True, "wheel-up")
        button(g, False, "wheel-up")
        g.centered("fresh", earlier, True)
        point_at(g, "before-reopen", 1020, 505, text=True)
        g.key("ctrl", "ret")
        g.verify_pixels("reopen-hover", pointer_tip(1020, 505))
        point_at(g, "outside", 300, 270)
        g.verify_pair("reopen", None, left, earlier)
        g.key("ctrl", "bracket_right")
        save_after_remap(g, vm, left, earlier)
    reopen_after_remap(folder, path, name, identity)
    print("PASS wheel cancelled on remap, independent draft, fresh scroll and cold save", flush=True)


def pending_layout(folder):
    """A report received before the switch must not land on the moving sibling."""
    name, path = "pending-layout", "projects/layout"
    report_phase(name)
    identity = Volume(folder/"volume-0.img").identity
    images = {role: symbols(folder, role) for role in ("kernel", "grid", "grid-view")}
    with machine(folder, name, profile(A), debug=True) as (g, vm):
        left, history = scroll_drafts(g, path)
        live = history[-8:]
        g.key("ctrl", "bracket_right")
        g.verify_pair("selected", 0, left, live)
        g.type("x")
        left[-1] += "x"
        g.verify_pair("left", 0, left, live)
        # The pixel belongs to the closing terminal until the switch.
        point_at(g, "left-content", 700, 505, text=True)
        plan = Schedule(images)
        # The worker now redraws the whole desktop instead of erasing
        # the dropped rectangle with a direct tile. Identify the exact
        # job moving the survivor to the center, then stop after staging
        # but before the scene submits its matching scanout switch.
        plan.stop("grid", "$rdi == 0x425506 && *(unsigned int*)0x401fe088 == 630"
                  " && *(unsigned int*)0x401fe090 == 660", "scene")
        plan.commands.append("set $layout_sequence = *(long long*)0x401fe018")
        commit = ("$rdi == 38 && *(long long*)0x401fe000 == 5"
                  " && *(long long*)0x401fe010 == 0x46524102"
                  " && *(long long*)0x401fe028 == $layout_sequence")
        plan.stop("grid", commit, "scene")
        plan.delay(.035)
        plan.stop("grid", "$rdi == 18 && $rdx == 23 && $rcx != 0", "input")
        plan.stop("grid", commit, "scene")
        plan.stop("grid", "$rdi == 4 && $rsi == 0 && *(long long*)0x401fe008 == 144", "input")
        plan.commands.append('printf "Wheel question %u %lx\\n", *(unsigned int*)0x401fe014, *(long long*)0x401fe038')
        plan.commands.append('printf "Layout reset %u\\n", *(unsigned int*)0x401fe01c')
        plan.commands.append("set $ticket = *(long long*)0x401fe020")
        plan.stop("grid", "$rdi == 38 && *(long long*)0x401fe000 == 23 && *(long long*)0x401fe008 == 424"
                  " && *(long long*)0x401fe018 == $ticket", "scene")
        plan.commands.append('printf "Wheel decision %lu %u\\n", *(long long*)0x401fe070, *(unsigned int*)0x401fe090')
        plan.commands.append('printf "Layout position %u %u\\n", *(unsigned int*)0x401fe068, *(unsigned int*)0x401fe06c')
        with plan.run(folder):
            g.send_key("ctrl", "w")
            end = time.monotonic()+5
            while not (folder/"delayed").exists():
                assert time.monotonic() < end
                time.sleep(.001)
            button(g, True, "wheel-up")
            button(g, False, "wheel-up")
        for marker in ("armed", "delayed"):
            (folder/marker).unlink()
        lines = (folder/"gdb.log").read_text().splitlines()
        witness = [line for line in lines if line.startswith("Layout ")]
        print("Layout evidence", witness, flush=True)
        exchange = [line for line in lines if line.startswith("Wheel ")]
        print("Pending layout", exchange, flush=True)
        # One REL / POINTER_WHEEL / +1 report, then no window or slot.
        assert exchange == ["Wheel question 1 100080002", "Wheel decision 0 0"]
        assert witness == ["Layout reset 0", "Layout position 700 505"]
        point_at(g, "away", 300, 270)
        g.centered("moved", live, True)
        g.type("z")
        live[-1] += "z"
        g.centered("after", live, True)
        point_at(g, "same-pixel", 700, 505, text=True)
        button(g, True, "wheel-up")
        button(g, False, "wheel-up")
        point_at(g, "outside", 300, 270)
        earlier = history[-9:-3]+["-- earlier output / live below --", live[-1]]
        g.centered("fresh", earlier, True)
        g.key("ctrl", "ret")
        g.verify_pair("reopen", None, left, earlier)
        g.key("ctrl", "bracket_right")
        save_after_remap(g, vm, left, earlier)
    reopen_after_remap(folder, path, name, identity)
    print("PASS wheel during layout refused, fresh wheel at same pixel and cold save", flush=True)


def interrupted_batch(folder, host=False):
    report_phase("interrupted host typing" if host else "paused terminal batch")
    images = {name: symbols(folder, name) for name in ("kernel", "grid", "grid-view")}
    name = "interrupted-typing" if host else "paused-reader"
    with window_guest(folder, name, profile(A), enabled=host) as (g, vm, link):
        left, right = [BANNER, PROMPT], [BANNER, PROMPT]
        g.key("ctrl", "ret")
        g.verify_pair("second", 1, left, right)
        g.type("echo right")
        right[-1] += "echo right"
        g.key("ctrl", "bracket_right")
        g.verify_pair("first", 0, left, right)
        g.type("echo left")
        left[-1] += "echo left"
        g.verify_pair("draft", 0, left, right)
        # Pause the first terminal's INPUT_READ. Let a letter and Enter
        # accumulate. Pause it again after the first local event, before
        # the second grant check, without altering the returned packet.
        plan = Schedule(images)
        read = "*(long long*)0x401fe000 == 25"
        plan.stop("grid-view", f"$rdi == 2 && {read} && *(long long*)0x401fe008 == 32", "terminal")
        plan.delay(.250)
        check = f"$rdi == 17 && $rsi == 2 && {read} && *(unsigned int*)0x401fe014 == 2"
        plan.stop("grid-view", check, "terminal")
        plan.stop("grid-view", check, "terminal")
        plan.delay(.550)
        with plan.run(folder):
            g.key("a")
            g.key("ret")
        for name in ("armed", "delayed"):
            (folder/name).unlink()
        if host:
            link.cancel(2)
            g.verify_pair("uncertain", None, left, right, lost=0)
            g.type("bad\n")
            g.verify_pair("ignored", None, left, right, lost=0)
            g.key("ctrl", "bracket_right")
            g.verify_pair("acknowledged", 0, left, right)
            g.edge(True, "shift")
            link.cancel(1)
            g.key("a")
            left[-1] += "A"
            g.verify_pair("still-held", 0, left, right)
            link.cancel(2)
            g.key("b")
            g.edge(False, "shift")
            left[-1] += "b"
            g.verify_pair("settled", 0, left, right)
            g.key("backspace")
            g.key("backspace")
            left[-1] = left[-1][:-2]
            g.verify_pair("corrected", 0, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("revoked", 1, left, right)
        g.key("ret")
        right += ["right", PROMPT]
        g.verify_pair("independent", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("no-replay", 0, left, right)
        g.key("ret")
        left += ["left", PROMPT]
        g.verify_pair("deliberate", 0, left, right)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    if host:
        print("PASS interrupted typing, deliberate return and settled host switch", flush=True)
    else:
        print("PASS focus loss during a copied batch, independent delivery and no stale Enter", flush=True)


def no_standby(folder):
    from test_lifecycle import stopped_frame

    report_phase("missing standby keyboard")
    args = profile(A)
    pos, = [i for i, value in enumerate(args) if value.startswith("virtio-keyboard-pci") and "bus=keys," in value]
    assert args[pos-1] == "-device"
    del args[pos-1:pos+1]
    images = {name: symbols(folder, name) for name in ("kernel", "keyboard")}
    k = images["kernel"]
    with machine(folder, "keys-single", args, debug=True) as (g, vm):
        g.type("echo pending")
        g.lines[-1] += "echo pending"
        g.verify("started")
        original = input_resources(g, folder, k, 9)
        assert not any(memory(g, folder, k["kernel::key_hold"], 8))
        plan = Schedule(images)
        plan.stop("keyboard", "$rdi == 4")
        plan.delay(5)
        with plan.run(folder):
            g.key("ret")
        for name in ("armed", "delayed"):
            (folder/name).unlink()
        g.verify_pixels("checking", stopped_frame("Keyboard service stopped", "Stopping desktop services..."), timeout=1.5)
        disabled = stopped_frame("Keyboard unavailable", "Input is disabled for this boot.")
        g.verify_pixels("disabled", disabled)
        g.key("f12")
        g.verify_pixels("no-retry", disabled)
        assert input_resources(g, folder, k, 9) == original
        assert not any(memory(g, folder, k["kernel::devices"]+120*6, 104))
        g.execute("quit")
        assert vm.wait(timeout=15) == 0
    print("PASS no standby keyboard, stalled primary left intact and input disabled", flush=True)
