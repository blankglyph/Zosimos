"""Ordinary paired relative GTK on an isolated Weston desktop. No user display."""
from contextlib import closing, contextmanager
from hashlib import sha256
import os
from pathlib import Path
import tempfile
import time
import zipfile

from interactive import window
from test_boot import symbols
from test_focus_return import Keys
from test_grid import Grid
from test_hardware_move import A
from test_input_recovery import exit_on_reply, headers, independent, input_resources, late_button
from test_interactive import (ARCHIVE, BANNER, BUILD, GTK, PROMPT, Interactive, Volume,
                              boot_channel, check_title, editor_rows, extract_kit, flags,
                              machine, monitor, output_watch, private_window, recorded_drive,
                              select_profile, verify_accel)
from test_lifecycle import stopped_frame
from test_recovery import during_debug
from test_system import button, guest


CAPTURED = b"Zosimos - mouse captured - F9 release / F10 toggle"
FREE = b"Zosimos - mouse free - F10 capture / F9 release"


class MouseWindow(Keys):
    def edge(self, down, name):
        self.change(name, down)

    def outside(self, step):
        self.check_focus()
        check_title(self, FREE)
        self.move_on_private_screen(2010, 1130)
        assert self.position() == (2010, 1130), step
        self.move_on_private_screen(700, 500)
        print("Mouse free", step, flush=True)

    def capture(self):
        self.tap("F10")
        check_title(self, CAPTURED)
        assert self.position() == (960, 540)

    @contextmanager
    def pressed(self):
        self.check_focus()
        assert self.xt.XTestFakeButtonEvent(self.conn, 1, True, 0)
        self.x.XSync(self.conn, 0)
        try:
            yield
        finally:
            # Release on the private server even if its presenter exited.
            assert self.private_display == os.environ["DISPLAY"]
            assert self.xt.XTestFakeButtonEvent(self.conn, 1, False, 0)
            self.x.XSync(self.conn, 0)


def silent_guest(session, g, d):
    # No movement or focus change to wake the window. A check really
    # must span the pause. The late grant must not restart capture.
    g.execute("stop")
    try:
        until = time.monotonic()+2
        while session.link.pending not in (b"\xe8", b"\xec"):
            assert time.monotonic() < until, "no outstanding renewal"
            time.sleep(.01)
        request = session.link.pending
        d.outside("silent guest")
        assert session.link.pending is request and g.execute("query-status")["status"] == "paused"
    finally:
        g.execute("cont")
    until = time.monotonic()+3
    while session.link.pending is not None:
        assert time.monotonic() < until, "renewal never drained"
        time.sleep(.01)
    d.outside("late reply")


def interrupted(folder, session, g, d, case):
    g.submit("create", "write @projects/two base", "saved revision 1 (durable)")
    g.clear("clear")
    g.edit("editor", "edit @projects/two", "base")
    g.type("new ")
    left, right = g.lines, [BANNER, PROMPT]
    left[-6:] = editor_rows("new base", column=4)
    g.verify("edited")
    g.key("ctrl", "ret")
    g.verify_pair("second", 1, left, right)
    g.type("echo righ")
    right[-1] += "echo righ"
    g.verify_pair("draft", 1, left, right)
    keyboard = case == "keyboard"
    role, slot = ("keyboard", 9) if keyboard else ("pointer", 11)
    images = {name: symbols(folder, name) for name in ("kernel", role)}
    old = input_resources(g, folder, images["kernel"], slot)
    d.move_on_private_screen(700, 500)
    d.capture()
    d.move_on_private_screen(280, 505)
    g.check_tip("tip", 280, 505)
    check_title(d, CAPTURED)
    if case == "reconnect":
        # Lose the presenter while a real button is held. The guest
        # saw the press select the editor. No peer can send its release.
        with d.pressed():
            g.verify_pair("pressed", 0, left, right)
            check_title(d, CAPTURED)
            d.ui.kill()
            d.ui.wait()
            assert not session.finished(d.ui)
        return left, right
    if case == "silent":
        silent_guest(session, g, d)
    else:
        def invitation(step):
            if keyboard:
                expected = stopped_frame("Keyboard driver stopped", "Press and release F12 to use the spare keyboard.")
                d.verify_window(g.verify_pixels(step, expected))
            else:
                title = "F11 spare pointer" if case == "spare" else "F11 resume pointer"
                d.verify_window(headers(g, step, title, left, right, 1))

        if keyboard:
            exit_on_reply(folder, images, role, lambda: Grid.send_key(g, "ret"))
        else:
            if case == "spare":
                exit_on_reply(folder, images, role, lambda: button(g, True))
            else:
                late_button(g, folder, images)
                d.verify_window(headers(g, "release", "Release buttons", left, right, 1))
                check_title(d, FREE)
            button(g, False)
        invitation("invitation")
        # Observe both title properties before moving or pressing F9.
        d.outside("invitation")
        if not keyboard:
            g.key("t")
            right[-1] += "t"
            invitation("typing")
        d.tap("F10")
        time.sleep(.25)
        d.outside("early F10")
        invitation("pending")
        d.change("F10", True)
        time.sleep(.15)
        invitation("held")
        if keyboard:
            d.change("F12", True)
            invitation("held-f12")
            d.change("F12", False)
            d.verify_window(g.verify_pair("inactive", None, left, right))
        else:
            g.key("F11")
            d.verify_window(headers(g, "restored", "Zosimos  /  Terminal", left, right, 1))
        d.change("F10", False)
        time.sleep(.25)
        d.outside("F10 held across recovery")
        assert input_resources(g, folder, images["kernel"], slot, retired=case != "resume") == old
        if case != "resume":
            independent(old, input_resources(g, folder, images["kernel"], 2 if keyboard else 3))

    return left, right


def fresh_clicks(g, d, left, right):
    # After each movement the host warps to centre. The guest must keep
    # the accumulated position and switch terminals only on a fresh press.
    for step, host, tip, before, after in (
            ("left", (300, 505), (300, 505), 1, 0),
            ("right", (1680, 540), (1020, 505), 0, 1)):
        d.move_on_private_screen(*host)
        g.check_tip("fresh-tip-"+step, *tip)
        assert d.position() == (960, 540)
        d.verify_window(g.verify_pair("fresh-aim-"+step, before, left, right))
        with d.pressed():
            d.verify_window(g.verify_pair("fresh-press-"+step, after, left, right))
        check_title(d, CAPTURED)
        print("Fresh relative click", step, tip, before, after, flush=True)


def finish(g, d, case, left, right):
    if case == "reconnect":
        d.outside("replacement window")
    d.capture()
    if case == "keyboard":
        g.key("ctrl", "bracket_right")
        g.verify_pair("returned-left", 0, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("returned-right", 1, left, right)
    if case == "reconnect":
        g.verify_pair("reconnected", 0, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("returned-right", 1, left, right)
    fresh_clicks(g, d, left, right)
    d.tap("F9")
    d.outside("deliberate release")
    if case in ("keyboard", "silent", "reconnect"):
        g.key("t")
        right[-1] += "t"
    g.key("ret")
    right += ["right", PROMPT]
    g.verify_pair("finished", 1, left, right)
    g.key("ctrl", "bracket_right")
    g.verify_pair("editor-again", 0, left, right)
    g.key("ctrl", "s")
    left = left[:-6]+["saved revision 2 (durable)", PROMPT]
    g.verify_pair("saved", 0, left, right)
    g.type("shutdown\n")


def journey(folder, display, case):
    label = "capture-"+case
    with zipfile.ZipFile(ARCHIVE) as kit:
        extract_kit(kit, folder)
    profile = [s.replace("virtio-tablet-pci", "virtio-mouse-pci") for s in flags("tcg", paired=True)]
    assert sum(s.startswith("virtio-mouse-pci,") for s in profile) == 2
    disk = folder/"volume-0.img"
    identity = Volume(disk).identity
    boot = sha256((folder/"boot.img").read_bytes()).digest()
    with output_watch([]) as (watch, observe), boot_channel(print, observe=observe) as channel, \
            monitor() as (qmp, execute), machine(folder, recorded_drive(profile, folder/"boot.img"),
            [*channel, *qmp, "-gdb", "unix:debug,server=on,wait=off"]) as session:
        session.watch = watch
        g = Interactive(during_debug(execute), label, single=False)
        verify_accel(execute, "tcg")
        for visit in range(2 if case == "reconnect" else 1):
            with window(folder/GTK.name, session=session, relative=True) as (ui, peer):
                session.connect(ui, peer)
                if not visit:
                    g.verify("boot")
                with closing(MouseWindow(ui, display)) as d:
                    g.driver = d
                    if not visit:
                        left, right = interrupted(folder, session, g, d, case)
                        if case == "reconnect":
                            continue
                    finish(g, d, case, left, right)
                    assert ui.wait(timeout=12) == 0 and session.finished(ui)
        assert not session.output_stopped() and session.vm.wait(timeout=15) == 0
    with guest(folder, label+"-cold", A) as (g, vm):
        g.submit("read", "read @projects/two", "new base")
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    v = Volume(disk)
    v.verify()
    assert v.identity == identity and v.read("projects/two") == b"new base"
    assert v.entries[v.paths["projects/two"]][7] == 2
    assert sha256((folder/"boot.img").read_bytes()).digest() == boot
    print("PASS", label, "fresh F10, F9, both drafts and cold revision 2", identity, flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    select_profile("tcg")
    print("Kit", sha256(ARCHIVE.read_bytes()).hexdigest(), flush=True)
    with private_window() as display:
        assert display == os.environ["DISPLAY"] and os.environ["WAYLAND_DISPLAY"] == "zosimos"
        for case in ("resume", "spare", "keyboard", "silent", "reconnect"):
            with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
                journey(Path(tmp).resolve(), display, case)
