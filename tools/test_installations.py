"""Live with several installations from one ZIP, through the packaged launcher and the desktop.

Every folder comes from the same archive. Private builds of one application and
different documents tell the installations apart. test_provision.py covers the
host side, including a stop at every step.
"""
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import zipfile

from fixture_io import copy_entry, copy_image, restore_boot, restore_image
from bundle import BUILD
from mvp import ARCHIVE
from test_grid import BANNER, PROMPT, editor_rows
from test_keep import DONE, Kept
from test_mvp import extract_kit
from test_provision import AGAIN, SETUP, STEPS, flip
from test_release import serial_of
from test_workspace import NOTE, OFFLINE, alive, gone
from volume import Volume

FOREIGN_DISK = "belongs to another Zosimos installation"
FOREIGN_BOOT = "boot.img does not belong to this workspace"
UNSUITABLE = ("1  virtio 16 MiB  another installation", "None of these can be used here.")
GREETING = b"Hello from a local application!"


def package(name):
    """A private build of the example application. The same product, but a different program."""
    source = BUILD/f"greet-{name}"
    shutil.rmtree(source, ignore_errors=True)
    shutil.copytree("examples/greet", source)
    text = (source/"main.odin").read_bytes()
    assert text.count(GREETING) == 1
    (source/"main.odin").write_bytes(text.replace(GREETING, b"Hello from private build "+name.encode()+b"!"))
    subprocess.run(["make", "local-app", f"APP={source}", f"PACKAGE={BUILD}/greet-{name}.pkg"], check=True, stdout=subprocess.DEVNULL)
    return BUILD/f"greet-{name}.pkg"


class Installation(Kept):
    suite = "installations"

    def __init__(self, base, name):
        self.name, self.root = name, base/name
        self.folder = self.root/"kit"
        self.folder.mkdir(parents=True)
        with zipfile.ZipFile(ARCHIVE) as kit:
            extract_kit(kit, self.folder)
        self.disk, self.kit = self.folder/"volume-0.img", self.identity()

    def identity(self):
        disk = json.loads((self.folder/"mounts.json").read_text())["disks"][0]
        return disk["id"], disk["serial"]

    def put(self, source, key):
        done = subprocess.run([sys.executable, "tools/storage.py", "--folder", self.folder, "import", source, "@"+key], capture_output=True, text=True)
        assert done.returncode == 0, done.stderr
        return done.stdout

    def new(self, said):
        """It was set up just now, once, and with an identity of its own."""
        assert said.count(SETUP) == 1 and self.identity()[0] != self.kit[0] and self.identity()[1] != self.kit[1], said
        self.own = self.identity()

    def holds(self):
        """The exact documents, private build and installed application of this installation."""
        volume = Volume(self.disk)
        volume.verify()
        app, = volume.read_registrations().values()
        identity = bytearray(sha256(b"Zosimos installation v1"+volume.identity.to_bytes(8, "little")+app.oid.to_bytes(8, "little")).digest()[:16])
        identity[6], identity[8] = identity[6] & 15 | 0x80, identity[8] & 63 | 0x80
        assert app.installation == bytes(identity) and volume.identity == self.own[0] == self.identity()[0] and self.identity() == self.own
        assert app.command.rstrip(b"\0") == b"greet" and volume.read("downloads/private.pkg") == (BUILD/f"greet-{self.name}.pkg").read_bytes()
        return app.installation, app.digest, {key: volume.read(key) for key in volume.paths if key.startswith("projects/")}

    def opens(self, step, text, *more):
        """It starts by itself, with its own document and its own build of the application."""
        with self.start(step) as s:
            said = s.log.read_text()
            assert "offline" not in said and SETUP not in said and serial_of(s) == self.own[1], said
            s.g.submit("own", f"read {NOTE}", text)
            s.g.submit("app", "greet", f"Hello from private build {self.name}!")
            for n, (command, *out) in enumerate(more):
                s.g.submit(f"more-{n}", command, *out)
            s.finish()
        assert self.names()

    def shut_out(self, step, message):
        """Its storage stays offline and nothing in the menu can change that. Other work goes on, and no byte of the disk changes."""
        before = self.disk.read_bytes()
        with self.start(step) as s:
            text = s.log.read_text()
            assert message in text and "(CF)" in text, text
            s.g.submit("offline", f"read {NOTE}", *OFFLINE)
            s.g.submit("app", "greet", "App storage unavailable. Check storage.")
            s.g.submit("refused", "storage use", *UNSUITABLE)
            s.g.submit("temporary", "write @temporary/note safe", "saved revision 1 (volatile)")
            left, right = s.g.lines, [BANNER, PROMPT]
            s.g.key("ctrl", "ret")
            s.g.verify_pair("second", 1, left, right)
            s.g.type("read @temporary/note\n")
            right[-1] += "read @temporary/note"
            right += ["safe", PROMPT]
            s.g.verify_pair("still-there", 1, left, right)
            s.finish(lost=True, at=1)
            said = s.log.read_text()
        assert self.disk.read_bytes() == before
        return said


def install(s, name):
    s.g.submit("install", "install @downloads/private.pkg", "Checking package... Ctrl+C to stop.", "Installed. Use apps to check the build.")
    s.g.submit("app", "greet", f"Hello from private build {name}!")


def settled_pair(base, one, two):
    """A starts first and gets its files later. B gets files before any launcher ran. Both then have their own work."""
    a, b, note = Installation(base, one), Installation(base, two), base/"note"
    assert a.kit == b.kit
    with a.start("first") as s:
        a.new(s.log.read_text())
        s.finish()
    assert SETUP not in a.put(package(one), "downloads/private.pkg")
    note.write_text("bravo")
    b.new(b.put(note, "projects/note"))
    assert SETUP not in b.put(package(two), "downloads/private.pkg")
    assert len({a.kit, a.own, b.own}) == 3
    with a.start("install") as s:
        install(s, one)
        s.g.submit("write", f"write {NOTE} alpha", "saved revision 1 (durable)")
        s.finish()
    with b.start("install") as s:
        assert "offline" not in s.log.read_text()
        s.g.submit("imported", f"read {NOTE}", "bravo")
        install(s, two)
        s.finish()
    return a, b


def separate(base):
    """Edit beside a running application, mix the disks up, put them back, and restore a real backup."""
    a, b = settled_pair(base, "A", "B")
    first, second = a.holds(), b.holds()
    assert first[0] != second[0] and first[1] != second[1] and (first[2], second[2]) == ({"projects/note": b"alpha"}, {"projects/note": b"bravo"})
    backup = a.root/"backup.img"
    copy_image(a.disk, backup)

    # The application keeps running in one terminal while the editor saves in the other.
    with a.start("busy") as s:
        g = s.g
        g.edit("editor", f"edit {NOTE}", "alpha")
        g.type("my ")
        g.lines[-6:] = editor_rows("my alpha", column=3)
        g.verify("draft")
        left, right = g.lines, [BANNER, PROMPT]
        g.key("ctrl", "ret")
        g.verify_pair("two", 1, left, right)
        g.type("greet --wait\n")
        right[-1] += "greet --wait"
        right += ["Waiting. Press Ctrl+C to stop.", ""]
        g.verify_pair("waiting", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("back", 0, left, right)
        g.key("ctrl", "s")
        left = left[:-6]+["saved revision 2 (durable)", PROMPT]
        g.verify_pair("saved", 0, left, right)
        # Shutdown waits for the application. Stopping it is enough.
        g.type("shutdown\n")
        left[-1] += "shutdown"
        left = (left+["Checking jobs and flushing storage...", "Busy. Finish other commands first.", PROMPT])[-8:]
        g.verify_pair("held", 0, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("other", 1, left, right)
        g.key("ctrl", "c")
        right[-1:] = ["Command stopped. Check for changes.", PROMPT]
        g.verify_pair("stopped", 1, left, right)
        s.finish()
    a.opens("again", "my alpha")
    assert a.holds() == (first[0], first[1], {"projects/note": b"my alpha"})

    # Each disk in the other folder, at the same time.
    kept = [f.disk.read_bytes() for f in (a, b)]
    for f in (a, b):
        f.disk.rename(f.root/"own.img")
    for f, other in ((a, b), (b, a)):
        os.link(other.root/"own.img", f.disk)
    for f in (a, b):
        f.shut_out("mixed", FOREIGN_DISK)
        done = subprocess.run([sys.executable, "tools/storage.py", "--folder", f.folder, "import", __file__, "@projects/x"], capture_output=True, text=True)
        assert done.returncode and "is not recognized" in done.stderr, done
    for f in (a, b):
        f.disk.unlink()
        (f.root/"own.img").rename(f.disk)
    assert [f.disk.read_bytes() for f in (a, b)] == kept
    a.opens("returned", "my alpha")
    b.opens("returned", "bravo")
    assert a.holds()[2] == {"projects/note": b"my alpha"} and b.holds() == second

    # An older backup of A in A's folder is a copy of the same installation. It can be used and kept.
    a.disk.rename(a.root/"newer.img")
    copy_image(backup, a.disk)
    with a.start("backup") as s:
        text = s.log.read_text()
        assert "different file" in text and FOREIGN_DISK not in text and "storage use" in text, text
        a.choose(s)
        s.g.submit("older", f"read {NOTE}", "alpha")
        s.g.submit("app", "greet", "Hello from private build A!")
        a.keep(s)
        s.finish()
        assert DONE in s.log.read_text()
    a.opens("kept", "alpha", (f"write {NOTE} restored", "saved revision 2 (durable)"))
    assert a.holds() == (first[0], first[1], {"projects/note": b"restored"})
    # In B's folder the same backup stays out.
    b.disk.rename(b.root/"own.img")
    copy_image(backup, b.disk)
    b.shut_out("backup", FOREIGN_DISK)
    b.disk.unlink()
    (b.root/"own.img").rename(b.disk)
    b.opens("after", "bravo")

    # The whole folder under another name is the same installation. A copy of it is a copy and asks.
    moved = a.root/"moved"
    a.folder.rename(moved)
    a.folder, a.disk = moved, moved/"volume-0.img"
    a.opens("moved", "restored")
    copy = a.root/"copy"
    shutil.copytree(moved, copy, copy_function=copy_entry)
    a.folder, a.disk = copy, copy/"volume-0.img"
    with a.start("copy") as s:
        a.choose(s)
        s.g.submit("same", f"read {NOTE}", "restored")
        s.finish()
    assert a.identity() == a.own


def boot_image(base):
    """Damage the boot image, start from its second copy, then restore it from the ZIP. Interrupt that as well."""
    a, b = settled_pair(base, "E", "F")
    boot, good, held = a.folder/"boot.img", (a.folder/"boot.img").read_bytes(), a.holds()
    kit = json.loads((a.folder/"mounts.json").read_text())["kit"]
    places = [(start, size) for kind, start, size, _ in kit["boot"]["sums"] if kind == "crc32"]
    assert len(places) == 2
    # The builder writes the recovery copy first.
    recovery, normal = sorted(start for start, _ in places)

    def original():
        with zipfile.ZipFile(ARCHIVE) as z:
            restore_boot(z, a.folder)
        assert boot.read_bytes() != good

    flip(boot, normal+100_000)
    with a.start("recovery-copy") as s:
        s.g.submit("own", f"read {NOTE}", "alpha")
        s.g.submit("app", "greet", "Hello from private build E!")
        s.finish()
        assert "used the recovery copy" in s.log.read_text() and "offline" not in s.log.read_text()
    flip(boot, recovery+100_000)
    dead = boot.read_bytes()
    dead_start(a)
    assert boot.read_bytes() == dead and Volume(a.disk).read("projects/note") == b"alpha"
    # That launcher was killed, so its disk needs a person. Its boot image does not.
    original()
    for step in range(1, 60):
        done = subprocess.run([sys.executable, "-c", STEPS, a.folder/"run.py", str(step), "kill", "--accel", "tcg", "--frontend", "qemu-gtk"], capture_output=True, text=True,
                              env={k: v for k, v in os.environ.items() if k != "DISPLAY"} | dict(QEMU=shutil.which("true")))
        if done.returncode != -signal.SIGKILL:
            break
        assert boot.read_bytes() != dead
        if boot.read_bytes() == good and step % 2:
            original()
    assert step > 4 and boot.read_bytes() == good
    original()
    with a.start("restored") as s:
        assert AGAIN in s.log.read_text() and "did not close normally" in s.log.read_text(), s.log.read_text()
        a.choose(s, "did not close normally")
        s.g.submit("own", f"read {NOTE}", "alpha")
        a.keep(s, "unclosed")
        s.finish()
    assert boot.read_bytes() == good and a.holds() == held
    original()
    with a.start("restored-again") as s:
        assert AGAIN in s.log.read_text() and "offline" not in s.log.read_text()
        s.g.submit("own", f"read {NOTE}", "alpha")
        s.g.submit("app", "greet", "Hello from private build E!")
        s.finish()
    a.opens("after", "alpha")
    # The boot image of another installation from the same ZIP cannot open this one's disk.
    restore_image(b.folder/"boot.img", boot)
    before = boot.read_bytes()
    a.shut_out("foreign", FOREIGN_BOOT)
    assert boot.read_bytes() == before
    original()
    with a.start("own-again") as s:
        s.g.submit("own", f"read {NOTE}", "alpha")
        s.finish()
    assert a.holds() == held and boot.read_bytes() == good
    b.opens("untouched", "bravo")


def dead_start(a):
    """Neither copy in the image verifies. The launcher says so and the disk is not touched. Then close both programs."""
    wrapper, log = a.root/"no-window", a.root/"dead.log"
    wrapper.write_text('#!/usr/bin/env bash\nargs=("$@")\nfor i in "${!args[@]}"; do case ${args[i]} in gtk,*) args[i]=none;; esac; done\n'
                       f'exec {os.environ["QEMU"]} "${{args[@]}}"\n')
    wrapper.chmod(0o700)
    hidden = {k: v for k, v in os.environ.items() if k not in ("DISPLAY", "WAYLAND_DISPLAY")}
    with log.open("w") as out, subprocess.Popen([sys.executable, a.folder/"run.py", "--accel", "tcg", "--frontend", "qemu-gtk"], env=hidden | dict(QEMU=str(wrapper)),
                                                stdout=out, stderr=out, start_new_session=True) as launcher:
        try:
            until = time.monotonic()+30
            while "(C2)" not in log.read_text():
                assert time.monotonic() < until and launcher.poll() is None, log.read_text()
                time.sleep(.05)
            assert "Restore the complete paired boot image" in log.read_text()
        finally:
            os.killpg(launcher.pid, signal.SIGKILL)


def first_start(base):
    """Stop the very first start in the middle, start without saving anything, then lose the VM during a save."""
    a = Installation(base, "C")
    stops = []
    for step in (3, 6, 9):
        done = subprocess.run([sys.executable, "-c", STEPS, a.folder/"run.py", str(step), "kill", "--accel", "tcg", "--frontend", "qemu-gtk"], capture_output=True, text=True,
                              env={k: v for k, v in os.environ.items() if k != "DISPLAY"} | dict(QEMU=shutil.which("false")))
        now = json.loads((a.folder/"mounts.json").read_text())
        stops.append((now["setup"]["id"], now["setup"]["serial"]) if "setup" in now else None)
        assert done.returncode == -signal.SIGKILL, done
    assert stops[-1] and len(set(filter(None, stops))) == 1, stops
    planned = now["setup"]["files"]
    assert set(planned) == {"volume-0.img", "boot.img"}
    with a.start("first") as s:
        a.new(s.log.read_text())
        assert a.own == stops[-1]
        s.finish()
    # After resuming setup and a clean boot with no saves, even unused sectors
    # must match the complete images promised before the interruption.
    for name, digest in planned.items():
        assert sha256((a.folder/name).read_bytes()).hexdigest() == digest, name
    for step in ("second", "third"):  # Nothing was ever saved here.
        with a.start(step) as s:
            assert SETUP not in s.log.read_text() and "offline" not in s.log.read_text()
            s.finish()
        assert a.identity() == a.own == (Volume(a.disk).identity, a.own[1])
    with a.start("lost") as s:
        s.g.submit("write", f"write {NOTE} committed", "saved revision 1 (durable)")
        s.launcher.kill()
        assert s.launcher.wait(timeout=5) == -signal.SIGKILL and alive(s.vm)
        s.g.submit("later", f"write {NOTE} newer", "saved revision 2 (durable)")
        os.kill(s.vm, signal.SIGKILL)
        gone(s.vm)
    with a.start("after") as s:
        a.choose(s, "did not close normally")
        s.g.submit("newer", f"read {NOTE}", "newer")
        a.keep(s, "unclosed")
        s.finish()
    a.recognized("recognized", (f"read {NOTE}", "newer"))
    assert a.identity() == a.own


def source(base):
    """The source launcher opens an unused kit first. The kit's own launcher then goes on with it."""
    a = Installation(base, "D")
    launcher = [sys.executable, "tools/mvp.py", "run", a.folder, "--accel", "tcg", "--frontend", "qemu-gtk"]
    with a.start("source", launcher=launcher) as s:
        a.new(s.log.read_text())
        s.g.submit("write", f"write {NOTE} delta", "saved revision 1 (durable)")
        s.finish()
    for step, how in (("kit", {}), ("source-again", dict(launcher=launcher))):
        with a.start(step, **how) as s:
            assert "offline" not in s.log.read_text() and SETUP not in s.log.read_text()
            s.g.submit("read", f"read {NOTE}", "delta")
            s.finish()
    # That launcher put its own boot image there. The one from the ZIP still works too.
    with zipfile.ZipFile(ARCHIVE) as z:
        z.extract("boot.img", a.folder)
    with a.start("zip") as s:
        assert AGAIN in s.log.read_text() and "offline" not in s.log.read_text()
        s.g.submit("read", f"read {NOTE}", "delta")
        s.finish()
    assert a.identity() == a.own


CASES = {"separate": separate, "boot-image": boot_image, "first-start": first_start, "source": source}


def main(names):
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        for name in names or CASES:
            base = Path(tmp).resolve()/name
            base.mkdir()
            CASES[name](base)
            print("PASS installations", name, flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the installation tests with Python assertions enabled")
    main(sys.argv[1:])
