"""Drive only the disposable interactive test window, never desktop-wide input."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import ctypes as c
from hashlib import sha256
import os
from pathlib import Path
import select
import subprocess
import tempfile
from threading import Event
import time
import zipfile

from bundle import BUILD
from interactive import attach, machine, status, window
from mvp import ARCHIVE, GTK, PRESENTER
from mvp_vm import (GRAPHICAL, OUTPUT_STOPPED, OUTPUT_WARNING, add_accel, boot_channel, flags,
                    output_watch, select_profile)
from test import recorded_drive
from test_display import monitor, terminal_grid, verify_accel
from test_cursor import native_pixels, reopen_cursor
from desktop_pixels import bar_row
from test_grid import Grid, BANNER, PROMPT, editor_rows, pointer_tip
from test_mvp import extract_kit, workflow
from volume import Volume


# All four sequence values. Matching the low bits alone would also
# admit a capture check (EC) or an arm request (E0).
KEYBOARD_ROOM = (b"\x80", b"\x88", b"\x90", b"\x98")
POINTER_ROOM = (b"\x84", b"\x8c", b"\x94", b"\x9c")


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
                 spc="space", ret="Return", end="End", backspace="BackSpace", left="Left", dot="period",
                 pgdn="Page_Down", pgup="Page_Up", esc="Escape")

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

    def require_focus(self):
        current, revert = c.c_ulong(), c.c_int()
        self.x.XGetInputFocus(self.conn, c.byref(current), c.byref(revert))
        if current.value != self.xid or capture_error.failed:
            raise AssertionError("benchmark window lost X11 focus")

    def edge(self, down, name):
        assert self.ui.poll() is None, "presenter exited"
        if self.active and down:
            self.require_focus()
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

    def verify_warning(self):
        # Sample only the banner in our window on the private desktop.
        self.x.XGetImage.restype = c.POINTER(Image)
        for _ in range(40):
            image = self.x.XGetImage(self.conn, self.xid, 480, 56, 960, 104, c.c_ulong(0xffffffff), 2)
            if image:
                try:
                    assert (image.contents.stride, image.contents.bits, image.contents.byte_order) == (3840, 32, 0)
                    data = c.string_at(image.contents.data, 3840*104)
                    red = data[2::4]
                    if (all(red[row*960+3] == 255 for row in range(104)) and
                            red[960*12:960*45].count(255) > 900 and red[960*54:960*88].count(255) > 600):
                        return
                finally:
                    self.x.XDestroyImage(image)
            time.sleep(.05)
        raise AssertionError("missing persistent display warning")

    def point(self, x, y, button=0, down=False, held=0):
        assert self.ui.poll() is None
        kind, mask = ((4, 4) if down else (5, 8)) if button else (6, 64)
        event = XKey(type=kind, display=self.conn, window=self.xid, x=x, y=y,
                     code=button, state=held << 8, same_screen=1)
        assert self.x.XSendEvent(self.conn, self.xid, 0, mask, c.byref(event))
        self.x.XFlush(self.conn)

    def move_on_private_screen(self, x, y):
        # Only the headless test server runs the relative configuration.
        assert os.environ["DISPLAY"] == self.private_display
        self.x.XWarpPointer(self.conn, 0, self.xid, 0, 0, 0, 0, x, y)
        self.x.XSync(self.conn, 0)
        assert not capture_error.failed

    def check_host_pointer(self, visible):
        # XGetImage excludes the server cursor. On our private server
        # independently check its alpha, including after an outside release.
        assert os.environ["DISPLAY"] == self.private_display

        class Cursor(c.Structure):
            _fields_ = [("x", c.c_short), ("y", c.c_short),
                        ("width", c.c_ushort), ("height", c.c_ushort),
                        ("xhot", c.c_ushort), ("yhot", c.c_ushort),
                        ("serial", c.c_ulong), ("pixels", c.POINTER(c.c_ulong))]

        read = c.CDLL("libXfixes.so.3").XFixesGetCursorImage
        read.restype = c.POINTER(Cursor)
        for _ in range(40):
            image = read(self.conn)
            assert image and not capture_error.failed
            try:
                data = image.contents
                if any(pixel >> 24 for pixel in data.pixels[:data.width*data.height]) == visible:
                    return
            finally:
                self.x.XFree(image)
            time.sleep(.05)
        raise AssertionError(f"expected host cursor visible={visible}")

    def position(self):
        root, child = c.c_ulong(), c.c_ulong()
        rx, ry, x, y, state = (c.c_int() for _ in range(5))
        assert self.x.XQueryPointer(self.conn, self.xid, *(c.byref(field) for field in (root, child, rx, ry, x, y, state)))
        return x.value, y.value

    def close(self):
        self.x.XCloseDisplay(self.conn)


class Interactive(Grid):
    def point_at(self, step, x, y, *, held=0):
        self.driver.point(x, y, held=held)
        self.check_tip(step, x, y)

    def check_tip(self, step, x, y):
        self.driver.require_focus()
        frame = self.verify_pixels(step, pointer_tip(x, y, floating=True), 4)
        self.driver.verify_window(frame)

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
def connected(session, g, binary, *, relative=False, stopped=False):
    with window(binary, test=True, session=session, relative=relative) as (ui, peer):
        session.connect(ui, peer)
        status(ui, "OUTPUT-STOPPED" if stopped else "ARMED", 20)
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


def type_while_moving(g, left, right):
    # A final correct draft can hide two missed paints. Require each state
    # while movement continues. Only the observer uses the guest monitor.
    g.point_at("typing-start", 300, 300)
    moves = 0
    with ThreadPoolExecutor(max_workers=1) as observer:
        for key, expected in (("x", right[:-1] + [right[-1]+"x"]), ("backspace", right)):
            for _ in range(16):
                g.driver.point(301+moves%1200, 300)
                moves += 1
                time.sleep(.001)
            g.send_key(key)
            seen = observer.submit(g.verify_pair, "moving-"+key, 1, left, expected, timeout=4)
            while not seen.done():
                g.driver.point(301+moves%1200, 300)
                moves += 1
                time.sleep(.001)
            seen.result()
    g.check_tip("typing-end", 301+(moves-1)%1200, 300)
    g.driver.verify_window(g.verify_pair("typing-restored", 1, left, right))


def drag_burst(g, left, right, oldest):
    # More than five complete rings. A console reply does not prove
    # the guest received the last coordinate, the up edge or the keys.
    g.point_at("burst-grip", 1626, 640)
    g.driver.point(1626, 640, 1, True)
    g.point_at("burst-start", 1626, 588, held=1)
    start = time.monotonic()
    for i in range(120):
        time.sleep(max(0, start+i/1000-time.monotonic()))
        g.driver.point(1626 if i == 119 else 1625+i%3, 588-round((i+1)*93/120), held=1)
        if i%30 == 15:
            g.send_key("a")
    g.driver.point(1626, 495, 1, False, held=1)
    # The cursor can arrive while the terminal is still applying the keys.
    # The presenter may skip that intermediate frame. Check its complete
    # image against the settled guest, including the same pointer tip.
    tip = pointer_tip(1626, 495)
    g.verify_pixels("burst-tip", tip, 4)
    typed = oldest[:-1]+[oldest[-1]+"aaaa"]
    frame = g.verify_pair("burst-draft", 1, left, typed)
    assert all(frame[i:i+len(rgb)] == rgb for i, rgb in tip), "burst cursor moved"
    g.driver.verify_window(frame)
    g.point_at("burst-free", 1626, 640)
    g.verify_pair("burst-released", 1, left, typed)
    g.key("shift", "pgdn")
    for _ in range(4):
        g.key("backspace")
    g.verify_pair("burst-restored", 1, left, right)


def paused_drag(session, g, left, right, oldest):
    d = g.driver
    g.point_at("paused-grip", 1626, 640)
    d.point(1626, 640, 1, True)
    g.point_at("paused-drag", 1626, 495, held=1)
    g.verify_pair("paused-oldest", 1, left, oldest)
    session.park()
    try:
        for i in range(600):
            d.point(1625+i%3, 495, held=1)
            if i in (48, 112, 224, 352):
                g.send_key("a")
        status(d.ui, "BACKLOG", timeout=2)
        assert session.link.pending in POINTER_ROOM
    finally:
        session.resume()
    typed = oldest[:-1]+[oldest[-1]+"aaaa"]
    g.verify_pair("backlog-keys", 1, left, typed)
    d.point(1626, 640, held=1)
    d.point(1626, 640, 1)
    g.point_at("backlog-free", 1626, 640)
    g.verify_pair("backlog-cancelled", 1, left, typed)
    g.key("shift", "pgdn")
    for _ in range(4):
        g.key("backspace")
    g.verify_pair("backlog-restored", 1, left, right)


def pointing(g, display, session, *, include_load):
    left, history = [BANNER, PROMPT], [BANNER, PROMPT]
    for label in ("one", "two", "three", "four", "five"):
        g.type(f"echo {label}\n")
        history[-1] += f"echo {label}"
        history += [label, PROMPT]
        g.verify_pair("window-"+label, 1, left, history[-8:])
    g.type("echo right")
    history[-1] += "echo right"
    right = history[-8:]
    marker = "-- earlier output / live below --"
    earlier = history[-9:-3]+[marker, right[-1]]
    oldest = history[:6]+[marker, right[-1]]
    g.verify_pair("draft", 1, left, right)
    # The previous presenter died holding the primary button. The new
    # window's first neutral report can change both recovery titles.
    g.point_at("neutral", 1919, 1079)
    g.driver.point(1920, 1079)
    restored = [((1920*1080-1)*3, bar_row(39))]
    for x, lines in [(270, left), (990, right)]:
        restored.extend(terminal_grid(lines, x == 990, area=(x, 368, 660, 344),
                                      title="Zosimos  /  Terminal"))
    clean = g.verify_pixels("off-screen", restored)
    g.driver.verify_window(clean)
    def hover(x, y):
        g.driver.require_focus()
        g.driver.point(x, y)
    native_pixels(g, clean, hover, g.driver.verify_window)
    # Enter the first text pixel. Selection follows the I-beam's center.
    # Clear the glyphs again before checking both complete grids.
    hover(314, 460)
    g.driver.verify_window(g.verify_pixels("text-click", pointer_tip(314, 460, text=True)))
    g.driver.point(314, 460, 1, True)
    # The tip can arrive on the intermediate frame with no focused
    # terminal. Compare the whole presenter only after selection settles.
    g.driver.point(300, 505, held=1)
    g.verify_pair("clicked", 0, left, right)
    g.check_tip("left", 300, 505)
    g.point_at("right", 1020, 505, held=1)
    g.driver.point(1020, 505, 1)
    g.driver.point(1020, 505, 4, True)
    g.driver.point(1020, 505, 4)
    g.verify_pair("inactive-scroll", 0, left, earlier)
    g.type("echo left")
    left[-1] += "echo left"
    g.verify_pair("two-drafts", 0, left, earlier)
    g.driver.point(1020, 505, 1, True)
    g.driver.point(1020, 505, 1)
    g.verify_pair("return-right", 1, left, earlier)
    g.driver.point(1020, 505, 5, True)
    g.driver.point(1020, 505, 5)
    g.verify_pair("back", 1, left, right)
    if include_load:
        type_while_moving(g, left, right)
        drag_burst(g, left, right, oldest)
        if display:
            paused_drag(session, g, left, right, oldest)
    if display:
        g.driver.private_display = display
        g.driver.move_on_private_screen(300, 495)
    for loss in (["leave"] if display else []) + ["escape", "outside", "blur"]:
        g.point_at(loss+"-grip", 1626, 640)
        g.driver.point(1626, 640, 1, True)
        g.driver.point(300, 495, held=1)
        g.verify_pair(loss+"-drag", 1, left, oldest)
        g.check_tip(loss+"-held", 300, 495)
        if loss == "leave":
            g.driver.move_on_private_screen(2010, 1130)
            g.driver.move_on_private_screen(300, 495)
        elif loss == "escape":
            g.key("esc")
        elif loss == "outside":
            g.driver.point(1920, 495, 1, held=1)
        else:
            g.driver.focus(False)
            g.driver.focus(True)
        if loss != "outside":
            g.driver.point(1626, 640, held=1)
            g.driver.point(1626, 640, 1)
        g.point_at(loss+"-return", 1626, 640)
        g.verify_pair(loss+"-cancelled", 1, left, oldest)
        # A fresh click steps once. Only the second may return to live.
        g.point_at(loss+"-arrow", 1626, 668)
        for label, rows in [("single", history[1:7]+oldest[-2:]), ("double", right)]:
            g.driver.point(1626, 668, 1, True)
            g.driver.point(1626, 668, 1)
            g.verify_pair(loss+"-"+label, 1, left, rows)
        if loss == "leave":
            g.key("shift", "pgup")
            g.verify_pair("keyboard-earlier", 1, left, oldest)
            g.key("shift", "pgdn")
            g.verify_pair("keyboard-reset", 1, left, right)
    g.key("shift", "pgup")
    g.verify_pair("before-submit", 1, left, oldest)
    g.key("ret")
    g.verify_pair("visible-command", 1, left, (right+["right", PROMPT])[-8:])
    print("PASS window pointer, inactive wheel, two drafts and interrupted drag", flush=True)


def recovery(session, g, binary, display, *, include_load):
    with connected(session, g, binary) as ui:
        g.driver.verify_window(g.verify("boot"))
        g.edge(True, "shift")
        g.key("a")
        g.lines[-1] += "A"
        g.verify("applied-before-blur")
        g.driver.focus(False)
        g.key("z")
        g.driver.focus(True)
        g.key("b")
        g.lines[-1] += "b"
        g.verify("focus-release", timeout=3)
        g.edge(True, "x")
        g.edge(True, "x")
        g.lines[-1] += "x"
        g.verify("held-before-blur")
        g.driver.focus(False)
        time.sleep(.65)
        g.driver.focus(True)
        g.verify("repeat-cancel", timeout=3)
        print("PASS focus loss, foreign typing, modifier release and duplicate press", flush=True)
        # Exercise repeated returns on the same presentation chain.
        for visit in range(6 if display is None else 1):
            g.driver.active = False
            g.driver.x.XUnmapWindow(g.driver.conn, ui.xid)
            g.driver.x.XSync(g.driver.conn, 0)
            time.sleep(.1)
            g.key("q")
            g.driver.x.XMapRaised(g.driver.conn, ui.xid)
            g.driver.x.XSync(g.driver.conn, 0)
            status(ui, "ARMED")
            g.driver.focus(True)
            g.driver.verify_window(g.verify(f"after-remap-{visit}"))
        g.key("y")
        g.lines[-1] += "y"
        g.verify("remapped", timeout=3)
        print("PASS unmap, input suppression, redraw and reactivation", flush=True)
        g.edge(True, "shift")
        g.key("d")
        g.lines[-1] += "D"
        g.verify("before-loss")
        g.point_at("before-crash", 660, 505)
        g.driver.point(660, 505, 1, True)
        g.point_at("held-crash", 660, 540, held=1)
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
        pointing(g, display, session, include_load=include_load)
        g.type("reboot\n")
        g.lines = [BANNER, PROMPT]
        g.verify("boot", timeout=25)
        def move(x, y):
            g.driver.require_focus()
            g.driver.point(x, y)

        def click(x, y):
            for down in (True, False):
                g.driver.require_focus()
                g.driver.point(x, y, 1, down)

        reopen_cursor(g, move, click, g.driver.verify_window)
        expected = workflow(g)
        assert ui.wait(timeout=10) == 0 and session.finished(ui)
        return expected


def exercise(accel, presenter=PRESENTER, display=None, *, include_load=True):
    events = []
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp)
        extract_kit(kit, folder)
        digest = sha256((folder/"boot.img").read_bytes()).digest()
        with monitor(events=events) as (qmp, execute), output_watch([]) as (watch, observe), \
                boot_channel(print, observe=observe) as channel, \
                machine(folder, recorded_drive(flags(accel, paired=True), folder/"boot.img"), [*qmp, *channel]) as session:
            session.watch = watch
            g = Interactive(execute, "interactive", single=False)
            verify_accel(execute, accel)
            expected = recovery(session, g, folder / presenter.name, display, include_load=include_load)
            assert not session.output_stopped()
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


def relative_window(accel, presenter, display, *, include_load=True):
    """Exercise the ordinary guest, with both pointer roles set to relative."""
    profile = [s.replace("virtio-tablet-pci", "virtio-mouse-pci") for s in flags(accel, paired=True)]
    assert sum(s.startswith("virtio-mouse-pci,") for s in profile) == 2
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp)
        extract_kit(kit, folder)
        with monitor() as (qmp, execute), output_watch([]) as (watch, observe), \
                boot_channel(print, observe=observe) as channel, \
                machine(folder, recorded_drive(profile, folder/"boot.img"), [*qmp, *channel]) as session:
            session.watch = watch
            g = Interactive(execute, "interactive-relative", single=False)
            verify_accel(execute, accel)
            with connected(session, g, folder/presenter.name, relative=True) as ui:
                d = g.driver
                d.private_display = display
                g.verify("boot")
                g.key("ctrl", "ret")
                left, right = [BANNER, PROMPT], [BANNER, PROMPT]
                g.verify_pair("two", 1, left, right)
                d.move_on_private_screen(700, 500)
                g.key("F10")
                status(ui, "CAPTURED")
                assert d.position() == (960, 540)
                # A real X movement, far enough to force recentering, then
                # a reversal. The warp must not reach the guest.
                d.move_on_private_screen(280, 505)
                g.check_tip("negative", 280, 505)
                assert d.position() == (960, 540)
                d.move_on_private_screen(980, 540)
                g.check_tip("reverse", 300, 505)
                d.point(980, 540, 1, True)
                g.verify_pair("click", 0, left, right)
                d.focus(False)
                status(ui, "FREE")
                d.move_on_private_screen(2010, 1130)
                assert d.position() == (2010, 1130)
                d.focus(True)
                d.point(980, 540, 1)
                d.point(1020, 505, 1, True)
                d.point(1020, 505, 1)
                g.type("echo here")
                left[-1] += "echo here"
                g.verify_pair("free", 0, left, right)
                assert d.position() == (2010, 1130)
                g.key("F10")
                status(ui, "CAPTURED")
                d.move_on_private_screen(1020, 505)
                g.check_tip("fresh", 1020, 505)
                g.key("F10")
                status(ui, "FREE")
                g.key("F10")
                status(ui, "CAPTURED")
                # An independent pause never becomes a reconnect pause.
                execute("stop")
                session.park()
                session.resume()
                assert execute("query-status")["status"] == "paused"
                execute("cont")
                session.park()
                try:
                    # Force an unanswered capacity check. Local release
                    # must not wait for this paused VM to reply.
                    for x in (range(961, 981) if include_load else (980,)):
                        d.move_on_private_screen(x, 540)
                    until = time.monotonic()+1
                    while session.link.pending is None:
                        assert time.monotonic() < until, "no pending pointer capacity check"
                        time.sleep(.001)
                    request = session.link.pending
                    assert request in POINTER_ROOM, request
                    g.edge(True, "F9")
                    status(ui, "FREE", timeout=1)
                    d.move_on_private_screen(2010, 1130)
                    assert d.position() == (2010, 1130)
                    assert session.link.pending is request and not execute("query-status")["running"]
                    print("Pointer capacity outstanding across F9", request.hex(), flush=True)
                finally:
                    session.resume()
                g.edge(False, "F9")
                g.key("ret")
                g.verify_pair("preserved", 0, left+["here", PROMPT], right)
                assert not session.output_stopped()
                g.type("shutdown\n")
                assert ui.wait(timeout=12) == 0 and session.finished(ui)
        print("PASS relative capture, reversal, focus loss, F10 and F9 while paused", flush=True)


def display_exit(display, *, late=False):
    """Lose the sole GPU during a captured drag and a real editor save."""
    from test_boot import symbols
    from test_hardware_move import A
    from test_recovery import stats
    from test_retirement import Interrupt, last_transfer
    from test_system import guest

    profile = [s.replace("virtio-tablet-pci", "virtio-mouse-pci") for s in flags("tcg", paired=True)]
    stages, messages = [], []
    enqueued, proceed, published = Event(), Event(), Event()

    def deliver(code):
        # Delay only publication of the guest's own retirement byte.
        if late and code == OUTPUT_STOPPED:
            enqueued.set()
            assert proceed.wait(20)
        observe(code)

    def notify(message):
        messages.append(message)
        if message == OUTPUT_WARNING:
            published.set()

    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp).resolve()
        extract_kit(kit, folder)
        disk = folder/"volume-0.img"
        identity = Volume(disk).identity
        path = "projects/visible"
        images = {name: symbols(folder, name) for name in ("kernel", "display")}
        plan = last_transfer(folder, images, Interrupt("display"))
        with output_watch(stages) as (watch, observe), boot_channel(notify, observe=deliver) as channel, \
                monitor() as (qmp, execute), machine(folder, recorded_drive(profile, folder/"boot.img"),
                    [*channel, *qmp, "-gdb", "unix:debug,server=on,wait=off"]) as session:
            session.watch = watch
            g = Interactive(execute, "interactive-output-late" if late else "interactive-output", single=False)
            verify_accel(execute, "tcg")
            with connected(session, g, folder/GTK.name, relative=True) as ui:
                d = g.driver
                d.private_display = display
                g.verify("boot")
                g.submit("create", f"write @{path} base", "saved revision 1 (durable)")
                g.clear("clear")
                g.edit("editor", f"edit @{path}", "base")
                g.type("new ")
                left, right = g.lines, [BANNER, PROMPT]
                left[-6:] = editor_rows("new base", column=4)
                g.verify("edited")
                g.key("ctrl", "ret")
                g.verify_pair("second", 1, left, right)
                g.type("write @projects/blind draft")
                right[-1] += "write @projects/blind draft"
                g.verify_pair("draft", 1, left, right)
                g.key("ctrl", "bracket_right")
                g.verify_pair("return", 0, left, right)
                d.move_on_private_screen(700, 500)
                g.key("F10")
                status(ui, "CAPTURED")
                d.move_on_private_screen(280, 505)
                g.check_tip("captured", 280, 505)
                d.point(960, 540, 1, True)

                # Keep publication open across the display exit. The before
                # and after writes below must bracket the interruption.
                def throttle(writes):
                    execute("block_set_io_throttle", device="data0", bps=0, bps_rd=0, bps_wr=0,
                            iops=0, iops_rd=0, iops_wr=writes)

                throttle(4)
                start = stats(g)
                g.key("ctrl", "s")
                pending = left[:-6]+editor_rows("new base", column=4, status="Saving... You can keep editing.")
                g.verify_pair("publishing", 0, pending, right)
                assert not session.output_stopped()
                with plan.run(folder):
                    d.move_on_private_screen(975, 540)
                if late:
                    assert enqueued.wait(5) and not session.output_stopped()
                else:
                    status(ui, "FREE", timeout=2)
                    status(ui, "OUTPUT-STOPPED", timeout=2)
                    d.verify_warning()
                stopped = stats(g)
                if not late:
                    d.point(975, 540, 1, False, held=1)
                    g.key("F10")
                    g.key("F12")
                    d.move_on_private_screen(2010, 1130)
                    assert d.position() == (2010, 1130)
                ui.kill()
                ui.wait(timeout=3)
                try:
                    assert not session.finished(ui)
                    if late:
                        assert execute("query-status")["status"] == "paused"
                finally:
                    proceed.set()
                assert published.wait(5) and session.output_stopped() and messages == [OUTPUT_WARNING]
                deadline = time.monotonic()+5
                while not execute("query-status")["running"]:
                    assert late and time.monotonic() < deadline, "waiting for a window to resume"
                    time.sleep(.02)
                if late:
                    print("Paused before publication, running before replacement", stats(g), flush=True)
            with connected(session, g, folder/GTK.name, relative=True, stopped=True) as ui:
                g.driver.verify_warning()
                assert stages.count(OUTPUT_STOPPED) == 1 and execute("query-status")["running"]
                resumed = stats(g)
                stopped_title = b"Zosimos - display stopped - input disabled"
                check_title(g.driver, stopped_title)
                request_close(g.driver, display, subscriber=False)
                throttle(0)
                deadline = time.monotonic()+5
                while (done := stats(g))[2] < start[2]+2:
                    assert time.monotonic() < deadline, (start, stopped, resumed, done)
                    time.sleep(.02)
                print("Save before loss, retirement, replacement and flush", start, stopped, resumed, done, flush=True)
                # Require writes on both sides of retirement. The save can
                # finish before the launcher sees the delayed warning.
                assert start[1] < stopped[1] < done[1] and stopped[1] <= resumed[1] <= done[1]
                assert stopped[2] < done[2] == start[2]+2
                g.driver.verify_warning()
                check_title(g.driver, stopped_title)
                assert session.output_stopped() and execute("query-status")["running"]
                assert not select.select([ui.stdout], [], [], .2)[0], "retired display rearmed"
                execute("quit")
                assert session.vm.wait(timeout=5) == 0
        saved = Volume(disk)
        saved.verify()
        assert saved.identity == identity and saved.entries[saved.paths[path]][7] == 2
        assert saved.read(path) == b"new base" and "projects/blind" not in saved.paths
        with guest(folder, "warning-late-cold" if late else "warning-cold", A) as (cold, vm):
            cold.submit("read", f"read @{path}", "new base")
            cold.submit("absent", "read @projects/blind", "not found", "Check names with ls or collections.")
            cold.type("shutdown\n")
            assert vm.wait(timeout=15) == 0
    if late:
        print("PASS late display warning resumes before replacement and save reopens cold", flush=True)
    else:
        print("PASS display exit releases capture, warning survives replacement and save reopens cold", flush=True)


class ClientMessage(c.Structure):
    _fields_ = [("type", c.c_int), ("serial", c.c_ulong), ("sent", c.c_int),
                ("display", c.c_void_p), ("window", c.c_ulong), ("message", c.c_ulong),
                ("format", c.c_int), ("data", c.c_long * 5), ("padding", c.c_long * 24)]


def request_close(d, display, *, subscriber):
    assert d.active and d.ui.poll() is None and os.environ["DISPLAY"] == display
    x = d.x
    x.XInternAtom.restype = c.c_ulong
    protocols = x.XInternAtom(d.conn, b"WM_PROTOCOLS", 1)
    delete = x.XInternAtom(d.conn, b"WM_DELETE_WINDOW", 1)
    assert protocols and delete
    ev = ClientMessage(type=33, display=d.conn, window=d.xid, message=protocols, format=32)
    ev.data[0] = delete
    # Zero sends to GTK, the window creator. KeyPressMask deliberately
    # selects the separate input subscriber for the cancellation test.
    assert x.XSendEvent(d.conn, d.xid, 0, 1 if subscriber else 0, c.byref(ev))
    x.XSync(d.conn, 0)
    assert not capture_error.failed


def check_title(d, expected):
    # XSync on the sender alone does not wait for GTK's delete-event.
    x = d.x
    x.XInternAtom.restype = c.c_ulong
    names = [x.XInternAtom(d.conn, name, 1) for name in (b"WM_NAME", b"_NET_WM_NAME")]
    assert all(names)
    until = time.monotonic()+5
    while True:
        assert d.ui.poll() is None
        values = []
        for name in names:
            kind, size, n, left = c.c_ulong(), c.c_int(), c.c_ulong(), c.c_ulong()
            data = c.c_void_p()
            assert x.XGetWindowProperty(d.conn, c.c_ulong(d.xid), c.c_ulong(name), c.c_long(0),
                                        c.c_long(128), 0, c.c_ulong(0), c.byref(kind), c.byref(size),
                                        c.byref(n), c.byref(left), c.byref(data)) == 0
            try:
                assert size.value == 8 and not left.value and data.value
                values.append(c.string_at(data, n.value))
            finally:
                if data.value:
                    x.XFree(data)
        assert not capture_error.failed
        if values == [expected, expected]:
            return
        assert time.monotonic() < until, values
        time.sleep(.02)


def held_enter(g, display):
    # A held Return must not submit the next line across a local cancellation.
    def see(step):
        g.driver.verify_window(g.verify(step))

    see("boot")
    g.type("echo one")
    g.lines[-1] += "echo one"
    see("first-draft")
    g.edge(True, "ret")
    g.lines += ["one", PROMPT]
    see("first-complete")
    g.type("echo two")
    g.edge(True, "shift")
    g.key("a")
    g.lines[-1] += "echo twoA"
    see("held-before-close")
    request_close(g.driver, display, subscriber=True)
    g.edge(True, "ret")  # host repeat, no release
    g.key("b")           # lower case witnesses cancellation of the old Shift
    g.lines[-1] += "b"
    see("still-a-draft")
    g.edge(False, "shift")
    g.edge(False, "ret")
    g.key("ret")
    g.lines += ["twoAb", PROMPT]
    see("fresh-once")
    g.key("z")           # positive progress after execution catches extra empty submits
    g.lines[-1] += "z"
    see("next-draft")
    g.key("backspace")
    g.lines[-1] = PROMPT
    see("clear-next")


@contextmanager
def private_guest(name, display):
    """An ordinary packaged window and disposable disk on the private X server."""
    assert display and os.environ["DISPLAY"] == display
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp)
        extract_kit(kit, folder)
        binary = folder/GTK.name
        assert binary.read_bytes() == GTK.read_bytes(), "stale kit presenter"
        profile = recorded_drive(flags("tcg", paired=True), folder/"boot.img")
        with monitor() as (qmp, execute), output_watch([]) as (watch, observe), \
                boot_channel(print, observe=observe) as channel, \
                machine(folder, profile, [*qmp, *channel]) as session:
            session.watch = watch
            g = Interactive(execute, name, single=False)
            verify_accel(execute, "tcg")
            yield session, g, binary
            assert not session.output_stopped() and session.vm.returncode == 0


def local_cancellation(display):
    with private_guest("held-enter", display) as (session, g, binary):
        with connected(session, g, binary) as ui:
            held_enter(g, display)
            g.type("shutdown\n")
            assert ui.wait(timeout=12) == 0 and session.finished(ui)
    print("PASS local cancellation suppresses held Return and Shift until release", flush=True)


def observe_replacement(link):
    """Keep the real socket and record its replies up to release of the old peer."""
    channel, retired = link.channel, link.retired
    replies = []

    class Observed:
        fileno = channel.fileno
        sendall = channel.sendall

        def recv(self, size):
            data = channel.recv(size)
            if link.retired is retired:
                replies.append((link.pending, data))
            return data

    def releasing():
        replies.append(("release", link.pending))
        link.channel = channel

    # The previous relay has joined. This callback runs just before the
    # display socket closes, on the same thread as the real reset.
    retired.callback(releasing)
    link.channel = Observed()
    return replies


def timeout_window(display, *, pointer):
    """One stalled reply crosses the loss of the actual presenter and the next attach."""
    source = "pointer" if pointer else "keyboard"
    with private_guest("timeout-"+source, display) as (session, g, binary):
        link = session.link
        with connected(session, g, binary) as ui:
            g.verify("boot")
            g.type("echo left")
            left, right = [BANNER, PROMPT+"echo left"], [BANNER, PROMPT]
            g.lines = left
            g.verify("left")
            g.key("ctrl", "ret")
            g.verify_pair("two", 1, left, right)
            for word in ("one", "two", "three", "four", "five"):
                g.type("echo "+word+"\n")
                right[-1] += "echo "+word
                right += [word, PROMPT]
                g.verify_pair(word, 1, left, right[-8:])
            g.type("echo ")
            g.edge(True, "shift")
            g.key("a")
            right[-1] += "echo A"
            g.verify_pair("both", 1, left, right[-8:])
            g.point_at("grip", 1626, 640)
            g.driver.point(1626, 640, 1, True)
            g.driver.point(1626, 495, held=1)
            earlier = right[:6]+["-- earlier output / live below --", right[-1]]
            g.verify_pair("earlier", 1, left, earlier)
            g.check_tip("drag", 1626, 495)
            time.sleep(.2)  # Let the last allowance expire before the single next action.
            assert link.pending is None
            # Keep the guest parked through the real socket timeout and the
            # bounded cleanup attempt. Only the next window can resume it.
            session.park()
            assert not g.execute("query-status")["running"]
            if pointer:
                g.driver.point(1626, 640, held=1)
            else:
                g.edge(True, "ret")
            until = time.monotonic()+2
            while link.pending is None:
                assert time.monotonic() < until, source
                time.sleep(.01)
            old = link.pending
            assert old in (POINTER_ROOM if pointer else KEYBOARD_ROOM), old
            ui.kill()
            ui.wait(timeout=3)
            assert not session.finished(ui)
            assert link.pending == old and link.retired is not None
        assert link.retired is not None and not g.execute("query-status")["running"]
        replies = observe_replacement(link)
        with connected(session, g, binary) as ui:
            assert g.execute("query-status")["running"]
            g.driver.verify_window(g.verify_pair("reconnected", 1, left, earlier))
            g.point_at("return", 1626, 640)
            assert link.retired is None and link.pending is None
            print("Replacement", source, replies, flush=True)
            stale, reset, released = replies
            assert stale[0] == old and stale[1] in (old, bytes([old[0]+32]), bytes([old[0]+64]))
            assert reset[0][0] & 3 == 3 and reset[1] == reset[0]
            assert released == ("release", None)
            g.driver.point(1626, 640, 1)
            g.key("b")
            earlier[-1] += "b"
            g.verify_pair("fresh", 1, left, earlier)
            g.point_at("new-arrow", 1626, 668)
            g.driver.point(1626, 668, 1, True)
            g.driver.point(1626, 668, 1)
            g.verify_pair("one-step", 1, left, right[1:7]+earlier[-2:])
            g.key("ret")
            g.verify_pair("once", 1, left, (right[:-1]+[earlier[-1], "Ab", PROMPT])[-8:])
            g.type("shutdown\n")
            assert ui.wait(timeout=12) == 0 and session.finished(ui)
    print("PASS replacement display and fresh input after unanswered", source, flush=True)


def ordinary_close(g, display, send, xt, left, right):
    """Mask-zero WM_DELETE_WINDOW on the private GTK owner with real X server holds."""
    d = g.driver
    assert display and d.private_display == os.environ["DISPLAY"] == display

    def code(key):
        detail = d.x.XKeysymToKeycode(d.conn, d.x.XStringToKeysym(d.names.get(key, key).encode()))
        assert detail
        return detail

    def edge(key, down):
        send(xt.XTestFakeKeyEvent, code(key), down)

    def tap(*keys):
        for key in keys:
            edge(key, True)
            edge(key, False)
            time.sleep(.015)

    def see(step, rows=None):
        d.verify_window(g.verify_pair("wm-"+step, 1, left, rows or right[-8:]))

    def levels(held):
        keys = (c.c_ubyte * 32)()
        assert d.x.XQueryKeymap(d.conn, keys)
        for key in ("ret", "shift"):
            detail = code(key)
            assert bool(keys[detail // 8] & (1 << (detail % 8))) == held, key
        root, child = c.c_ulong(), c.c_ulong()
        fields = [c.c_int() for _ in range(5)]
        assert d.x.XQueryPointer(d.conn, d.xid, *(c.byref(v) for v in (root, child, *fields)))
        assert bool(fields[-1].value & 0x100) == held and not capture_error.failed

    # Both drafts start with a. Build just enough history for a real drag.
    tap("backspace")
    right[-1] = PROMPT
    for word in ("one", "two", "three", "four", "five"):
        tap(*"echo", "spc", *word)
        edge("ret", True)
        if word != "five":
            edge("ret", False)
        right[-1] += "echo "+word
        right += [word, PROMPT]
        see(word)
    tap(*"echo", "spc")
    edge("shift", True)
    tap("a")
    right[-1] += "echo A"
    see("drafts")
    d.move_on_private_screen(1626, 640)
    g.check_tip("wm-grip", 1626, 640)
    send(xt.XTestFakeButtonEvent, 1, True)
    d.move_on_private_screen(1626, 495)
    earlier = right[:6]+["-- earlier output / live below --", right[-1]]
    # Cursor-only switches can precede the scroll. Check the resulting
    # rows before using the guest frame as a full presenter reference.
    see("earlier", earlier)
    g.check_tip("wm-drag", 1626, 495)
    levels(True)
    check_title(d, b"Zosimos - GTK")
    request_close(d, display, subscriber=False)
    check_title(d, b"Zosimos - type shutdown in the guest to exit safely")
    levels(True)
    assert g.execute("query-status")["running"]
    see("advice", earlier)
    # No focus change. The drag and Shift remain live, Return does not repeat.
    d.move_on_private_screen(1626, 640)
    see("continued")
    g.check_tip("wm-return", 1626, 640)
    send(xt.XTestFakeButtonEvent, 1, False)
    tap("b")
    right[-1] += "B"
    see("held")
    edge("shift", False)
    edge("ret", False)
    levels(False)
    tap("c")
    right[-1] += "c"
    see("released")
    tap("ret")
    right += ["ABc", PROMPT]
    see("once")
    tap("z")
    right[-1] += "z"
    see("next")  # progress after the fresh press exposes an extra submission


def native_window(accel, display):
    """Only on the isolated test server. XSendEvent can pass even when
    the GTK connection takes the actual core events from the input thread."""
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp)
        extract_kit(kit, folder)
        profile = recorded_drive(flags(accel, paired=True), folder/"boot.img")
        events = []
        with monitor(events=events) as (qmp, execute), machine(folder, profile, qmp) as session:
            g = Interactive(execute, "interactive-native", single=False)
            verify_accel(execute, accel)
            with window(folder/GTK.name, session=session) as (ui, peer):
                session.connect(ui, peer)
                g.verify("boot")
                d = g.driver = Driver(ui)
                d.private_display = display
                xt = c.CDLL("libXtst.so.6")

                def send(method, code, down):
                    assert os.environ["DISPLAY"] == display and ui.poll() is None
                    current, revert = c.c_ulong(), c.c_int()
                    d.x.XGetInputFocus(d.conn, c.byref(current), c.byref(revert))
                    assert current.value == d.xid and not capture_error.failed
                    assert method(d.conn, code, int(down), 0) == 1
                    d.x.XSync(d.conn, 0)

                try:
                    Grid.send_key(g, "ctrl", "ret")
                    left, right = [BANNER, PROMPT], [BANNER, PROMPT]
                    g.verify_pair("two", 1, left, right)
                    code = d.x.XKeysymToKeycode(d.conn, d.x.XStringToKeysym(b"a"))
                    assert code
                    for down in (True, False):
                        send(xt.XTestFakeKeyEvent, code, down)
                    right[-1] += "a"
                    g.verify_pair("typed", 1, left, right)
                    d.move_on_private_screen(300, 505)
                    g.check_tip("left", 300, 505)
                    d.check_host_pointer(False)
                    send(xt.XTestFakeButtonEvent, 1, True)
                    g.verify_pair("click", 0, left, right)
                    d.move_on_private_screen(2010, 1130)
                    send(xt.XTestFakeButtonEvent, 1, False)
                    d.check_host_pointer(True)
                    for down in (True, False):
                        send(xt.XTestFakeKeyEvent, code, down)
                    left[-1] += "a"
                    g.verify_pair("left-draft", 0, left, right)
                    d.move_on_private_screen(1020, 505)
                    g.check_tip("right", 1020, 505)
                    d.check_host_pointer(False)
                    for down in (True, False):
                        send(xt.XTestFakeButtonEvent, 1, down)
                    g.verify_pair("back", 1, left, right)
                    events.clear()
                    ordinary_close(g, display, send, xt, left, right)
                    assert ui.poll() is None and session.vm.poll() is None
                    for key in ("backspace", *"shutdown", "ret"):
                        Grid.send_key(g, key)
                        time.sleep(.025)
                    assert ui.wait(timeout=12) == 0 and session.finished(ui)
                finally:
                    d.close()
        power = [(e["event"], e["data"]["reason"]) for e in events if e["event"] in ("RESET", "SHUTDOWN")]
        assert power == [("SHUTDOWN", "guest-shutdown")], power
    print("GTK mask-zero close preserved both drafts, held input and deliberate shutdown", flush=True)
    print("PASS GTK server input, focus, outside release and fresh click", flush=True)


@contextmanager
def private_window():
    """Allow real focus changes on an isolated X desktop even without a seat."""
    from unittest.mock import patch
    from test_release import Screen
    with Screen() as screen:
        # Rootless Weston takes focus back immediately on a headless host.
        # Run a dedicated X server on that same private Wayland socket.
        env = dict(os.environ, **screen.env, WAYLAND_DISPLAY="zosimos")
        with subprocess.Popen(["Xwayland", "-displayfd", "1", "-nolisten", "tcp",
                               "-geometry", "2200x1240", "-noreset"],
                              env=env, stdout=subprocess.PIPE) as server:
            try:
                assert select.select([server.stdout], [], [], 10)[0], "Xwayland not ready"
                number = server.stdout.readline().strip()
                assert number.isdigit() and server.poll() is None
                name = ":"+number.decode()
                assert name not in (screen.name, os.environ.get("DISPLAY"))
                with patch.dict(os.environ, env | dict(DISPLAY=name)):
                    yield name
            finally:
                server.terminate()
                try:
                    server.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    add_accel(parser, GRAPHICAL)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--gtk", action="store_true", help="exercise the GTK presenter on a private desktop")
    mode.add_argument("--gtk-functional", action="store_true",
                      help="private GTK on TCG without the motion burst and backlog trials")
    mode.add_argument("--vulkan-functional", action="store_true",
                      help="visible native absolute Vulkan on KVM without load trials")
    args = parser.parse_args()
    if not __debug__:
        parser.error("enable assertions")
    if args.gtk_functional and args.accel != "tcg":
        parser.error("--gtk-functional requires --accel tcg")
    if args.vulkan_functional and args.accel != "kvm":
        parser.error("--vulkan-functional requires --accel kvm")
    select_profile(args.accel)
    if args.gtk or args.gtk_functional:
        if args.gtk_functional:
            print("Functional GTK only. Motion burst and backlog trials excluded.", flush=True)
        with private_window() as display:
            native_window(args.accel, display)
            relative_window(args.accel, GTK, display, include_load=not args.gtk_functional)
            if args.accel == "tcg":
                local_cancellation(display)
                timeout_window(display, pointer=True)
                timeout_window(display, pointer=False)
                display_exit(display)
                display_exit(display, late=True)
            exercise(args.accel, GTK, display, include_load=not args.gtk_functional)
    else:
        exercise(args.accel, include_load=not args.vulkan_functional)
