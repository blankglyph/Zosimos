"""Return twice to the packaged GTK window while a key is held or still awaiting delivery."""
from contextlib import closing
import ctypes as c
from hashlib import sha256
import os
from pathlib import Path
import tempfile
import time

from bundle import BUILD
from interactive import machine, window
from mvp import GTK
from mvp_vm import FUNCTIONAL, boot_channel, flags, output_watch, select_profile
from regression_timeline import phase
from test import recorded_drive
from test_display import monitor, verify_accel
from test_grid import BANNER, PROMPT, Grid, editor_rows
from test_hardware_move import A
from test_input_selection import Inconclusive, shutdown
from test_interactive import Driver, capture_error, private_window
from test_offline import NOTE
from test_offline_functional import install
from test_system import guest
from volume import Volume


class Keys(Driver):
    """Use server key levels on the private presenter and its own input-only child."""

    def __init__(self, ui, display):
        assert display == os.environ["DISPLAY"] and os.environ["WAYLAND_DISPLAY"] == "zosimos"
        super().__init__(ui)
        self.private_display = display
        self.xt = c.CDLL("libXtst.so.6")

    def code(self, name):
        result = self.x.XKeysymToKeycode(self.conn, self.x.XStringToKeysym(self.names.get(name, name).encode()))
        assert result, name
        return result

    def check_focus(self):
        assert os.environ["DISPLAY"] == self.private_display and self.ui.poll() is None
        current, revert = c.c_ulong(), c.c_int()
        self.x.XGetInputFocus(self.conn, c.byref(current), c.byref(revert))
        assert current.value == (self.xid if self.active else self.sink) and not capture_error.failed

    def change(self, key, down):
        self.check_focus()
        assert self.xt.XTestFakeKeyEvent(self.conn, self.code(key), down, 0) == 1
        self.x.XSync(self.conn, 0)

    def tap(self, key):
        self.change(key, True)
        self.change(key, False)

    def levels(self, held):
        self.check_focus()
        bits = (c.c_ubyte * 32)()
        assert self.x.XQueryKeymap(self.conn, bits)
        actual = {key for key in ("ret", "shift", "z") if bits[self.code(key)//8] & (1 << (self.code(key)%8))}
        assert actual == held, (actual, held)

    def visit(self, held, *, replace=False):
        self.focus(False)
        self.levels(held)
        if replace:
            self.change("ret", False)
            self.change("shift", False)
            self.change("z", True)
            held = {"z"}
            self.levels(held)
        self.focus(True)
        self.levels(held)
        print("Focus returned with", sorted(held), flush=True)


def pending_key(session, g, keys, key):
    # Let the previous grant expire. Stop only this VM, with no competing input.
    time.sleep(.2)
    assert session.link.pending is None and g.execute("query-status")["running"]
    session.park()
    try:
        assert not g.execute("query-status")["running"]
        keys.change(key, True)
        until = time.monotonic()+2
        while session.link.pending is None and time.monotonic() < until:
            time.sleep(.01)
        request = session.link.pending
        if not request or request[0] & 7:
            raise Inconclusive("INCONCLUSIVE focus return, no pending keyboard check")
        keys.visit({key})
        keys.visit({key})
        if session.link.pending is not request or g.execute("query-status")["running"]:
            raise Inconclusive("INCONCLUSIVE focus return, request did not span both visits")
        print("Both visits before keyboard reply", request.hex(), flush=True)
    finally:
        session.resume()
    assert g.execute("query-status")["running"]


def drafts(session, g, keys, case):
    g.clear("empty")
    g.edit("editor", f"edit @{NOTE}", "base")
    g.type("fresh ")
    left, right = g.lines, [BANNER, PROMPT]
    left[-6:] = editor_rows("fresh base", column=6)
    g.verify("draft")
    g.key("ctrl", "ret")

    def see(step, active=1):
        frame = g.verify_pair(step, active, left[-8:], right[-8:], lost=1 if active is None else None)
        keys.verify_window(frame)

    see("two")
    command = "write @projects/check "
    if case in ("enter", "shift"):
        # Only the presenter sees the last letter. Its first reset must
        # finish before the pause can catch an ordinary keyboard request.
        g.type(command+"fi")
        keys.tap("r")
        right[-1] += command+"fir"
        see("prepared")
        pending_key(session, g, keys, "ret" if case == "enter" else "shift")
        if case == "enter":
            see("uncertain", None)
            keys.tap("b")
            keys.change("ret", False)
            keys.tap("ret")
            see("still-blocked", None)
            keys.change("ctrl", True)
            keys.tap("bracket_right")
            keys.change("ctrl", False)
            see("deliberate")
            text = "fire"
        else:
            see("modifier-only")
            keys.tap("d")
            right[-1] += "d"
            see("lowercase")
            keys.change("shift", False)
            text = "firde"
        keys.tap("e")
        right[-1] += "e"
    else:
        # Keep the already submitted Return down while drafting the next
        # command. In the second window a fresh Shift must still work.
        g.type("echo one")
        right[-1] += "echo one"
        see("before")
        keys.change("ret", True)
        right.extend(["one", PROMPT])
        see("accepted")
        g.type(command)
        keys.change("shift", True)
        keys.tap("a")
        right[-1] += command+"A"
        see("prepared")
        keys.visit({"ret", "shift"})
        if case != "twice":
            keys.tap("b")
            right[-1] += "b"
            see("first-return")
            keys.change("shift", False)
            keys.change("shift", True)
            keys.tap("c")
            right[-1] += "C"
            see("fresh-shift")
        keys.visit({"ret", "shift"}, replace=case == "away")
        keys.tap("d")
        right[-1] += "d"
        see("second-return")
        if case == "away":
            keys.change("z", False)
            keys.tap("z")
            right[-1] += "z"
        else:
            keys.change("ret", False)
            keys.change("shift", False)
        text = {"held": "AbCd", "away": "AbCdz", "twice": "Ad"}[case]
    keys.levels(set())
    assert right[-1] == PROMPT+command+text
    see("ready")
    keys.tap("ret")
    right += ["saved revision 1 (durable)", PROMPT]
    see("single-submit")
    keys.tap("e")
    right[-1] += "e"
    see("next-draft")
    keys.tap("backspace")
    right[-1] = PROMPT
    see("clean")
    g.key("ctrl", "bracket_right")
    see("untouched-editor", 0)
    g.key("ctrl", "s")
    left = left[:-6]+["saved revision 2 (durable)", PROMPT]
    see("saved", 0)
    return text


def journey(folder, display, case):
    name = "focus-return-"+case
    before, _, boot = install(folder, name=name+"-install")
    phase(name)
    events = []
    profile = recorded_drive(flags("tcg", paired=True), folder/"boot.img")
    with monitor(events=events) as (qmp, execute), output_watch([]) as (watch, observe), \
            boot_channel(print, observe=observe) as channel, machine(folder, profile, [*qmp, *channel]) as session:
        session.watch = watch
        g = Grid(execute, name, single=False)
        verify_accel(execute, "tcg")
        with window(folder/GTK.name, session=session) as (ui, peer):
            session.connect(ui, peer)
            g.verify("boot")
            with closing(Keys(ui, display)) as keys:
                keys.levels(set())
                text = drafts(session, g, keys, case)
            g.type("shutdown\n")
            assert ui.wait(timeout=12) == 0 and session.finished(ui)
        assert not session.output_stopped() and session.vm.wait(timeout=15) == 0
    assert [(e["event"], e["data"]["reason"]) for e in events if e["event"] in ("RESET", "SHUTDOWN")] == [
        ("SHUTDOWN", "guest-shutdown")]
    disk = Volume(folder/"volume-0.img")
    disk.verify()
    assert disk.identity == before["volume"]
    for path, body, revision in [(NOTE, "fresh base", 2), ("projects/check", text, 1)]:
        assert disk.read(path) == body.encode() and disk.entries[disk.paths[path]][7] == revision
    print("Stored", NOTE, "revision 2 and projects/check revision 1", flush=True)
    with guest(folder, name+"-cold", A) as (g, vm):
        g.submit("editor", f"read @{NOTE}", "fresh base")
        g.submit("command", "read @projects/check", text)
        g.submit("application", "greet", "Hello from a local application!")
        shutdown(g, vm)
    assert sha256((folder/"boot.img").read_bytes()).digest() == boot
    print("PASS", name, repr(text), "once, both drafts and cold reads", flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    select_profile(FUNCTIONAL)
    with private_window() as private:
        for case in ("held", "away", "twice", "enter", "shift"):
            with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
                journey(Path(tmp).resolve(), private, case)
