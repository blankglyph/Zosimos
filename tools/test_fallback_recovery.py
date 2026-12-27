"""Exercise the shipped keyboard-only window on a dedicated headless display."""
from contextlib import ExitStack, closing
import ctypes as c
from functools import partial
from hashlib import sha256
import os
from pathlib import Path
import tempfile
import time
from types import SimpleNamespace
from unittest.mock import patch

from storage import exclusive
from test_boot import symbols
from test_display import capture, monitor
from test_focus_return import Keys
from test_grid import BANNER, PROMPT, editor_rows
from test_input_recovery import exit_on_reply, independent, input_resources, local_invitation
from test_interactive import private_window
from test_recovery import during_debug
from test_release import Desktop, prepared, registrations
from test_workspace import ARCHIVE, BUILD, Volume, gone, start


def check_keys(d, screen, session, pid, *held):
    assert screen.name == d.private_display == os.environ["DISPLAY"]
    assert screen.owner(d.xid) == pid and screen.ours(pid)
    assert session.started() == [pid] and session.launcher.poll() is None
    d.check_focus()
    bits = (c.c_ubyte * 32)()
    assert d.x.XQueryKeymap(d.conn, bits)
    actual = {k for k in ("F11", "F12") if bits[d.code(k)//8] & (1 << (d.code(k)%8))}
    assert actual == set(held), (actual, held)
    print("Private focus", "QEMU" if d.active else "test child", sorted(actual), flush=True)


def recover(folder, session, d, screen, pid, case):
    g = session.g
    g.execute = during_debug(g.execute)
    levels = partial(check_keys, d, screen, session, pid)
    levels()
    images = {role: symbols(folder, role) for role in ("keyboard", "kernel")}
    primary = input_resources(g, folder, images["kernel"], 9)
    g.clear("empty")
    g.edit("editor", "edit @projects/note", "first")
    g.type("kept ")
    left, right = g.lines, [BANNER, PROMPT]
    left[-6:] = editor_rows("kept first", column=5)
    g.verify("draft")
    g.key("ctrl", "ret")
    g.verify_pair("other", 1, left, right)
    command = "write @projects/second on"
    g.type(command)
    right[-1] += command
    g.verify_pair("drafts", 1, left, right)
    d.tap("e")
    right[-1] += "e"
    g.verify_pair("ready", 1, left, right)
    exit_on_reply(folder, images, "keyboard", lambda: g.key("ret"))
    first = local_invitation(True)
    confirm = local_invitation(True, confirm=True)
    g.verify_pixels("invitation", first)
    assert input_resources(g, folder, images["kernel"], 9, retired=True) == primary
    independent(primary, input_resources(g, folder, images["kernel"], 2))

    def remains(step, *expected):
        # A single early match could be the previous frame. Check the
        # complete screen after the window has processed the visit.
        time.sleep(.35)
        frame = capture(g.execute, g.name+"-"+step, 1920, 1080, first=False)
        assert any(frame == notice[0][1] for notice in expected), step
        return frame

    if case == "early":
        d.change("F11", True)
        levels("F11")
        remains("too-soon", first)
    held = ["F11"] if case == "early" else []
    d.change("F12", True)
    levels("F12", *held)
    remains("pressed", first)
    if case in ("away", "release-away"):
        d.focus(False)
        levels("F12")
        if case == "release-away":
            d.change("F12", False)
        # QEMU can synthesize a release on blur. Even then it can only
        # advance to the confirmation screen, never to either terminal.
        away = remains("away", first, confirm)
        print("Away screen", "confirmation" if away == confirm[0][1] else "invitation", flush=True)
        remains("still-away", *([confirm] if away == confirm[0][1] else [first, confirm]))
        levels(*(["F12"] if case == "away" else []))
        d.focus(True)
    if case != "release-away":
        d.change("F12", False)
    levels(*held)
    if case == "release-away" and remains("returned", first, confirm) == first[0][1]:
        d.tap("F12")
    g.verify_pixels("confirm", confirm)
    if case == "early":
        remains("early-held", confirm)
        d.change("F11", False)
    levels()
    d.tap("F12")
    d.tap("Return")
    remains("still-stopped", confirm)
    d.change("F11", True)
    levels("F11")
    g.verify_pair("rebuilt", None, left, right)
    d.change("F11", False)
    levels()
    d.tap("b")
    g.key("ret")
    g.verify_pair("blocked", None, left, right)
    g.key("ctrl", "bracket_right")
    g.verify_pair("select", 0, left, right)
    d.tap("x")
    left[-6:] = editor_rows("kept xfirst", column=6)
    g.verify_pair("continued", 0, left, right)
    g.key("ctrl", "s")
    left = left[:-6]+["saved revision 2 (durable)", PROMPT]
    g.verify_pair("saved", 0, left, right)
    g.key("ctrl", "bracket_right")
    g.verify_pair("peer", 1, left, right)
    d.tap("ret")
    right += ["saved revision 1 (durable)", PROMPT]
    g.verify_pair("once", 1, left, right)
    session.finish()
    gone(pid)


def journey(folder, case, display):
    label = "fallback-"+case
    prepared(folder, label)
    disk = folder/"volume-0.img"
    identity = Volume(disk).identity
    boot = sha256((folder/"boot.img").read_bytes()).digest()
    installed = registrations(folder)
    events = []
    screen = Desktop()
    with ExitStack() as cleanup:
        screen.connect(display)
        cleanup.callback(screen.x.XCloseDisplay, screen.at)
        cleanup.enter_context(patch("test_workspace.monitor", partial(monitor, events=events)))
        session = cleanup.enter_context(
            start(folder, label, suite="retry", window="qemu-gtk", env=screen.env,
                  extra=("-gdb", "unix:debug,server=on,wait=off")))
        screen.launcher = session.launcher.pid
        xid, pid = screen.one("QEMU")
        assert session.started() == [pid] and screen.ours(pid)
        assert "QEMU GTK · keyboard only" in session.log.read_text()
        with closing(Keys(SimpleNamespace(poll=session.launcher.poll, xid=xid), display)) as d:
            # Place the private input-only child outside the QEMU window.
            d.x.XDefaultRootWindow.restype = c.c_ulong
            d.x.XReparentWindow(d.conn, d.sink, d.x.XDefaultRootWindow(d.conn), 0, 0)
            d.x.XMapWindow(d.conn, d.sink)
            d.x.XSync(d.conn, 0)
            recover(folder, session, d, screen, pid, case)
    assert [(e["event"], e["data"]["reason"]) for e in events if e["event"] in ("RESET", "SHUTDOWN")] == [
        ("SHUTDOWN", "guest-shutdown")]
    with exclusive(folder):
        v = Volume(disk)
        v.verify()
        assert v.identity == identity and sha256((folder/"boot.img").read_bytes()).digest() == boot
        assert registrations(folder) == installed
        for path, text, rev in [("projects/note", b"kept xfirst", 2), ("projects/second", b"one", 1)]:
            assert v.read(path) == text and v.entries[v.paths[path]][7] == rev
    with start(folder, label+"-cold", suite="retry") as session:
        assert session.vm != pid and len(session.started()) == 1
        session.g.submit("editor", "read @projects/note", "kept xfirst")
        session.g.submit("peer", "read @projects/second", "one")
        session.g.submit("app", "greet", "Hello from a local application!")
        session.finish()
        gone(session.vm)
    print("PASS", label, "fresh confirmation, both drafts, two saves and cold reads", identity, flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    print("Kit", sha256(ARCHIVE.read_bytes()).hexdigest(), flush=True)
    with private_window() as display:
        assert display == os.environ["DISPLAY"] and os.environ["WAYLAND_DISPLAY"] == "zosimos"
        for case in ("away", "release-away", "early", "normal"):
            with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
                journey(Path(tmp).resolve()/"kit", case, display)
