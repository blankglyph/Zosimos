"""Shut down and restart while a disk is out of reach, through the ordinary desktop.

A disk that never started has nothing to flush and holds nobody back. Work in
@temporary can then be the only copy, so it takes a yes for exactly that work.
Everything that blocked a shutdown before still blocks it.
"""
from contextlib import contextmanager
import os
from pathlib import Path
import signal
import sys
import tempfile
import time

from fixture_io import copy_image
from bundle import BUILD
from desk import BUSY, CHANGED, CHECKING, DRAFT, KEPT, MISSING, SAVED, UNREADABLE, WORDS, Desk
from regression_timeline import phase as report_phase
from test_choice import KEPT as NOT_USED, STOPPED, USED
from test_compute import prepare
from test_copies import digest, without_data
from test_drives import nvme
from test_grid import DRAFT_NOTICE, PROMPT, editor_rows
from test_hardware_move import A, profile
from test_installations import Installation
from test_offline import machine
from test_power_cut import FAILED, failing_from
from test_release import Desktop, Screen, question, serial_of
from test_shared import Kit, encode_drive
from test_workspace import NOTE, OFFLINE
from volume import Volume

DATA = "if=none,format=raw,id=data0,file=volume-0.img"


class Own(Installation):
    """An installation with one saved note."""
    suite = "shutdown"

    def __init__(self, base, name):
        super().__init__(base, name)
        with self.start("first") as s:
            s.g.submit("write", f"write {NOTE} mine", "saved revision 1 (durable)")
            s.finish()


class Away(Own):
    """Its disk is somewhere else."""

    def __init__(self, base, name):
        super().__init__(base, name)
        self.away = self.root/"away.img"
        self.disk.rename(self.away)
        self.held = self.away.read_bytes()

    @contextmanager
    def without(self, step, **how):
        with self.start(step, **how) as s:
            said = s.log.read_text()
            assert "offline: it is missing" in said and "(C9)" in said, said
            yield s, Desk(s.g)
        assert self.away.read_bytes() == self.held and not self.disk.exists()

    def returns(self):
        """The untouched disk is recognized as if it had never been away."""
        self.away.rename(self.disk)
        with self.start("back") as s:
            assert "offline" not in s.log.read_text(), s.log.read_text()
            d = Desk(s.g)
            d.put(f"read {NOTE}", "mine")
            # With every disk in use nothing changes. @temporary is what its name says.
            d.put("write @temporary/one scratch", SAVED.format(1))
            d.restarts("reboot")
            d.put("write @temporary/one scratch", SAVED.format(1))
            d.put(f"write {NOTE} more", "saved revision 2 (durable)")
            d.ends(s.launcher.wait, "shutdown")
        assert Volume(self.disk).read("projects/note") == b"more"


def missing(base):
    """The disk is not there. An empty @temporary needs no question, the only copy of something needs one."""
    a = Away(base, "missing")
    with a.without("empty") as (s, d):
        d.put(f"read {NOTE}", *OFFLINE)
        d.restarts("reboot")
        # An empty folder is something a person made. Removing it leaves nothing to ask about.
        d.put("mkdir @temporary/one")
        d.asks("shutdown")
        d.says(["esc"], KEPT)
        d.put("remove @temporary/one")
        d.ends(s.launcher.wait, "shutdown")
    with a.without("only-copy") as (s, d):
        d.put("write @temporary/one alpha", SAVED.format(1))
        for word in WORDS:
            for key, echo in ((["esc"], ""), (["n"], ""), (["ret"], ""), (["ctrl", "c"], "")):
                d.asks(word)
                d.says(key, KEPT, echo=echo)
        d.put("read @temporary/one", "alpha")
        d.asks("reboot")
        d.restarts()
        d.put("write @temporary/one again", SAVED.format(1))
        d.asks("shutdown")
        d.ends(s.launcher.wait)
    a.returns()


def stale(base):
    """Both terminals stay usable during the question, and a yes covers only what was there when it was asked."""
    a = Away(base, "stale")
    with a.without("changes") as (s, d):
        d.put("write @temporary/one alpha", SAVED.format(1))
        d.second()
        d.turn()
        changes = [["write @temporary/two bravo", SAVED.format(1)]], [["write @temporary/one bravo", SAVED.format(2)]], \
                  [["move @temporary/two @temporary/2"]], [["mkdir @temporary/b"]], \
                  [["move @temporary/2 @temporary/b/2"]], [["remove @temporary/b/2"]], [["remove @temporary/b"]], \
                  [["remove @temporary/one"], ["write @temporary/one bravo", SAVED.format(1)]]
        for n, steps in enumerate(changes):
            d.asks(("shutdown", "reboot")[n % 2])
            d.meanwhile(*steps)
            d.put("yes", CHECKING, *CHANGED)
        d.put("read @temporary/one", "bravo")
        # Looking at files, other work and a second request change nothing. The first yes still counts.
        d.asks("reboot")
        d.meanwhile(["read @temporary/one", "bravo"], ["ls @temporary", "one"], ["echo ready", "ready"], ["shutdown", CHECKING, BUSY])
        d.restarts()
        # The exact sequence that lost a save before: the same file, saved again from the other terminal.
        d.put("write @temporary/one alpha", SAVED.format(1))
        d.second()
        d.turn()
        d.asks("shutdown")
        d.meanwhile(["write @temporary/one bravo", SAVED.format(2)])
        # A second yes, typed ahead, reaches nothing. The next prompt starts with fresh input.
        d.g.burst("yes\nyes\n")
        d.panes[0][-1] += "yes"
        d.add(CHECKING, *CHANGED, PROMPT)
        d.shows("typed-ahead")
        d.put("read @temporary/one", "bravo")
        d.asks("shutdown")
        d.ends(s.launcher.wait)
    a.returns()


def emptied(base):
    """Taking away the last thing is a change like any other. The old yes is void, and a new request has nothing to ask about."""
    a = Away(base, "emptied")
    note, folder = ["write @temporary/one alpha", SAVED.format(1)], ["mkdir @temporary/b"]
    ways = ([note], [["remove @temporary/one"]]), \
           ([folder], [["remove @temporary/b"]]), \
           ([folder, ["write @temporary/b/one alpha", SAVED.format(1)]], [["remove @temporary/b/one"], ["remove @temporary/b"]]), \
           ([note], [["write @temporary/one bravo", SAVED.format(2)], ["move @temporary/one @temporary/two"], ["remove @temporary/two"]])
    with a.without("last") as (s, d):
        for word in WORDS:
            for before, during in ways:
                d.second()
                d.turn()
                for step in before:
                    d.put(*step)
                # A removal that finds nothing changes nothing.
                d.asks(word)
                d.meanwhile(["remove @temporary/none", *MISSING], *during, ["read @temporary/one", *MISSING])
                d.put("yes", CHECKING, *CHANGED)
                # Both terminals are ready for the next line, and nothing restarted.
                d.meanwhile(["echo ready", "ready"])
                d.put(f"read {NOTE}", *OFFLINE)
                d.restarts("reboot")
        # The same question stays valid as long as the last file is still the same one.
        d.put(*note)
        d.second()
        d.turn()
        d.asks("reboot")
        d.meanwhile(["remove @temporary/none", *MISSING], ["read @temporary/one", "alpha"])
        d.restarts()
        d.put(*note)
        d.second()
        d.turn()
        d.asks("shutdown")
        d.meanwhile(["remove @temporary/one"])
        d.put("yes", CHECKING, *CHANGED)
        d.ends(s.launcher.wait, "shutdown")
    a.returns()


def pending(base):
    """Jobs and drafts block before the question, and after a yes when they appeared meanwhile."""
    a = Away(base, "pending")
    with a.without("work") as (s, d):
        d.put("write @temporary/one alpha", SAVED.format(1))
        d.second()
        d.turn()

        def editor():
            """In the other terminal."""
            d.turn()
            d.clear()
            d.g.type("edit @temporary/one\n")
            d.panes[1] = [PROMPT+"edit @temporary/one", *editor_rows("alpha")]
            d.shows("editor")
            d.g.type("x")
            d.panes[1][-6:] = editor_rows("xalpha", column=1)
            d.shows("dirty")

        def stop(*notice):
            d.g.key("ctrl", "c")
            d.add(STOPPED, *notice, PROMPT)
            d.shows("stopped")

        for word in WORDS:
            # Nothing is asked while something else already says no.
            editor()
            d.turn()
            d.put(word, CHECKING, BUSY)
            d.turn()
            stop(DRAFT_NOTICE)
            d.turn()
            d.put(word, CHECKING, DRAFT)
            d.meanwhile(["edit discard draft", "Draft discarded."])
            # The same work, started while the question is open.
            d.asks(word)
            editor()
            d.turn()
            d.put("yes", CHECKING, BUSY)
            d.turn()
            stop(DRAFT_NOTICE)
            d.turn()
            d.put(word, CHECKING, DRAFT)
            d.meanwhile(["edit discard draft", "Draft discarded."])
            d.asks(word)
            editor()
            stop(DRAFT_NOTICE)
            d.turn()
            d.put("yes", CHECKING, DRAFT)
            d.meanwhile(["edit discard draft", "Draft discarded."])
            d.put("read @temporary/one", "alpha")
        d.asks("shutdown")
        d.ends(s.launcher.wait)
    a.returns()


def offered(base):
    """A disk was offered. Leave without it, then use it later, once before and once during the question."""
    a = Own(base, "offered")
    a.disk.rename(a.root/"own.img")
    copy_image(a.root/"own.img", a.disk)
    held = a.disk.read_bytes()

    def choose(s, d):
        asked = question(a.disk, "virtio", serial_of(s))
        d.put("storage use", *asked[:-1], reader=asked[-1])
        d.put("yes", USED)

    with a.start("declined") as s:
        d = Desk(s.g)
        d.put("write @temporary/one alpha", SAVED.format(1))
        asked = question(a.disk, "virtio", serial_of(s))
        d.put("storage use", *asked[:-1], reader=asked[-1])
        d.says(["esc"], NOT_USED)
        d.asks("reboot")
        d.says(["esc"], KEPT)
        d.put("read @temporary/one", "alpha")
        d.asks("reboot")
        d.restarts()
        d.ends(s.launcher.wait, "shutdown")
    assert a.disk.read_bytes() == held
    with a.start("later") as s:
        d = Desk(s.g)
        d.put("write @temporary/one alpha", SAVED.format(1))
        d.asks("shutdown")
        d.says(["esc"], KEPT)
        choose(s, d)
        d.put(f"write {NOTE} later", "saved revision 2 (durable)")
        # Now a disk is in use, so this is an ordinary shutdown.
        d.ends(s.launcher.wait, "shutdown")
    assert Volume(a.disk).read("projects/note") == b"later"
    with a.start("meanwhile") as s:
        d = Desk(s.g)
        d.put("write @temporary/one alpha", SAVED.format(1))
        d.second()
        d.turn()
        d.asks("shutdown")
        d.turn()
        choose(s, d)
        d.put(f"write {NOTE} last", "saved revision 3 (durable)")
        d.put("write @temporary/one bravo", SAVED.format(2))
        d.turn()
        d.put("yes", CHECKING, *CHANGED)
        d.put("read @temporary/one", "bravo")
        d.ends(s.launcher.wait, "shutdown")
    assert Volume(a.disk).read("projects/note") == b"last" and (a.root/"own.img").read_bytes() == held


@contextmanager
def direct(kit, name, devices=()):
    """A recorded boot image without the launcher, for more drives or a diagnostic service."""
    report_phase("shutdown "+name)
    args = profile(A)
    without_data(args)
    stages = []
    with machine(kit.folder, "shutdown-"+name, [*args, *devices], stages=stages) as (g, vm):
        yield Desk(g), vm
        # Zosimos reports its own shutdown before the power goes. A VM that ended any other way does not.
        assert (vm.poll() == 0) == (stages[-1] == 0xd3), stages
    print("PASS shutdown", name, flush=True)


def inspected(base):
    """@temporary cannot be checked, its service is replaced, or it is gone for good. None of these counts as empty."""
    kit = prepared(base, "inspection", filesystem="held-filesystem")
    before = [digest(f) for f in kit.files]
    with direct(kit, "unreadable") as (d, vm):
        d.put("write @temporary/one alpha", SAVED.format(1))
        d.second()
        d.turn()
        for word, name, answer in (("shutdown", "crowded", "Free resources and try again."), ("reboot", "silent", UNREADABLE),
                                   ("shutdown", "slow", "Storage timed out. Check before retry.")):
            d.put("write @temporary/"+name+" x", SAVED.format(1))
            d.put(word, CHECKING, answer, timeout=25)
            d.put("read @temporary/one", "alpha", timeout=25)
            d.put("remove @temporary/"+name)
            # The first check works. The one after the yes does not.
            d.asks(word)
            d.meanwhile(["write @temporary/"+name+" x", SAVED.format(1)])
            d.put("yes", CHECKING, answer, timeout=25)
            d.put("read @temporary/one", "alpha", timeout=25)
            d.put("remove @temporary/"+name)
        d.asks("reboot")
        d.restarts()
        # The service ends in the middle of the check. That is no answer, and its replacement starts empty.
        d.put("write @temporary/vanish x", SAVED.format(1))
        d.put("shutdown", CHECKING, UNREADABLE)
        d.put("write @temporary/one after", SAVED.format(1))
        d.asks("shutdown")
        d.ends(vm.wait)
    with direct(kit, "replaced") as (d, vm):
        d.put("write @temporary/one alpha", SAVED.format(1))
        d.second()
        d.turn()
        for text in ("bravo", "delta"):
            d.asks("shutdown")
            d.turn()
            # The new service reports the same number of files and the same count of changes.
            d.fault()
            d.put("write @temporary/one "+text, SAVED.format(1))
            d.turn()
            d.put("yes", CHECKING, *CHANGED)
            d.put("read @temporary/one", text)
        d.asks("shutdown")
        d.turn()
        d.fault()
        d.fault()
        d.put("read @temporary/one", "Provider restart limit reached.", "Use storage to find another volume.")
        d.turn()
        # Zosimos saw the last one end. Nothing is left that anyone could lose.
        d.ends(vm.wait)
    with direct(kit, "replaced-empty") as (d, vm):
        for word in WORDS:
            d.put("write @temporary/one alpha", SAVED.format(1))
            d.second()
            d.turn()
            d.asks(word)
            d.turn()
            # Nobody removed the file. The service ended with it, and the new one runs and holds nothing.
            d.fault()
            d.put("read @temporary/one", *MISSING)
            d.turn()
            d.put("yes", CHECKING, *CHANGED)
            if word == "reboot":
                d.ends(vm.wait, "shutdown")
            else:
                d.restarts("reboot")
    with direct(kit, "retired") as (d, vm):
        d.put("write @temporary/one alpha", SAVED.format(1))
        for _ in range(4):
            d.fault()
        d.put("collections", "@home offline", "@documents offline", "@projects offline", "@downloads offline", "@archive offline",
              "@temporary restart limit reached")
        d.g.type("shutdown\n")
        assert vm.wait(timeout=20) == 0
    assert [digest(f) for f in kit.files] == before


def prepared(base, name, **programs):
    """An installation on two drives, with a note and an application on the first."""
    prepare(base)
    kit = Kit(base, name)
    record(kit, **programs)
    return kit


def record(kit, **programs):
    kit.record([encode_drive(kit.serial), encode_drive("DRIVE-B")], **programs)


def two(base):
    """One of two drives is missing. The other one still has to confirm every save, before and after a yes."""
    kit = prepared(base, "drives")
    held = digest(kit.files[1])
    drive = nvme(kit.serial, {1: (kit.files[0], 0)})
    with direct(kit, "beside", drive) as (d, vm):
        d.put("read @documents/base", *OFFLINE)
        d.put("write @home/new first", "saved revision 1 (durable)")
        d.restarts("reboot")
        d.put("read @home/new", "first")
        d.put("write @temporary/one alpha", SAVED.format(1))
        d.second()
        d.turn()
        d.asks("reboot")
        # The question holds nothing. The healthy disk takes a save meanwhile and the yes still counts.
        d.meanwhile(["write @home/new second", "saved revision 2 (durable)"])
        d.restarts()
        d.put("read @home/new", "second")
        d.put("write @temporary/one alpha", SAVED.format(1))
        d.second()
        d.turn()
        # Moving the last temporary file to the healthy disk leaves nothing behind that the yes was about.
        d.asks("shutdown")
        d.meanwhile(["write @home/one alpha", "saved revision 1 (durable)"], ["remove @temporary/one"])
        d.put("yes", CHECKING, *CHANGED)
        d.restarts("reboot")
        d.put("read @home/one", "alpha")
        d.put("write @temporary/one alpha", SAVED.format(1))
        d.put("write @home/new third", "saved revision 3 (durable)")
        d.asks("shutdown")
        d.ends(vm.wait)
    volume = Volume(kit.files[0])
    volume.verify()
    assert volume.read("home/new") == b"third" and digest(kit.files[1]) == held


def failed(base):
    """A disk was in use and then failed, its service is gone for good, or it was never readable. Nothing is forced."""
    kit = prepared(base, "failing", filesystem="held-filesystem")
    held = [digest(f) for f in kit.files]
    with direct(kit, "exhausted", nvme(kit.serial, {1: (kit.files[0], 0)})) as (d, vm):
        d.put("write @temporary/one alpha", SAVED.format(1))
        d.second()
        d.turn()
        d.asks("reboot")
        d.turn()
        # Its service ends during the question. A replacement has to confirm the disk again, and it does.
        d.fault("home", "disk")
        d.put("read @home/none", *MISSING)
        d.turn()
        d.restarts()
        d.put("write @temporary/one alpha", SAVED.format(1))
        for _ in range(4):
            d.fault("home", "disk")
        for word in WORDS:
            d.put(word, CHECKING, "Storage restart limit. System still on.")
        d.put("read @temporary/one", "alpha")
        assert vm.poll() is None
    assert [digest(f) for f in kit.files] == held
    # Now the shipped service. The first write already fails, and nothing on the drive works after it.
    record(kit)
    failing_from(kit.folder, 0, [1])
    args = profile(A)
    args[args.index(DATA)] = DATA.replace("file=", "file=blkdebug:gone.conf:")
    report_phase("shutdown flush")
    with machine(kit.folder, "shutdown-flush", args) as (g, vm):
        d = Desk(g)
        d.put("write @temporary/one alpha", SAVED.format(1))
        d.second()
        d.turn()
        d.asks("reboot")
        d.meanwhile(["write @home/new lost", *FAILED])
        for word in ("yes", "shutdown", "reboot"):
            d.put(word, CHECKING, "Flush failed. Check storage and retry.")
        d.put("read @temporary/one", "alpha")
        assert vm.poll() is None
    print("PASS shutdown flush", flush=True)
    disk = kit.files[0]
    with disk.open("r+b") as f:
        for block in (0, 1, 42, 43):
            f.seek(block*4096)
            f.write(bytes(4096))
    broken = digest(disk)
    with direct(kit, "unreadable-disk", nvme(kit.serial, {1: (disk, 0)})) as (d, vm):
        d.put("write @temporary/one alpha", SAVED.format(1))
        for word in WORDS:
            d.put(word, CHECKING, "Storage unavailable. Check and retry.")
        d.put("read @temporary/one", "alpha")
        assert vm.poll() is None
    assert digest(disk) == broken and digest(kit.files[1]) == held[1]


def windowed(base, frontend):
    """The question in a visible window. Closing or losing that window is no answer."""
    accel, title = dict(gtk=("tcg", "QEMU"), vulkan=("kvm", "Vulkan"))[frontend]
    a = Away(base, "window-"+frontend)
    with (Screen if frontend == "gtk" else Desktop)() as screen:
        how = dict(window=True, accel=accel, env=screen.env)
        with a.without("closed", **how) as (s, d):
            screen.launcher = s.launcher.pid
            shown = screen.one(title)
            d.put("write @temporary/one alpha", SAVED.format(1))
            d.second()
            d.turn()
            d.asks("shutdown")
            if frontend == "gtk":
                # The person's own act on the host. Zosimos did not shut down and nobody claims that it did.
                screen.close(shown)
                assert s.launcher.wait(timeout=20) == 0
                assert "Zosimos shut down." not in s.log.read_text()
            else:
                # This window only gives advice. Losing it pauses the VM, and a new one shows the same open question.
                screen.close(shown)
                assert screen.one("type shutdown in the guest") == shown
                os.kill(shown[1], signal.SIGKILL)
                shown = screen.one(title, other=shown)
                until = time.monotonic()+10
                while not s.g.execute("query-status")["running"]:
                    assert time.monotonic() < until, s.log.read_text()
                    time.sleep(.05)
                d.meanwhile(["write @temporary/one bravo", SAVED.format(2)])
                d.put("yes", CHECKING, *CHANGED)
                d.asks("shutdown")
                d.ends(s.launcher.wait)
        with a.without("answered", **how) as (s, d):
            screen.launcher = s.launcher.pid
            shown = screen.one(title)
            d.put("write @temporary/one alpha", SAVED.format(1))
            d.asks("reboot")
            d.restarts()
            # No disk was chosen, so Zosimos restarts in the same VM and the same window.
            assert screen.one(title) == shown
            d.put("write @temporary/one alpha", SAVED.format(1))
            d.asks("shutdown")
            d.ends(s.launcher.wait)
            assert not screen.windows()
    a.returns()


# Run by hand, like the two window cases in test_release.py and for the same reasons.
WINDOWS = dict(gtk=lambda b: windowed(b, "gtk"), vulkan=lambda b: windowed(b, "vulkan"))
CASES = dict(missing=missing, stale=stale, emptied=emptied, pending=pending, offered=offered, inspected=inspected, two=two, failed=failed)


def main(names):
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        for name in names or CASES:
            base = Path(tmp).resolve()/name
            base.mkdir()
            (CASES | WINDOWS)[name](base)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the shutdown tests with Python assertions enabled")
    main(sys.argv[1:])
