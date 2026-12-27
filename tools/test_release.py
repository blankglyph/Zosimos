"""Choose an unrecognized disk image through the packaged launcher, then interrupt, reboot and restart it.

The extracted kit runs unchanged. Only its QEMU command gets a test monitor and
no window. A relay between the launcher and QEMU can stop one exact message, so
an interruption happens at that point and not at a guessed time.
"""
import ctypes as c
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import zipfile

from fixture_io import copy_entry, copy_image
from bundle import BUILD
from desk import Desk
from mvp import ARCHIVE
from test_choice import ASK, KEPT, LOCKED, PICK, SAME, TEMPORARY, UNSURE, USED, answer, ask, question, row
from test_grid import BANNER, DRAFT_NOTICE, PROMPT, Grid, editor_rows
from test_interactive import XKey, capture_error
from test_mvp import extract_kit
from test_workspace import NOTE, OFFLINE, alive, gone, snapshot, start, written
from volume import Volume

REASON = "different file"
STOPPED = "Command stopped. Check for changes."


def relay(point, pids, qemu, *args):
    """Stand between the shipped launcher and QEMU. Kill one of them when a chosen message passes."""
    launcher = os.getppid()
    ours, theirs = {}, {}
    for i, arg in enumerate(args):
        if match := re.fullmatch(r"socket,id=(release|answer),fd=(\d+)", arg):
            name, old = match[1], int(match[2])
            ours[name] = socket.socket(fileno=old)
            end, theirs[name] = socket.socketpair()
            ours[name+"-vm"] = end
            os.set_inheritable(theirs[name].fileno(), True)
            args = (*args[:i], f"socket,id={name},fd={theirs[name].fileno()}", *args[i+1:])
    if point == "fault":
        # The drive under the image fails as gone.conf says. The launcher cannot tell.
        args = [re.sub(r"file=(/proc/self/fd/\d+,snapshot=on)", rf"file=blkdebug:{Path(pids).parent}/gone.conf:\1", a) for a in args]
    vm = subprocess.Popen([qemu, *args], close_fds=False)
    with open(pids, "a") as f:
        print(vm.pid, file=f)
    for end in theirs.values():
        end.close()

    def forward(source, target, act):
        pending = b""
        while data := source.recv(65536):
            pending += data
            while pending:
                line, mark, rest = pending.partition(b"\n") if act is not answered else (pending, b"", b"")
                if act is not answered and not mark:
                    break
                pending = rest
                if act(line):
                    target.sendall(line+mark)
        target.shutdown(socket.SHUT_WR)

    def stop(who):
        os.kill(who, signal.SIGKILL)
        return False  # The message never arrives.

    def asked(line):
        return stop(launcher if point == "commit" else vm.pid) if point in ("commit", "vm") and b'"block-commit"' in line else True

    def replied(line):
        return stop(launcher) if point == "ready" and b'"BLOCK_JOB_READY"' in line else True

    def answered(_):
        return stop(launcher) if point == "answer" else True

    if ours:
        for source, target, act in (("release", "release-vm", asked), ("release-vm", "release", replied), ("answer", "answer-vm", answered)):
            threading.Thread(target=quiet, args=(forward, ours[source], ours[target], act), daemon=True).start()
    code = vm.wait()
    sys.exit(code if code >= 0 else 128-code)


def quiet(forward, *args):
    try:
        forward(*args)
    except OSError:
        pass


class Copy:
    """One disposable copy of the prepared kit. Copying makes its image a different file, so it is not recognized."""
    suite, KIND = "release", "virtio"
    LOST = "Flush failed. Check storage and retry."  # what shutdown says once this kind of drive has failed

    def __init__(self, base, name):
        self.root = base.parent/name
        self.root.mkdir()
        self.folder, self.name = self.root/"kit", name
        shutil.copytree(base, self.folder, copy_function=copy_entry)
        self.disk = self.folder/"volume-0.img"
        self.held = snapshot(self.folder)

    def start(self, step, point=None, **options):
        if point:
            options["relay"] = (sys.executable, Path(__file__).resolve(), "--relay", point, self.root/"pids")
        return start(self.folder, f"{self.name}-{step}" if step else self.name, suite=self.suite, **options)

    def asks(self, s):
        """The question this boot must show. The launcher gives the disk a new serial at every start."""
        text = s.log.read_text()
        assert REASON in text and "(CF)" in text and "storage use" in text, text
        return question(self.disk, self.KIND, serial_of(s))

    def unchanged(self, disk=False):
        """Neither the kit, its records nor, unless a person used it, its disk may change."""
        now = snapshot(self.folder)
        assert now[1:] == self.held[1:]
        assert (now[0] != self.held[0]) == disk

    def text(self):
        volume = Volume(self.disk)
        volume.verify()
        return volume.read("projects/note").decode()


def registrations(folder):
    return [(a.command, a.digest) for a in Volume(folder/"volume-0.img").read_registrations().values()]


def serial_of(s):
    line = Path(f"/proc/{s.vm}/cmdline").read_bytes().decode().split("\0")
    return re.search("serial=(ZOS-[0-9A-F]+)", next(a for a in line if "drive=data0" in a))[1]


def choose(s, asked, step="chosen"):
    ask(s.g, step+"-question", *asked)
    began = time.monotonic()
    answer(s.g, step, "yes\n", USED)
    return time.monotonic()-began


def rebooted(s, name):
    """The old VM ended and the launcher started a new one."""
    until = time.monotonic()+20
    while len(s.started()) < 2:
        assert time.monotonic() < until and s.launcher.poll() is None, s.log.read_text()
        time.sleep(.02)
    old, new = s.started()
    gone(old)
    s.g = Grid(s.g.execute, f"release-{name}")
    assert alive(new)


def chosen(base):
    """Choose, keep the temporary draft, run the installed app beside a save, shut down. The next start asks again."""
    kit = Copy(base, "chosen")
    with kit.start("first") as s:
        g, asked = s.g, kit.asks(s)
        g.submit("offline", f"read {NOTE}", *OFFLINE)
        g.submit("temporary", f"write {TEMPORARY} safe", "saved revision 1 (volatile)")
        g.edit("draft", f"edit {TEMPORARY}", "safe")
        g.type("my ")
        left, right = g.lines, [BANNER, PROMPT]
        left[-6:] = editor_rows("my safe", column=3)
        g.verify("typed")
        g.key("ctrl", "ret")
        g.verify_pair("second", 1, left, right)
        g.type("storage use\n")
        right = [BANNER, PROMPT+"storage use", *asked]
        g.verify_pair("question", 1, left, right)
        assert written(s) == 0 and snapshot(kit.folder) == kit.held
        g.type("yes\n")
        right = (right[:-1]+[ASK+"yes", USED, PROMPT])[-8:]
        g.verify_pair("online", 1, left, right)
        g.type("greet --wait\n")
        right = (right[:-1]+[PROMPT+"greet --wait", "Waiting. Press Ctrl+C to stop.", ""])[-8:]
        g.verify_pair("running", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("back", 0, left, right)
        g.key("ctrl", "s")
        left = left[:-6]+["saved revision 2 (volatile)", PROMPT]
        g.verify_pair("draft-saved", 0, left, right)
        g.type(f"write {NOTE} chosen\n")
        left = (left[:-1]+[PROMPT+f"write {NOTE} chosen", "saved revision 2 (durable)", PROMPT])[-8:]
        g.verify_pair("durable", 0, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("refocus", 1, left, right)
        g.key("ctrl", "c")
        right = (right[:-1]+[STOPPED, PROMPT])[-8:]
        g.verify_pair("stopped", 1, left, right)
        s.finish()
        text = s.log.read_text()
        assert len(s.started()) == 1 and "Zosimos shut down." in text and "asks about this disk again" in text, text
    kit.unchanged(disk=True)
    assert kit.text() == "chosen" and registrations(kit.folder) == registrations(base)
    with kit.start("again") as s:
        s.g.submit("offline", f"read {NOTE}", *OFFLINE)
        choose(s, kit.asks(s))
        s.g.submit("kept", f"read {NOTE}", "chosen")
        s.g.submit("app", "greet", "Hello from a local application!")
        s.finish()
    kit.unchanged(disk=True)


def declined(base):
    """Say no, reboot inside the same protected VM, then shut down. Nothing changes and nothing restarts."""
    kit = Copy(base, "declined")
    with kit.start("") as s:
        asked = kit.asks(s)
        ask(s.g, "question", *asked)
        s.g.key("esc")
        answer(s.g, "escape", "", KEPT, echo="")
        s.g.type("reboot\n")
        s.g.lines = [BANNER, PROMPT]
        s.g.verify("boot", timeout=25)
        s.g.submit("offline", f"read {NOTE}", *OFFLINE)
        assert kit.asks(s) == asked and written(s) == 0
        s.finish()
        assert len(s.started()) == 1 and "session ends" not in s.log.read_text()
    kit.unchanged()


def reboot(base):
    """A reboot ends the choice. Drafts still hold it back, saves survive, and a new protected VM asks again."""
    kit = Copy(base, "reboot")
    with kit.start("") as s:
        g, first = s.g, serial_of(s)
        choose(s, kit.asks(s))
        g.submit("save", f"write {NOTE} second", "saved revision 2 (durable)")
        g.edit("editor", f"edit {NOTE}", "second")
        g.type("my ")
        g.lines[-6:] = editor_rows("my second", column=3)
        g.verify("dirty")
        g.key("ctrl", "c")
        g.lines = (g.lines+[STOPPED, DRAFT_NOTICE, PROMPT])[-8:]
        g.verify("kept")
        g.submit("blocked", "reboot", "Checking jobs and flushing storage...", "Recover or discard the draft first.")
        assert len(s.started()) == 1 and alive(s.vm)
        g.submit("discard", "edit discard draft", "Draft discarded.")
        g.type("reboot\n")
        rebooted(s, "reboot-next")
        assert "Zosimos restarted, so the disk is protected again." in s.log.read_text() and serial_of(s) != first
        kit.unchanged(disk=True)
        held = snapshot(kit.folder)
        s.g.submit("offline", f"write {NOTE} risky", *OFFLINE)
        assert snapshot(kit.folder) == held and written(s) == 0
        choose(s, kit.asks(s))
        s.g.submit("survived", f"read {NOTE}", "second")
        s.finish()
        time.sleep(1)
        assert len(s.started()) == 2, "shutdown started another VM"
    kit.unchanged(disk=True)


def stranded(base):
    """The new VM cannot start after a reboot. The launcher says so, and the disk keeps every durable save."""
    kit = Copy(base, "stranded")
    with kit.start("only") as s:
        choose(s, kit.asks(s))
        s.g.submit("save", f"write {NOTE} second", "saved revision 2 (durable)")
        wrapper = kit.root/"qemu"
        wrapper.write_text("#!/bin/sh\nexit 1\n")
        s.g.type("reboot\n")
        assert s.launcher.wait(timeout=20) not in (0, None)
        text = s.log.read_text()
        assert "protected again" in text and "Cannot start Zosimos." in text, text
    kit.unchanged(disk=True)
    with kit.start("next") as s:
        choose(s, kit.asks(s))
        s.g.submit("survived", f"read {NOTE}", "second")
        s.finish()


def twins(base, order):
    """A second copy is attached before or after the launcher's own disk. Only the named one is used."""
    kit = Copy(base, "twins-"+order)
    other = kit.root/"other.img"
    copy_image(kit.disk, other)
    held, slot = other.read_bytes(), dict(before="03", after="0b")[order]
    extra = ["-drive", f"if=none,format=raw,id=other,file={other},snapshot=on",
             "-device", f"virtio-blk-pci,disable-legacy=on,drive=other,serial=OTHER-COPY-22222222,addr={slot}.0"]
    with kit.start("", extra=extra) as s:
        serial = serial_of(s)
        rows = {"mine": serial, "other": "OTHER-COPY-22222222"}
        names = ["other", "mine"] if order == "before" else ["mine", "other"]
        listed = [row(n+1, "virtio", kit.disk, rows[name]) for n, name in enumerate(names)]

        def pick(step, name, *out):
            number = names.index(name)+1
            ask(s.g, step+"-list", *listed, SAME, PICK)
            s.g.type(f"{number}\n")
            asked = question(kit.disk, "virtio", rows[name], number)
            s.g.lines[-1] += str(number)
            s.g.lines = (s.g.lines+asked)[-8:]
            s.g.verify(step+"-question")
            answer(s.g, step, "yes\n", *out)

        # The launcher never attached this one, so it cannot vouch for it.
        pick("other", "other", *LOCKED)
        s.g.submit("offline", f"read {NOTE}", *OFFLINE)
        assert written(s) == 0
        pick("mine", "mine", USED)
        s.g.submit("save", f"write {NOTE} chosen", "saved revision 2 (durable)")
        s.finish()
    kit.unchanged(disk=True)
    assert kit.text() == "chosen" and other.read_bytes() == held


def interrupted(base, point, kind=Copy):
    """Lose the launcher at one exact message of the handover. Zosimos never uses the disk without its answer."""
    kit = kind(base, "lost-"+point)
    with kit.start("only", None if point == "question" else point) as s:
        g = s.g
        g.submit("temporary", f"write {TEMPORARY} safe", "saved revision 1 (volatile)")
        ask(g, "question", *kit.asks(s))
        if point == "question":
            s.launcher.kill()
        answer(g, "unsure", "yes\n", *UNSURE)
        assert s.launcher.wait(timeout=5) == -signal.SIGKILL and alive(s.vm)
        g.submit("offline", f"write {NOTE} risky", *OFFLINE)
        g.submit("kept", f"read {TEMPORARY}", "safe")
        assert written(s) == 0
        kit.unchanged()
        # Protection had already ended after the answer. Even without a launcher no later boot may run with it.
        Desk(g).asks("reboot" if point == "answer" else "shutdown")
        g.type("yes\n")
        gone(s.vm)
    kit.unchanged()
    with kit.start("next") as s:
        choose(s, kit.asks(s))
        s.g.submit("base", f"read {NOTE}", "first")
        s.finish()


def lost_vm(base, kind=Copy):
    """The VM dies in the middle of the handover. The launcher explains it and the disk is as before."""
    kit = kind(base, "lost-vm")
    with kit.start("only", "vm") as s:
        ask(s.g, "question", *kit.asks(s))
        s.g.type("yes\n")
        assert s.launcher.wait(timeout=20) not in (0, None)
        text = s.log.read_text()
        assert "stopped without a Zosimos shutdown" in text and "Cannot start" not in text and len(s.started()) == 1, text
    kit.unchanged()


def saving(base, kind=Copy):
    """Lose launcher and VM between the first and last write of a save on a chosen disk."""
    kit = kind(base, "saving")
    with kit.start("only") as s:
        choose(s, kit.asks(s))
        s.g.submit("full", f"write {NOTE} second", "saved revision 2 (durable)")
        whole = written(s)
        s.g.execute("block_set_io_throttle", device="data0", bps=0, bps_rd=0, bps_wr=0, iops=0, iops_rd=0, iops_wr=4)
        s.g.type(f"write {NOTE} third\n")
        until = time.monotonic()+10
        while written(s) < whole+whole//2:
            assert time.monotonic() < until
            time.sleep(.02)
        s.launcher.kill()
        assert s.launcher.wait(timeout=5) == -signal.SIGKILL and alive(s.vm)
        at = written(s)-whole
        os.kill(s.vm, signal.SIGKILL)
        gone(s.vm)
        assert 0 < at < whole
        print(f"Launcher and VM lost after {at} of {whole} writes", flush=True)
    kit.unchanged(disk=True)
    kept = kit.text()
    assert kept in ("second", "third")
    with kit.start("next") as s:
        s.g.submit("offline", f"read {NOTE}", *OFFLINE)
        choose(s, kit.asks(s))
        s.g.submit("kept", f"read {NOTE}", kept)
        s.finish()


def slow(base):
    """A disk that answers 30 reads a second. The other terminal keeps its pace before and after the answer."""
    kit = Copy(base, "slow")
    with kit.start("") as s:
        g, asked = s.g, kit.asks(s)
        left, right = [BANNER, PROMPT], [BANNER, PROMPT]
        g.key("ctrl", "ret")
        g.verify_pair("second", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("first", 0, left, right)

        def meanwhile(step, revision, completed):
            """Work in the right terminal while the left one waits for the disk."""
            nonlocal right
            g.key("ctrl", "bracket_right")
            g.verify_pair(step+"-switched", 1, left, right, timeout=2)
            began = time.monotonic()
            g.type(f"write {TEMPORARY} safe{revision}\n")
            right = (right[:-1]+[PROMPT+f"write {TEMPORARY} safe{revision}", f"saved revision {revision} (volatile)", PROMPT])[-8:]
            g.verify_pair(step+"-working", 1, left, right, timeout=2)
            took = time.monotonic()-began
            # The sibling saved while the disk was still busy. The disk
            # may finish before the focus change reaches the display.
            g.key("ctrl", "bracket_right")
            g.verify_pair(step+"-back", 0, left, right, timeout=2, left_after=completed)
            return took

        g.execute("block_set_io_throttle", device="data0", bps=0, bps_rd=0, bps_wr=0, iops=0, iops_rd=30, iops_wr=0)
        g.type("storage use\n")
        left = [BANNER, PROMPT+"storage use", ""]
        question_rows = left[:-1]+asked
        times = [meanwhile("before", 1, question_rows)]
        left = question_rows
        g.verify_pair("question", 0, left, right, timeout=30)
        g.type("yes\n")
        left = (left[:-1]+[ASK+"yes", ""])[-8:]
        online = (left[:-1]+[USED, PROMPT])[-8:]
        times.append(meanwhile("after", 2, online))
        assert max(times) < 2
        left = online
        g.verify_pair("online", 0, left, right, timeout=30)
        g.execute("block_set_io_throttle", device="data0", bps=0, bps_rd=0, bps_wr=0, iops=0, iops_rd=0, iops_wr=0)
        g.type(f"write {NOTE} second\n")
        left = (left[:-1]+[PROMPT+f"write {NOTE} second", "saved revision 2 (durable)", PROMPT])[-8:]
        g.verify_pair("saved", 0, left, right)
        s.finish()
    kit.unchanged(disk=True)
    assert kit.text() == "second"


class Desktop:
    """The person's own X desktop. It looks at and closes only windows that belong to the launcher under test."""
    launcher = None

    def __enter__(self):
        self.connect(os.environ["DISPLAY"])
        return self

    def __exit__(self, *_):
        pass

    env = property(lambda self: dict(DISPLAY=self.name))

    def connect(self, name):
        self.name = name
        self.x = c.CDLL("libX11.so.6")
        self.x.XOpenDisplay.restype = self.x.XDefaultRootWindow.restype = self.x.XInternAtom.restype = c.c_void_p
        self.at = c.c_void_p(self.x.XOpenDisplay(name.encode()))
        assert self.at.value
        # A window can vanish between listing and naming it.
        self.x.XSetErrorHandler(capture_error)

    def ours(self, process):
        """Whether the launcher under test started this process, directly or through another one."""
        while process and process != self.launcher:
            try:
                process = int(Path(f"/proc/{process}/stat").read_text().rpartition(")")[2].split()[1])
            except OSError:
                return False
        return bool(process)

    def owner(self, window):
        kind, size, n, left, data = c.c_ulong(), c.c_int(), c.c_ulong(), c.c_ulong(), c.POINTER(c.c_ulong)()
        self.x.XGetWindowProperty(self.at, c.c_ulong(window), self.atom(b"_NET_WM_PID"), c.c_long(0), c.c_long(1), 0, c.c_ulong(0),
                                  c.byref(kind), c.byref(size), c.byref(n), c.byref(left), c.byref(data))
        return data[0] if n.value else None

    def atom(self, name):
        return c.c_ulong(self.x.XInternAtom(self.at, name, 0))

    def windows(self):
        """Every titled window of the launcher under test, at any depth below the root, with its process."""
        found, look = [], [self.x.XDefaultRootWindow(self.at)]
        while look:
            window = c.c_ulong(look.pop())
            name, root, parent, below, n = c.c_char_p(), c.c_ulong(), c.c_ulong(), c.POINTER(c.c_ulong)(), c.c_uint()
            if self.x.XFetchName(self.at, window, c.byref(name)) and b"Zosimos" in (name.value or b"") and self.ours(owner := self.owner(window.value)):
                found.append((window.value, name.value.decode(), owner))
            if self.x.XQueryTree(self.at, window, c.byref(root), c.byref(parent), c.byref(below), c.byref(n)):
                look.extend(below[:n.value])
        return found

    def one(self, title, other=None):
        """The only window there is, as its number and process. X can give a new window an old number."""
        until = time.monotonic()+15
        while True:
            found = self.windows()
            if len(found) == 1 and title in found[0][1] and (not other or found[0][2] != other[1]):
                return found[0][0], found[0][2]
            assert time.monotonic() < until, found
            time.sleep(.05)

    def close(self, shown):
        """What a click on the window's close button sends."""
        window, _ = shown
        event = (c.c_long*24)()
        message = c.cast(event, c.POINTER(XKey)).contents
        message.type, message.display, message.window = 33, self.at, window
        # A client message has its type, format and data where a key has its root and later fields.
        event[5], event[6], event[7] = self.atom(b"WM_PROTOCOLS").value, 32, self.atom(b"WM_DELETE_WINDOW").value
        assert self.x.XSendEvent(self.at, c.c_ulong(window), 0, c.c_long(0), event)
        self.x.XSync(self.at, 0)


class Screen(Desktop):
    """A private off-screen desktop with its own X server. Nothing reaches the person's screen, keyboard or windows."""
    def __enter__(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="zosimos-")
        run = Path(self.tmp.name)
        clean = {k: v for k, v in os.environ.items() if k not in ("DISPLAY", "WAYLAND_DISPLAY")}
        with (run/"log").open("w") as log:
            self.weston = subprocess.Popen(["weston", "--backend=headless", "--renderer=pixman", "--width=2400", "--height=1400",
                                            "--socket=zosimos", "--idle-time=0", "--xwayland", "--no-config"],
                                           env=clean | dict(XDG_RUNTIME_DIR=str(run)), stdout=log, stderr=log)
        try:
            until = time.monotonic()+10
            while not (found := re.search(r"listening on display (:\d+)", (run/"log").read_text())):
                assert time.monotonic() < until and self.weston.poll() is None, (run/"log").read_text()
                time.sleep(.05)
            assert found[1] != os.environ.get("DISPLAY")
            self.connect(found[1])
        except BaseException:
            self.__exit__()
            raise
        return self

    def __exit__(self, *_):
        self.weston.terminate()
        try:
            self.weston.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.weston.kill()
            self.weston.wait()
        self.tmp.cleanup()

    env = property(lambda self: dict(DISPLAY=self.name, XDG_RUNTIME_DIR=self.tmp.name, GDK_BACKEND="x11"))


def windowed(base, frontend):
    """The shipped launcher with its own window. A reboot closes it, opens a new one and asks again."""
    accel, title = {"qemu-gtk": ("tcg", "QEMU"), "gtk": ("tcg", "Zosimos - GTK"), "vulkan": ("kvm", "Vulkan")}[frontend]
    kit = Copy(base, "window-"+frontend)
    # Only a real X server has the display timing that the Vulkan window needs.
    with (Screen if frontend != "vulkan" else Desktop)() as screen, kit.start("", window=frontend, accel=accel, env=screen.env) as s:
        screen.launcher = s.launcher.pid
        first = screen.one(title)
        choose(s, kit.asks(s))
        assert screen.one(title) == first
        s.g.submit("save", f"write {NOTE} second", "saved revision 2 (durable)")
        s.g.type("reboot\n")
        rebooted(s, "window-"+frontend+"-next")
        second = screen.one(title, other=first)
        s.g.submit("offline", f"read {NOTE}", *OFFLINE)
        choose(s, kit.asks(s))
        s.g.submit("save-again", f"write {NOTE} third", "saved revision 3 (durable)")
        screen.close(second)
        if frontend == "qemu-gtk":
            assert s.launcher.wait(timeout=20) == 0
            text = s.log.read_text()
            assert "window was closed without a Zosimos shutdown" in text and "asks about this disk again" in text, text
        else:
            # This window answers its close button with advice and stays open.
            assert screen.one("type shutdown in the guest") == second
            # Losing it only pauses the VM. A new one returns to the same VM, with the chosen disk still in use.
            os.kill(second[1], signal.SIGKILL)
            screen.one(title, other=second)
            until = time.monotonic()+10
            while not s.g.execute("query-status")["running"]:
                assert time.monotonic() < until, s.log.read_text()
                time.sleep(.05)
            s.g.submit("reconnected", f"write {NOTE} fourth", "saved revision 4 (durable)")
            s.finish()
        assert len(s.started()) == 2
    kit.unchanged(disk=True)
    assert kit.text() == ("third" if frontend == "qemu-gtk" else "fourth")


# These open real windows. GTK uses a private off-screen desktop and needs Weston with Xwayland.
# Vulkan appears on the person's own desktop for a moment and needs X11, KVM and a GPU.
WINDOWS = {n: lambda b, n=n: windowed(b, n) for n in ("qemu-gtk", "gtk", "vulkan")}
CASES = dict(chosen=chosen, declined=declined, reboot=reboot, stranded=stranded,
             before=lambda b: twins(b, "before"), after=lambda b: twins(b, "after"),
             **{p: lambda b, p=p: interrupted(b, p) for p in ("question", "commit", "ready", "answer")},
             vm=lost_vm, saving=saving, slow=slow)


def prepared(base, suite):
    """Extract the kit, install an application and save a document on its own recognized disk."""
    base.mkdir()
    with zipfile.ZipFile(ARCHIVE) as kit:
        extract_kit(kit, base)
    with start(base, "prepared", suite=suite) as s:
        s.g.submit("install", "install @downloads/greet.pkg", "Checking package... Ctrl+C to stop.",
                   "Installed. Use apps to check the build.")
        s.g.submit("write", f"write {NOTE} first", "saved revision 1 (durable)")
        s.finish()
        # A recognized disk starts without the extra monitor and answer line.
        assert "id=release" not in s.log.read_text() and "offline" not in s.log.read_text()


def main(names):
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        prepared(base := Path(tmp).resolve()/"base", "release")
        for name in names or CASES:
            (CASES | WINDOWS)[name](base)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--relay"]:
        relay(*sys.argv[2:])
    if not __debug__:
        raise SystemExit("Run the release tests with Python assertions enabled")
    main(sys.argv[1:])
