"""Exercise a real kernel stop on the shipped headless and private GTK paths."""
from contextlib import closing, nullcontext
import ctypes as c
from hashlib import sha256
import os
from pathlib import Path
import signal
import tempfile
import time
from types import SimpleNamespace
import zipfile

from bundle import BUILD
from interactive import machine, status
from mvp import ARCHIVE, GTK
from mvp_vm import EXCEPTION, OUTPUT_STOPPED, boot_channel, flags, output_watch
import pairing
from test import recorded_drive
from test_choice import question
from test_display import monitor
from test_interactive import Driver, Interactive, check_title, connected, private_window
from test_grid import BANNER, PROMPT, editor_rows
from test_mvp import extract_kit, report_kit
from test_recovery import stats
from test_release import Desktop, Screen, choose, serial_of
from test_workspace import NOTE, OFFLINE, start, written
from volume import Volume

OTHER = "@projects/other"


def until(check):
    end = time.monotonic()+15
    while not (result := check()):
        assert time.monotonic() < end, "missing host observation"
        time.sleep(.03)
    return result


def stop_during_save(g):
    g.submit("original", f"write {NOTE} base", "saved revision 1 (durable)")
    g.submit("neighbor", f"write {OTHER} safe", "saved revision 1 (durable)")
    g.clear("clean")
    g.edit("editor", f"edit {NOTE}", "base")
    g.type("new ")
    left = g.lines
    left[-6:] = editor_rows("new base", column=4)
    g.verify("edited")
    g.key("ctrl", "ret")
    right = [BANNER, PROMPT]
    g.verify_pair("second", 1, left, right)
    g.type("read "+OTHER)
    right[-1] += "read "+OTHER
    g.verify_pair("draft", 1, left, right)
    g.key("ctrl", "bracket_right")
    g.verify_pair("return", 0, left, right)
    # Hold publication open during the stop.
    g.execute("block_set_io_throttle", device="data0", bps=0, bps_rd=0, bps_wr=0,
              iops=0, iops_rd=0, iops_wr=2)
    before = stats(g)
    g.key("ctrl", "s")
    left[-6:] = editor_rows("new base", column=4, status="Saving... You can keep editing.")
    g.verify_pair("saving", 0, left, right)

    inject_at_idle(g)
    pending = stats(g)
    print("Disk at save and interruption", before, pending, flush=True)
    assert pending[1] > before[1] and pending[2] == before[2]


def inject_at_idle(g):
    # Delivery in user mode would test a different path.
    def idle():
        g.execute("stop")
        registers = g.execute("human-monitor-command", **{"command-line": "info registers"})
        if "HLT=1" in registers:
            return True
        g.execute("cont")
    until(idle)
    g.execute("inject-nmi")
    g.execute("cont")


def exercise(folder, name, screen):
    with zipfile.ZipFile(ARCHIVE) as archive:
        extract_kit(archive, folder)
    disk = folder/"volume-0.img"
    with start(folder, name, suite="kernel-stop", window="gtk" if screen else False,
               env=screen.env if screen else ()) as s:
        report_kit(folder)
        print("Boot", sha256((folder/"boot.img").read_bytes()).hexdigest(), "volume", Volume(disk).identity)
        args = Path(f"/proc/{s.vm}/cmdline").read_bytes().split(b"\0")
        assert args[args.index(b"-serial")+1] == b"none"
        if screen:
            screen.launcher = s.launcher.pid
            initial = screen.one("Zosimos - GTK")
        stop_during_save(s.g)
        until(lambda: "fatal kernel exception" in s.log.read_text())
        text = s.log.read_text()
        print(text, flush=True)
        assert "picture is stale" in text and "pending save may not have completed" in text
        assert "storage use" in text and "Work can continue" not in text
        assert s.launcher.poll() is None and len(s.started()) == 1
        assert "HLT=1" in s.g.execute("human-monitor-command", **{"command-line": "info registers"})
        if screen:
            def warning():
                return next(((x, pid) for x, title, pid in screen.windows() if "session stopped" in title), None)
            assert until(warning) == initial
            # Lose a presenter, then explicitly close its replacement.
            os.kill(initial[1], signal.SIGKILL)
            restored = until(lambda: (w := warning()) and w[1] != initial[1] and w)
            screen.close(restored)
        else:
            # Same zero exit as closing QEMU's own window.
            s.g.execute("quit")
        assert s.launcher.wait(timeout=20) != 0 and len(s.started()) == 1, s.log.read_text()
        assert "Session interrupted" in s.log.read_text()
        assert pairing.load(folder)[disk.name]["state"] == "in use"
    volume = Volume(disk)
    volume.verify()
    assert volume.read("projects/other") == b"safe"
    data = volume.read("projects/note")
    assert data in (b"base", b"new base")
    with start(folder, name+"-cold", suite="kernel-stop") as s:
        assert "did not close normally" in s.log.read_text()
        s.g.submit("protected", "read "+NOTE, *OFFLINE)
        choose(s, question(disk, "virtio", serial_of(s)))
        s.g.submit("acknowledged", "read "+OTHER, "safe")
        s.g.submit("checked", "read "+NOTE, data.decode())
        s.finish()
        print("Cold bytes", data, "neighbor safe", flush=True)


def reset(folder):
    with zipfile.ZipFile(ARCHIVE) as archive:
        extract_kit(archive, folder)
    with start(folder, "unexpected-reset", suite="kernel-stop") as s:
        s.g.submit("live", "echo live", "live")
        s.g.execute("system_reset")
        until(lambda: "restarted unexpectedly" in s.log.read_text())
        assert "kernel panic" not in s.log.read_text() and len(s.started()) == 1
        s.g.execute("quit")
        assert s.launcher.wait(timeout=15) != 0
        assert pairing.load(folder)["volume-0.img"]["state"] == "in use"


def reset_keys(folder, display, frontend):
    """Use the actual window for keys. The QMP keyboard would bypass the presenter."""
    assert display == os.environ["DISPLAY"] and os.environ["WAYLAND_DISPLAY"] == "zosimos"
    direct = frontend == "qemu-gtk"
    name = "reset-"+frontend
    screen = Desktop()
    screen.connect(display)
    with zipfile.ZipFile(ARCHIVE) as archive:
        extract_kit(archive, folder)
    with start(folder, name, suite="kernel-stop", window=frontend,
               env={**screen.env, "GDK_BACKEND": "x11"}) as s:
        screen.launcher = s.launcher.pid
        win, pid = screen.one("QEMU" if direct else "Zosimos - GTK")
        assert screen.ours(pid) and direct == (pid == s.vm)
        xt = c.CDLL("libXtst.so.6")
        with closing(Driver(SimpleNamespace(xid=win), measuring=True)) as driver:
            def edge(key, down):
                assert display == os.environ["DISPLAY"] and screen.owner(win) == pid
                driver.require_focus()
                code = driver.x.XKeysymToKeycode(driver.conn, driver.x.XStringToKeysym(key.encode()))
                assert code and xt.XTestFakeKeyEvent(driver.conn, code, int(down), 0)
                driver.x.XSync(driver.conn, 0)
                time.sleep(.025)

            def type_text(text):
                for char in text:
                    key = {"\n": "Return", " ": "space", "/": "slash", "@": "2"}.get(char, char)
                    if char == "@":
                        edge("Shift_L", True)
                    edge(key, True)
                    edge(key, False)
                    if char == "@":
                        edge("Shift_L", False)

            s.g.type = type_text
            s.g.submit("before", "write "+NOTE+" before", "saved revision 1 (durable)")
            s.g.execute("system_reset")
            until(lambda: "restarted unexpectedly" in s.log.read_text())
            if direct:
                assert s.g.execute("query-status")["status"] == "paused"
            else:
                s.g.lines = [BANNER, PROMPT]
                s.g.verify("restarted")
            driver.focus(True)
            before = written(s)
            type_text("write "+NOTE+" after\n")
            time.sleep(1)
            assert written(s) == before
            if direct:
                assert s.g.execute("query-status")["status"] == "paused"
            else:
                s.g.verify("unchanged")
                driver.verify_warning()
                assert any("unexpected restart" in title for _, title, _ in screen.windows())
            print(name, "writes before and after blocked keys", before, written(s), flush=True)
        screen.close((win, pid))
        assert s.launcher.wait(timeout=20) != 0 and len(s.started()) == 1
    disk = folder/"volume-0.img"
    assert pairing.load(folder)[disk.name]["state"] == "in use"
    volume = Volume(disk)
    volume.verify()
    assert volume.read("projects/note") == b"before"
    with start(folder, name+"-cold", suite="kernel-stop") as s:
        s.g.submit("protected", "read "+NOTE, *OFFLINE)
        choose(s, question(disk, "virtio", serial_of(s)))
        s.g.submit("preserved", "read "+NOTE, "before")
        s.finish()


def captured(folder, display, prior_loss):
    # Only the isolated X server uses relative input. Exercise both a
    # direct stop and an upgrade from a synthetic display-only warning.
    with zipfile.ZipFile(ARCHIVE) as archive:
        extract_kit(archive, folder)
    profile = [s.replace("virtio-tablet-pci", "virtio-mouse-pci") for s in flags("tcg", paired=True)]
    stages, messages = [], []
    with output_watch(stages) as (watch, observe), boot_channel(messages.append, observe=observe) as channel, \
            monitor() as (qmp, execute), machine(folder, recorded_drive(profile, folder/"boot.img"),
                                                [*channel, *qmp]) as session:
        session.watch = watch
        g = Interactive(execute, "stop-upgrade" if prior_loss else "stop-capture", single=False)
        with connected(session, g, folder/GTK.name, relative=True) as ui:
            d = g.driver
            d.private_display = display
            g.verify("boot")
            d.move_on_private_screen(700, 500)
            g.key("F10")
            status(ui, "CAPTURED")
            if prior_loss:
                observe(OUTPUT_STOPPED)
                status(ui, "FREE")
                status(ui, "OUTPUT-STOPPED")
                d.verify_warning()
            inject_at_idle(g)
            if not prior_loss:
                status(ui, "FREE")
            status(ui, "SESSION-STOPPED")
            d.verify_warning()
            check_title(d, b"Zosimos - session stopped - close window to exit")
            d.move_on_private_screen(2010, 1130)
            assert d.position() == (2010, 1130)
            assert stages[-1] == EXCEPTION and "fatal kernel exception" in messages[-1]
            print("PASS kernel-stop", g.name, stages, flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with assertions enabled")
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        reset(Path(tmp).resolve())
    with private_window() as display:
        for frontend in ("qemu-gtk", "gtk"):
            with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
                folder = Path(tmp).resolve()/"kit"
                folder.mkdir()
                reset_keys(folder, display, frontend)
        for prior_loss in (False, True):
            with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
                captured(Path(tmp).resolve(), display, prior_loss)
    for name in ("keyboard", "gtk"):
        with tempfile.TemporaryDirectory(dir=BUILD) as tmp, (Screen() if name == "gtk" else nullcontext()) as screen:
            folder = Path(tmp).resolve()/"kit"
            folder.mkdir()
            exercise(folder, name, screen)
