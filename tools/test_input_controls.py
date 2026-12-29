"""Protect pending selections and recover from pointer loss during a drag."""
from hashlib import sha256
from pathlib import Path
import struct
import tempfile
import time
import zipfile

from bundle import BUILD
from mvp import ARCHIVE
from mvp_vm import FUNCTIONAL, select_profile
from regression_timeline import phase
from test_application import inventory
from test_boot import memory, symbols
from test_grid import BANNER, PROMPT, editor_rows, move_pointer
from test_hardware_move import A, profile
import test_input_recovery as recovery
from test_input_selection import (STREAM_TAIL, guarded_enter, observation, pending_press, require_overlap, scheduled_enter,
                                  shutdown, verify_order, verify_press)
from test_mvp import extract_kit, report_kit
from test_offline import NOTE, machine, stored
from test_offline_functional import blocked_pair, install, sibling
from test_shared import check_saved
from test_system import button, guest, point_at, scroll_history
from volume import Volume


BOUNDARIES = {"leave": 1, "blur": 2, "reset": 3}


def withdraw(g, folder, images, case, link, boundary):
    with pending_press(g, folder, images, "withdraw") as trace:
        guarded_enter(g, trace)
        assert link.cancel(BOUNDARIES[boundary]) == 0
    observed = verify_order(trace, case, withdraw=True)
    print("Withdrawal observed", boundary, case, observed, flush=True)
    button(g, False)


def cancel_enter(folder, case, boundary="escape"):
    name = boundary+"-"+case
    phase(name)
    with zipfile.ZipFile(ARCHIVE) as kit:
        extract_kit(kit, folder)
    report_kit(folder)
    disk, boot = folder/"volume-0.img", folder/"boot.img"
    identity = Volume(disk).identity
    digest = sha256(boot.read_bytes()).digest()
    images = {key: symbols(folder, key) for key in ("kernel", "grid")}
    path = "projects/escape"
    with recovery.window_guest(folder, name, profile(A), enabled=boundary != "escape") as (g, vm, link):
        command = f"write @{path} retained"
        g.type(command)
        left, right = [BANNER, PROMPT+command], [BANNER, PROMPT]
        g.lines = left
        g.verify("prepared")
        g.key("ctrl", "ret")
        g.verify_pair("second", 1, left, right)
        g.type("echo right")
        right[-1] += "echo right"
        g.verify_pair("right", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("selected", 0, left, right)
        point_at(g, "aim", 300 if case == "same" else 1020, 505, console=link is not None)
        if boundary == "escape":
            scheduled_enter(g, folder, images, case, escape=True)
        else:
            withdraw(g, folder, images, case, link, boundary)
        g.verify_pair("cancelled", None, left, right, lost=0)
        g.type("old\n")
        g.verify_pair("ignored", None, left, right, lost=0)
        g.key("ctrl", "bracket_right")
        g.verify_pair("restored", 0, left, right)

        # A suffix on each draft distinguishes either replay from the
        # deliberate submission, even if an extra command ran off screen.
        g.type("a")
        left[-1] += "a"
        g.verify_pair("edited", 0, left, right)
        g.key("ret")
        left += ["saved revision 1 (durable)", PROMPT]
        g.verify_pair("once", 0, left, right)
        point_at(g, "fresh", 1020, 505, console=link is not None)
        button(g, True)
        button(g, False)
        g.verify_pair("right-now", 1, left, right)
        g.type("z\n")
        right[-1] += "z"
        right += ["rightz", PROMPT]
        g.verify_pair("right-once", 1, left, right)
        shutdown(g, vm)
    v = Volume(disk)
    v.verify()
    assert v.identity == identity and v.read(path) == b"retaineda" and v.entries[v.paths[path]][7] == 1
    with guest(folder, name+"-cold", A) as (g, vm):
        g.submit("read", f"read @{path}", "retaineda")
        shutdown(g, vm)
    assert sha256(boot.read_bytes()).digest() == digest
    print("PASS", name, "held Enter cancelled before selection, two fresh commands and cold save", flush=True)


def verify_cancel(trace):
    ticket, hit, pressed = verify_press(trace, left_hit=True)
    old, active, lost, cancel = struct.unpack_from("<QIII", observation(trace, "status", 40))
    assert old and (active, lost, cancel) == (1, 0, 1)
    stream = observation(trace, "cancel.stream", STREAM_TAIL)
    head, count, issued, current, due = struct.unpack_from("<5Q", stream)
    require_overlap(count == issued == 1 and current == ticket, "no outstanding click at cancellation")
    assert 0 <= head < 64 and due == pressed+100_000_000
    assert struct.unpack_from("<Q", stream, 64)[0] == old
    new, active, lost, cancel = struct.unpack_from("<QIII", observation(trace, "fresh", 40))
    assert new > old and (active, lost, cancel) == (1, 0, 0)
    require_overlap(observation(trace, "fresh.stream", STREAM_TAIL) == stream, "question changed before rearming")
    result = observation(trace, "result.stream", STREAM_TAIL)
    require_overlap(result[42] == 0, "press expired before answering")
    assert struct.unpack_from("<4Q", result, 8) == (0, 0, ticket, 0)
    assert struct.unpack_from("<Q", result, 48)[0] == 0, "stale click selected the other window"
    print("Ctrl+C observed", ticket, "window", hit, "right generation", old, "->", new, flush=True)


def interrupt(folder):
    name = "cancel-selection"
    before, package, digest = install(folder, name=name+"-install")
    images = {key: symbols(folder, key) for key in ("kernel", "grid")}
    kernel = images["kernel"]
    phase(name)
    with recovery.window_guest(folder, name, profile(A), enabled=False) as (g, vm, _):
        def read(address, size):
            return memory(g, folder, address, size)

        left, right = blocked_pair(g)
        g.key("ctrl", "bracket_right")
        g.verify_pair("other", 1, left, right)
        point_at(g, "aim", 300, 505)
        sibling(read, kernel)
        with pending_press(g, folder, images, "cancel") as trace:
            g.send_key("ctrl", "c")
        verify_cancel(trace)
        button(g, False)
        sibling(read, kernel, stopped=True)
        right[-1:] = ["Command stopped. Check for changes.", PROMPT]
        g.verify_pair("preserved", 1, left, right)
        g.type("echo protected\n")
        right[-1] += "echo protected"
        right += ["protected", PROMPT]
        g.verify_pair("fresh-right", 1, left, right)
        point_at(g, "reaim", 300, 505)
        button(g, True)
        button(g, False)
        g.verify_pair("returned", 0, left, right)
        g.type("new ")
        left[-6:] = editor_rows("my new base", column=7)
        g.verify_pair("lowercase", 0, left, right)
        g.key("ctrl", "s")
        left = left[:-6]+["saved revision 2 (durable)", PROMPT]
        g.verify_pair("saved", 0, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("again", 1, left, right)
        g.type("echo progress\n")
        right[-1] += "echo progress"
        right += ["progress", PROMPT]
        g.verify_pair("once", 1, left, right[-8:])
        shutdown(g, vm)
    check_saved(before, stored(folder/"volume-0.img"), b"my new base")
    with guest(folder, name+"-cold", A) as (g, vm):
        g.submit("read", f"read @{NOTE}", "my new base")
        g.submit("apps", "apps", *inventory(package, 1))
        shutdown(g, vm)
    assert sha256((folder/"boot.img").read_bytes()).digest() == digest
    print("PASS Ctrl+C before selection, stopped greet, preserved editor and cold save", flush=True)


def blocked_reader(folder, *, withdraw_pointer):
    """A copied wheel step in one terminal must not stall Ctrl+C in the other."""
    name = "reader-withdraw" if withdraw_pointer else "reader-keep"
    before, _, digest = install(folder, name=name+"-install")
    images = {role: symbols(folder, role) for role in ("kernel", "grid", "grid-view")}
    path = "projects/control"
    with recovery.window_guest(folder, name, profile(A), enabled=True) as (g, vm, link):
        def read(address, size):
            return memory(g, folder, address, size)

        left = [BANNER, PROMPT]
        history = scroll_history(g, left)
        live = history[-8:]
        g.key("ctrl", "bracket_right")
        g.verify_pair("left", 0, left, live)
        g.type("greet --wait\n")
        left[-1] += "greet --wait"
        left += ["Waiting. Press Ctrl+C to stop.", ""]
        g.verify_pair("waiting", 0, left, live)
        sibling(read, images["kernel"])
        point_at(g, "inactive", 1020, 505, console=True)
        with recovery.delayed_wheel(images, witness_return=True).run(folder):
            button(g, True, "wheel-up")
            button(g, False, "wheel-up")
            deadline = time.monotonic()+5
            while not (folder/"delayed").exists():
                require_overlap(time.monotonic() < deadline, "wheel step was not copied")
                time.sleep(.01)
            if withdraw_pointer:
                assert link.cancel(BOUNDARIES["leave"]) == 0
            g.key("ctrl", "c")
            left[-1:] = ["Command stopped. Check for changes.", PROMPT]
            g.verify_pair("stopped", 0, left, live)
            g.key("w")
            left[-1] += "w"
            g.verify_pair("independent", 0, left, live)
            require_overlap(not (folder/"resumed").exists(), "reader resumed before fresh typing")
        assert (folder/"resumed").exists()
        sibling(read, images["kernel"], stopped=True)

        # Only the still-authorized step survives. Activation must neither
        # scroll nor form a double-click with the next complete click.
        marker = ["-- earlier output / live below --", live[-1]]
        earlier = history[-9:-3]+marker
        right = live if withdraw_pointer else earlier
        g.verify_pair("returned", 0, left, right)
        suffix = f"rite @{path} proof"
        g.type(suffix)
        left[-1] += suffix
        g.verify_pair("drafts", 0, left, right)
        point_at(g, "arrow", 1626, 476, console=True)
        button(g, True)
        button(g, False)
        g.verify_pair("activate-only", 1, left, right)
        button(g, True)
        button(g, False)
        right = earlier if withdraw_pointer else history[-10:-4]+marker
        g.verify_pair("one-step", 1, left, right)
        g.type("z\n")
        right = live[2:-1]+[live[-1]+"z", "rightz", PROMPT]
        g.verify_pair("once", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("return-left", 0, left, right)
        g.key("x")
        left[-1] += "x"
        recovery.save_after_remap(g, vm, left, right)
    recovery.reopen_after_remap(folder, path, name, before["volume"])
    assert sha256((folder/"boot.img").read_bytes()).digest() == digest
    print("PASS", name, "Ctrl+C and typing before return, one arrow step and cold save", flush=True)


def drag_loss(folder, mode):
    """Only the uninterrupted drag can carry the thumb back to the bottom."""
    name, path = "drag-loss-"+mode, "projects/held"
    phase(name)
    with zipfile.ZipFile(ARCHIVE) as kit:
        extract_kit(kit, folder)
    report_kit(folder)
    identity = Volume(folder/"volume-0.img").identity
    digest = sha256((folder/"boot.img").read_bytes()).digest()
    images = {key: symbols(folder, key) for key in ("kernel", "pointer")}
    with machine(folder, name, profile(A), debug=True) as (g, vm):
        left, history = recovery.scroll_drafts(g, path)
        live = history[-8:]
        earlier = history[:6]+["-- earlier output / live below --", history[-1]]
        original = recovery.input_resources(g, folder, images["kernel"], 11)
        point_at(g, "grip", 1626, 640)
        button(g, True)
        point_at(g, "top", 1626, 495)
        g.verify_pair("applied", 1, left, earlier)
        g.edge(True, "shift")
        g.key("q")
        earlier[-1] += "Q"
        g.verify_pair("before", 1, left, earlier)

        def bottom():
            move_pointer(g, 1626, 640)

        # Shift spans the same movement in all three cases. Losing the
        # pointer must neither release Shift nor swallow its real release.
        if mode == "control":
            bottom()
            g.verify_pair("return", 1, left, live[:-1]+[earlier[-1]])
            g.key("a")
            g.edge(False, "shift")
            g.key("b")
            button(g, False)
        else:
            if mode == "spare":
                recovery.exit_on_reply(folder, images, "pointer", bottom)
                cue = "F11 spare pointer"
            else:
                assert mode == "resume"
                recovery.late_pointer_reply(folder, images, bottom)
                cue = "Release buttons"
            recovery.headers(g, "lost", cue, left, earlier, 1)
            g.key("a")
            earlier[-1] += "A"
            recovery.headers(g, "typing", cue, left, earlier, 1)
            g.edge(False, "shift")
            g.key("b")
            earlier[-1] += "b"
            if mode == "resume":
                recovery.headers(g, "keyup", cue, left, earlier, 1)
                g.key("f11")
                recovery.headers(g, "still-held", cue, left, earlier, 1)
                button(g, False)
                cue = "F11 resume pointer"
            recovery.headers(g, "invited", cue, left, earlier, 1)
            g.edge(True, "f11")
            recovery.headers(g, "press", cue, left, earlier, 1)
            g.edge(False, "f11")
            g.verify_pair("recovered", 1, left, earlier)
            if mode == "spare":
                assert recovery.input_resources(g, folder, images["kernel"], 11, retired=True) == original
                recovery.independent(original, recovery.input_resources(g, folder, images["kernel"], 3))
            else:
                assert recovery.input_resources(g, folder, images["kernel"], 11) == original
            point_at(g, "away", 300, 505)
            point_at(g, "old-target", 1626, 640)
            if mode == "spare":
                button(g, False)  # Release held across the switch to a new pointer.
            point_at(g, "past", 1626, 495)
            point_at(g, "again", 1626, 640)
            g.verify_pair("no-drop", 1, left, earlier)
            point_at(g, "new-grip", 1626, 505)
            button(g, True)
            point_at(g, "new-bottom", 1626, 646)
            button(g, False)
        live[-1] += "QAb"
        g.verify_pair("live", 1, left, live)
        g.key("ret")
        right = live[2:]+["rightQAb", PROMPT]
        g.verify_pair("once", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("selected", 0, left, right)
        g.type("x")
        left[-1] += "x"
        recovery.save_after_remap(g, vm, left, right)
    recovery.reopen_after_remap(folder, path, name, identity)
    assert sha256((folder/"boot.img").read_bytes()).digest() == digest
    print("PASS", name, "rightQAb once and proofx revision 1 after cold boot", flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    select_profile(FUNCTIONAL)
    for case in ("same", "other"):
        with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
            cancel_enter(Path(tmp).resolve(), case)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        interrupt(Path(tmp).resolve())
    for withdraw_pointer in (False, True):
        with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
            blocked_reader(Path(tmp).resolve(), withdraw_pointer=withdraw_pointer)
    for boundary in BOUNDARIES:
        for case in ("same", "other"):
            with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
                cancel_enter(Path(tmp).resolve(), case, boundary)
    for mode in ("control", "resume", "spare"):
        with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
            drag_loss(Path(tmp).resolve(), mode)
