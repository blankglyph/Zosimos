"""Drive only the disposable interactive test window, never desktop-wide input."""
import argparse
from contextlib import contextmanager
import ctypes as c
from hashlib import sha256
from pathlib import Path
import tempfile
import time
import zipfile

from bundle import BUILD
from interactive import attach, machine, status, window
from mvp import ARCHIVE, PRESENTER
from mvp_vm import GRAPHICAL, add_accel, flags, select_profile
from test import recorded_drive
from test_display import monitor, verify_accel
from test_grid import Grid, BANNER, PROMPT, editor_rows
from test_mvp import extract_kit, workflow
from volume import Volume


class XKey(c.Structure):
    _fields_ = [("type", c.c_int), ("serial", c.c_ulong), ("sent", c.c_int),
                ("display", c.c_void_p), ("window", c.c_ulong), ("root", c.c_ulong),
                ("child", c.c_ulong), ("time", c.c_ulong), ("x", c.c_int), ("y", c.c_int),
                ("rx", c.c_int), ("ry", c.c_int), ("state", c.c_uint), ("code", c.c_uint),
                ("same_screen", c.c_int), ("padding", c.c_long*24)]


@c.CFUNCTYPE(c.c_int, c.c_void_p, c.c_void_p)
def capture_error(display, event):
    # Xlib would otherwise exit the harness without unwinding its VM.
    capture_error.failed = True
    return 0


class Image(c.Structure):
    _fields_ = [("width", c.c_int), ("height", c.c_int), ("xoffset", c.c_int),
                ("format", c.c_int), ("data", c.c_void_p), ("byte_order", c.c_int),
                ("bitmap_unit", c.c_int), ("bitmap_bit_order", c.c_int), ("pad", c.c_int),
                ("depth", c.c_int), ("stride", c.c_int), ("bits", c.c_int)]


class Driver:
    names = dict(ctrl="Control_L", ctrl_r="Control_R", shift="Shift_L", bracket_right="bracketright",
                 spc="space", ret="Return", end="End", backspace="BackSpace", left="Left", dot="period")

    def __init__(self, ui, *, measuring=False):
        self.ui = ui
        self.xid = ui.xid
        self.x = x = c.CDLL("libX11.so.6")
        x.XOpenDisplay.restype = c.c_void_p
        x.XSetErrorHandler(capture_error)
        capture_error.failed = False
        self.conn = c.c_void_p(x.XOpenDisplay(None))
        assert self.conn.value
        # A tiny input-only child lets X11 deliver real FocusOut/In events
        # without sending a single shortcut to another desktop application.
        if not measuring:
            self.sink = x.XCreateWindow(self.conn, self.xid, 0, 0, 1, 1, 0, 0, 2, None, 0, None)
            x.XSelectInput(self.conn, self.sink, 3)
            x.XMapWindow(self.conn, self.sink)
            x.XSync(self.conn, 0)
            assert not capture_error.failed, "creating focus sink"
        # A reparenting window manager may finish its initial focus
        # transfer after the first upload, particularly on reconnect.
        time.sleep(.75)
        self.focus(True)

    def focus(self, active):
        self.active = active
        target = self.xid if active else self.sink
        current, revert = c.c_ulong(), c.c_int()
        for _ in range(40):
            capture_error.failed = False
            self.x.XSetInputFocus(self.conn, target, 2, 0)
            self.x.XGetInputFocus(self.conn, c.byref(current), c.byref(revert))
            if not capture_error.failed and current.value == target:
                time.sleep(.05)
                return
            time.sleep(.025)
        raise AssertionError(f"focus transfer failed, target={target}, parent={self.xid}")

    def edge(self, down, name):
        assert self.ui.poll() is None, "presenter exited"
        if self.active and down:
            current, revert = c.c_ulong(), c.c_int()
            self.x.XGetInputFocus(self.conn, c.byref(current), c.byref(revert))
            if current.value != self.xid or capture_error.failed:
                raise AssertionError("benchmark window lost X11 focus")
        symbol = self.x.XStringToKeysym(self.names.get(name, name).encode())
        assert symbol, name
        code = self.x.XKeysymToKeycode(self.conn, symbol)
        assert code, name
        event = XKey(type=2 if down else 3, display=self.conn, window=self.xid,
                     code=code, same_screen=1)
        assert self.x.XSendEvent(self.conn, self.xid, 0, 1 if down else 2, c.byref(event))
        self.x.XFlush(self.conn)

    def verify_window(self, frame):
        # Compare all RGB bytes to the verified guest image during a
        # quiet interval. Never read the root window or save host pixels.
        self.x.XGetImage.restype = c.POINTER(Image)
        for _ in range(40):
            assert self.ui.poll() is None
            image = self.x.XGetImage(self.conn, self.xid, 0, 0, 1920, 1080, c.c_ulong(0xffffffff), 2)
            if image:
                try:
                    assert (image.contents.stride, image.contents.bits, image.contents.byte_order) == (7680, 32, 0)
                    data = c.string_at(image.contents.data, 7680*1080)
                    if all(data[i::4] == frame[2-i::3] for i in range(3)):
                        return
                finally:
                    self.x.XDestroyImage(image)
            time.sleep(.05)
        raise AssertionError("presenter did not restore the guest image")

    def close(self):
        self.x.XCloseDisplay(self.conn)


class Interactive(Grid):
    def edge(self, down, *codes):
        for name in codes if down else reversed(codes):
            self.driver.edge(down, name)

    def send_key(self, *codes):
        self.edge(True, *codes)
        self.edge(False, *codes)

    # Exercise the same acceptance steps without the QMP injection
    # of extra events used to test the guest's internal handoff barrier.
    def edit(self, step, command, text):
        self.type(command+"\n")
        self.lines[-1] += command
        self.lines = (self.lines+editor_rows(text))[-8:]
        self.verify(step)

    def save(self, step, output):
        self.key("ctrl", "s")
        self.lines = self.lines[:-6]+[output, PROMPT]
        self.verify(step)


@contextmanager
def connected(session, g, binary):
    with window(binary, test=True) as (ui, peer):
        session.connect(ui, peer)
        status(ui, "ARMED", 20)
        g.driver = Driver(ui)
        try:
            yield ui
        finally:
            g.driver.close()


@contextmanager
def measured_window(folder, g, log):
    with (BUILD/f"{g.name}.present").open("wb") as records, window(folder / PRESENTER.name, records=records, log=log) as (ui, peer):
        attach(folder, peer)
        peer.close()
        status(ui, "CONNECTED")
        status(ui, "ARMED")
        ui.keyboard = None
        g.driver = Driver(ui, measuring=True)
        try:
            yield ui
            if ui.wait(timeout=5):
                raise AssertionError(f"interactive presenter failed, see {g.name}.log")
        finally:
            g.driver.close()


def recovery(session, g, binary):
    with connected(session, g, binary) as ui:
        g.driver.verify_window(g.verify("boot"))
        g.edge(True, "shift")
        g.key("a")
        g.driver.focus(False)
        g.key("z")
        g.driver.focus(True)
        g.key("b")
        g.lines[-1] += "Ab"
        g.verify("focus-release", timeout=3)
        g.edge(True, "x")
        g.edge(True, "x")
        g.driver.focus(False)
        time.sleep(.65)
        g.driver.focus(True)
        g.lines[-1] += "x"
        g.verify("repeat-cancel", timeout=3)
        print("PASS focus loss, foreign typing, modifier release and duplicate press", flush=True)
        g.driver.active = False
        g.driver.x.XUnmapWindow(g.driver.conn, ui.xid)
        g.driver.x.XSync(g.driver.conn, 0)
        time.sleep(.1)
        g.key("q")
        g.driver.x.XMapRaised(g.driver.conn, ui.xid)
        g.driver.x.XSync(g.driver.conn, 0)
        status(ui, "ARMED")
        g.driver.focus(True)
        g.driver.verify_window(g.verify("after-remap"))
        g.key("y")
        g.lines[-1] += "y"
        g.verify("remapped", timeout=3)
        print("PASS unmap, input suppression, redraw and reactivation", flush=True)
        g.edge(True, "shift")
        g.key("d")
        g.lines[-1] += "D"
        g.verify("before-loss")
        ui.kill()
        ui.wait()
        assert not session.finished(ui)
    with connected(session, g, binary) as ui:
        g.driver.verify_window(g.verify("recovered"))
        g.key("e")
        g.lines[-1] += "e"
        g.verify("release-after-crash", timeout=3)
        print("PASS presenter loss, surviving VM and held shift recovery", flush=True)
        for _ in range(6):
            g.key("backspace")
        g.lines[-1] = PROMPT
        g.verify("erased")
        g.key("ctrl_r", "ret")
        g.verify_pair("right-ctrl", 1, [BANNER, PROMPT], [BANNER, PROMPT])
        g.type("reboot\n")
        g.lines = [BANNER, PROMPT]
        g.verify("boot", timeout=25)
        expected = workflow(g)
        assert ui.wait(timeout=10) == 0 and session.finished(ui)
        return expected


def exercise(accel):
    events = []
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp)
        extract_kit(kit, folder)
        digest = sha256((folder/"boot.img").read_bytes()).digest()
        with monitor(events=events) as (qmp, execute), \
                machine(folder, recorded_drive(flags(accel, paired=True), folder/"boot.img"), qmp) as session:
            g = Interactive(execute, "interactive", single=False)
            verify_accel(execute, accel)
            expected = recovery(session, g, folder / PRESENTER.name)
            assert session.vm.wait(timeout=15) == 0
        assert sha256((folder/"boot.img").read_bytes()).digest() == digest
        saved = Volume(folder/"volume-0.img")
        saved.verify()
        assert saved.read("projects/demo/note") == expected
        app, = saved.read_registrations().values()
        assert app.command == b"greet" and app.digest == sha256(saved.read("downloads/greet.pkg")).digest()
        power = [e.get("data", {}).get("reason") for e in events]
        assert power.count("guest-reset") == 2 and "guest-shutdown" in power, power
        print("PASS interactive keyboard acceptance, reboots, clean shutdown and offline disk")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    add_accel(parser, GRAPHICAL)
    args = parser.parse_args()
    if not __debug__:
        parser.error("enable assertions")
    select_profile(args.accel)
    exercise(args.accel)
