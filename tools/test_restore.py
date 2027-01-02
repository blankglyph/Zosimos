"""Restore a backup over a workspace in daily use, through the packaged launcher and the desktop.

A whole folder brings back an older disk together with the record that matches
it. Withdrawn documents and applications then exist again. None of it may be
used before a person chooses that disk. That includes a backup from before a
session that recorded nothing, because its disk was used for one boot only, and
the copy of the present folder that a person kept before restoring the wrong one.
test_pairing.py and test_unlock.py cover the host side, with the offline tools
and an interruption at every step.
"""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import zipfile

from fixture_io import copy_image
from bundle import BUILD
from desk import SAVED, Desk
from mvp import ARCHIVE
import pairing
from test_choice import KEPT as NOT_USED, LOCKED, STOPPED, TEMPORARY, USED, question
from test_grid import PROMPT
from test_keep import CHANGED, DIFFERENT, DONE, UNCLOSED, UNDONE, Kept
from test_mvp import extract_kit
from test_release import rebooted, serial_of
from test_workspace import NOTE, OFFLINE, alive, gone, start
from volume import Volume

PLAN = "@projects/plan"
HELLO = ("greet", "Hello from a local application!")
RESTORED, OLDER = "record was restored or copied", "record is from an earlier version"
WHOLE, FILES = "cp -a ../backup/. .", "cp -pR ../backup/* ."
# What docs/guides/storage.md tells a person to take from the current ZIP.
LAUNCHER = ("run.py", "interactive.py", "pairing.py", "provision.py", "release.py", "presenter-interactive", "presenter-gtk")


class Used(Kept):
    """A recognized workspace and a backup of its whole folder."""
    suite = "restore"

    def __init__(self, base, name):
        super().__init__(base, name)
        # Stand in for a person who deliberately confirmed this copy earlier.
        pairing.pair(self.folder, json.loads((self.folder/"mounts.json").read_text()))
        subprocess.run(["cp", "-a", self.folder, self.root/"backup"], check=True)
        self.saved = self.everything(self.root/"backup")

    def everything(self, folder=None):
        root = folder or self.folder
        # The kit also contains nested license and font notices.
        return {str(p.relative_to(root)): p.read_bytes() for p in root.rglob("*")
                if p.is_file() and p != root/"lock"}

    def newer(self, crash=False):
        """Work goes on without a question. Withdraw an application and a document, then shut down or lose the VM."""
        with self.start("newer") as s:
            assert "offline" not in s.log.read_text(), s.log.read_text()
            s.g.submit("app", "apps --remove greet", "App removed. Documents kept.")
            s.g.submit("plan", f"remove {PLAN}")
            s.g.submit("note", f"write {NOTE} second", "saved revision 2 (durable)")
            if crash:
                s.launcher.kill()
                s.launcher.wait(timeout=5)
                os.kill(s.vm, signal.SIGKILL)
                gone(s.vm)
            else:
                s.finish()
        volume = Volume(self.disk)
        assert not volume.read_registrations() and "projects/plan" not in volume.paths and self.text() == "second"

    def facts(self):
        """Everything the record says except which file it is in itself."""
        return {k: v for k, v in self.record().items() if k != "record"}

    def changed(self):
        """Something on the host writes to the closed disk, here the disk of the backup without its time."""
        subprocess.run("cp ../backup/volume-0.img .", shell=True, cwd=self.folder, check=True)
        assert self.everything() == self.saved

    def once(self):
        """Use the changed disk for one boot, twice, and never ask to keep it."""
        self.changed()
        facts = self.facts()
        with self.start("used") as s:
            self.withheld(s, CHANGED)
            self.choose(s, CHANGED)
            s.g.submit("save", f"write {NOTE} second", "saved revision 2 (durable)")
            s.g.type("reboot\n")
            rebooted(s, f"{self.suite}-{self.name}-used-next")
            assert "the disk is protected again" in s.log.read_text(), s.log.read_text()
            s.g.submit("asks", f"read {NOTE}", *OFFLINE)
            s.finish()
        assert self.facts() == facts and self.text() == "second"
        with self.start("lost") as s:
            self.choose(s, CHANGED)
            s.g.submit("saved", f"read {NOTE}", "second")
            s.g.submit("late", f"write {NOTE} late", "saved revision 3 (durable)")
            os.kill(s.vm, signal.SIGKILL)
            assert s.launcher.wait(timeout=20) not in (0, None)
        assert self.facts() == facts and self.text() == "late" and DONE not in s.log.read_text()

    def mistaken(self):
        """An older backup turns out to be the wrong one. Each time work was saved on it before the copy of the present folder is put back."""
        (self.root/"backup").rename(self.root/"older")
        self.recognized("present", ("write @projects/today new", "saved revision 1 (durable)"))
        subprocess.run(["cp", "-a", self.folder, self.root/"backup"], check=True)
        older, self.saved = self.everything(self.root/"older"), self.everything(self.root/"backup")
        for name, crash in (("wrong-lost", True), ("wrong", False)):
            subprocess.run("cp -a ../older/. .", shell=True, cwd=self.folder, check=True)
            assert self.everything() == older
            with self.start(name) as s:
                self.withheld(s, RESTORED)
                self.choose(s, RESTORED)
                s.g.submit("app", "apps --remove greet", "App removed. Documents kept.")
                s.g.submit("plan", f"remove {PLAN}")
                s.g.submit("save", f"write {NOTE} second", "saved revision 2 (durable)")
                if crash:
                    os.kill(s.vm, signal.SIGKILL)
                    assert s.launcher.wait(timeout=20) not in (0, None)
                else:
                    s.finish()
                    assert "asks about this disk again" in s.log.read_text(), s.log.read_text()
            # The record stayed in doubt, byte for byte.
            assert self.everything()[pairing.RECORD] == older[pairing.RECORD] and self.text() == "second"
            if crash:
                self.restore(WHOLE)
                with self.start(name+"-back") as s:
                    self.withheld(s, RESTORED)
                    s.finish()
                assert self.everything() == self.saved

    def restore(self, how):
        subprocess.run(how, shell=True, cwd=self.folder, check=True)
        assert self.everything() == self.saved
        self.first = self.saved[pairing.RECORD]

    def withheld(self, s, reason):
        """The launcher says why, and nothing on the disk is within reach."""
        text = s.log.read_text()
        assert "(CF)" in text, "Zosimos opened the disk without a question\n"+text
        assert f"offline: the workspace {reason}" in text if "record" in reason else reason in text, text
        assert "type storage use" in text, text
        for step, command, *out in (("note", f"read {NOTE}", *OFFLINE), ("plan", f"read {PLAN}", *OFFLINE),
                                    ("app", "greet", "App storage unavailable. Check storage."), ("save", f"write {NOTE} risky", *OFFLINE)):
            s.g.submit(step, command, *out)

    def import_refused(self, reason):
        before = self.everything()
        done = subprocess.run([sys.executable, "tools/storage.py", "--folder", self.folder, "import", __file__, "@projects/x"], capture_output=True, text=True)
        assert done.returncode and reason in done.stderr and "Nothing was changed." in done.stderr, done
        assert self.everything() == before

    def settled(self, *more):
        """It opens by itself, also from another place, with everything the chosen disk holds."""
        moved = self.root/"moved"
        self.folder.rename(moved)
        self.folder, self.disk = moved, moved/"volume-0.img"
        self.recognized("cold", *more, (f"read {PLAN}", "early"), HELLO)
        assert self.record()["version"] == pairing.VERSION and self.everything(self.root/"backup") == self.saved


def whole(base, kind=Used, name="whole", work=Used.newer):
    """Refuse, cancel, use once, save, be asked again, take a keep back, keep it and reopen it from a moved folder."""
    kit = kind(base, name)
    work(kit)
    kit.restore(WHOLE)
    with kit.start("asks") as s:
        kit.withheld(s, RESTORED)
        assert UNCLOSED not in s.log.read_text()
        d, asked = Desk(s.g), question(kit.disk, kit.KIND, serial_of(s))
        d.clear()
        d.second()
        d.put(f"write {TEMPORARY} safe", SAVED.format(1))
        d.turn()
        for key in ("esc", "n"):
            d.put("storage use", *asked[:-1], reader=asked[-1])
            d.says([key], NOT_USED)
        assert kit.everything() == kit.saved
        d.put("storage use", *asked[:-1], reader=asked[-1])
        d.put("yes", USED)
        d.put(f"read {NOTE}", "first")
        d.put(f"read {PLAN}", "early")
        # Save beside the application that came back.
        d.turn()
        d.put("greet --wait", "Waiting. Press Ctrl+C to stop.", reader="")
        d.turn()
        d.put(f"write {NOTE} third", "saved revision 2 (durable)")
        d.turn()
        s.g.key("ctrl", "c")
        d.panes[d.at][-1:] = [STOPPED, PROMPT]
        d.shows("stopped")
        d.put(f"read {TEMPORARY}", "safe")
        s.finish()
        assert "asks about this disk again" in s.log.read_text() and DONE not in s.log.read_text(), s.log.read_text()
    assert kit.same_record() and kit.text() == "third"
    kit.import_refused(RESTORED)
    with kit.start("again") as s:
        kit.withheld(s, RESTORED)
        kit.choose(s, RESTORED)
        s.g.submit("third", f"read {NOTE}", "third")
        kit.keep(s, "changed")
        s.g.submit("undo", "storage keep --cancel", *UNDONE)
        s.finish()
        assert DONE not in s.log.read_text()
    assert kit.same_record() and kit.text() == "third"
    with kit.start("kept") as s:
        kit.choose(s, RESTORED)
        kit.keep(s, "changed")
        assert kit.same_record()
        s.g.type("reboot\n")
        rebooted(s, f"{kit.suite}-{name}-next")
        text = s.log.read_text()
        assert DONE in text and "Zosimos restarted with the disk you kept." in text, text
        s.g.submit("open", f"read {NOTE}", "third")
        s.finish()
    kit.settled((f"read {NOTE}", "third"))


def once(base, kind=Used):
    """The newer work was saved in sessions that recorded nothing. A restored backup still asks."""
    whole(base, kind, "once", Used.once)


def undone(base, kind=Used):
    """A wrong backup was used for one boot. The copy of the folder from before it then asks like any other."""
    whole(base, kind, "undone", Used.mistaken)


def unstored(base, kind=Used):
    """Without a safely stored record nobody may write to the disk. Other work goes on, and the person can try again."""
    kit = kind(base, "unstored")
    kit.changed()
    facts, own = kit.facts(), kit.record()["record"]
    with kit.start("tries") as s:
        d, asked = Desk(s.g), question(kit.disk, kit.KIND, serial_of(s))
        d.clear()
        d.second()
        d.put(f"write {TEMPORARY} safe", SAVED.format(1))
        d.turn()
        d.put("storage use", *asked[:-1], reader=asked[-1])
        d.says(["esc"], NOT_USED)
        kit.folder.chmod(0o500)
        try:
            d.put("storage use", *asked[:-1], reader=asked[-1])
            d.put("yes", *LOCKED)
        finally:
            kit.folder.chmod(0o700)
        text = s.log.read_text()
        assert "volume-0.img was not unlocked, because the workspace record could not be renewed (Permission denied)." in text, text
        assert kit.everything() == kit.saved
        d.put(f"read {NOTE}", *OFFLINE)
        d.turn()
        d.put(f"read {TEMPORARY}", "safe")
        d.turn()
        d.put("storage use", *asked[:-1], reader=asked[-1])
        d.put("yes", USED)
        # The new record was in place before the first save, and nothing else about it is new.
        assert kit.facts() == facts and kit.record()["record"] != own and kit.disk.read_bytes() == kit.saved["volume-0.img"]
        d.turn()
        d.put("greet --wait", "Waiting. Press Ctrl+C to stop.", reader="")
        d.turn()
        d.put(f"write {NOTE} second", "saved revision 2 (durable)")
        d.turn()
        s.g.key("ctrl", "c")
        d.panes[d.at] = (d.panes[d.at][:-1]+[STOPPED, PROMPT])[-8:]
        d.shows("stopped")
        s.finish()
    assert kit.facts() == facts and kit.text() == "second"


def returns(base, kind=Used):
    """A choice for one boot never takes the place of the recorded disk, which still opens by itself when it comes back."""
    kit = kind(base, "returns")
    recorded, other = kit.root/"recorded.img", kit.root/"other.img"
    kit.disk.rename(recorded)
    copy_image(recorded, kit.disk)
    before = (kit.folder/pairing.RECORD).read_bytes()
    with kit.start("other") as s:
        kit.choose(s)
        s.g.submit("save", f"write {NOTE} other", "saved revision 2 (durable)")
        s.finish()
    # This record could not open the other file anyway, so nothing about it had to change.
    assert (kit.folder/pairing.RECORD).read_bytes() == before and kit.text() == "other"
    kit.disk.rename(other)
    recorded.rename(kit.disk)
    kit.recognized("back", (f"read {NOTE}", "first"), HELLO)
    # Now the recorded file itself, changed on the host, used for one boot and then put back exactly as it was recorded.
    subprocess.run(["cp", "-a", kit.disk, recorded], check=True)
    os.utime(kit.disk)
    facts, own = kit.facts(), kit.record()["record"]
    with kit.start("changed") as s:
        kit.choose(s, CHANGED)
        s.g.submit("save", f"write {NOTE} second", "saved revision 2 (durable)")
        s.finish()
    assert kit.facts() == facts and kit.record()["record"] != own and kit.text() == "second"
    subprocess.run(["cp", "-a", recorded, kit.disk], check=True)
    kit.recognized("recorded", (f"read {NOTE}", "first"), HELLO)


def files(base, kind=Used):
    """Copy the files back one by one with their times. Leaving the disk alone changes nothing. Keep it at the next start."""
    kit = kind(base, "files")
    kit.newer()
    kit.restore(FILES)
    with kit.start("asks") as s:
        kit.withheld(s, RESTORED)
        s.finish()
    assert kit.everything() == kit.saved
    kit.import_refused(RESTORED)
    with kit.start("kept") as s:
        kit.choose(s, RESTORED)
        kit.keep(s, "changed")
        s.finish()
        assert DONE in s.log.read_text(), s.log.read_text()
    kit.settled((f"read {NOTE}", "first"))


def crashed(base, kind=Used):
    """Restore after a lost session, then lose the VM that uses the restored disk. Neither makes anything permanent."""
    kit = kind(base, "crashed")
    kit.newer(crash=True)
    kit.restore(WHOLE)
    with kit.start("asks") as s:
        kit.withheld(s, RESTORED)
        assert UNCLOSED not in s.log.read_text()
        assert kit.everything() == kit.saved
        kit.choose(s, RESTORED)
        kit.keep(s, "changed")
        s.g.submit("save", f"write {NOTE} third", "saved revision 2 (durable)")
        assert alive(s.vm)
        os.kill(s.vm, signal.SIGKILL)
        assert s.launcher.wait(timeout=20) not in (0, None)
        text = s.log.read_text()
        assert "was not made permanent" in text and DONE not in text, text
    assert kit.same_record() and kit.text() == "third"
    with kit.start("again") as s:
        kit.choose(s, RESTORED)
        s.g.submit("third", f"read {NOTE}", "third")
        kit.keep(s, "changed")
        s.finish()
    kit.settled((f"read {NOTE}", "third"))


def controls(base, kind=Used):
    """Other ways to restore have always asked. Each still does, for its own reason."""
    source = base.parent/"imported"
    source.write_text("newer")
    for name, how, reason in (("copied", "cp -r ../backup/. .", RESTORED), ("disk-only", "cp -a ../backup/volume-0.img .", CHANGED),
                              ("folder", "mv ../kit ../before && cp -a ../backup ../kit", DIFFERENT)):
        kit = kind(base, name)
        done = subprocess.run([sys.executable, "tools/storage.py", "--folder", kit.folder, "import", source, "@projects/newer"], capture_output=True, text=True)
        assert done.returncode == 0, done.stderr
        subprocess.run(how, shell=True, cwd=kit.folder, check=True)
        before = kit.everything()
        assert before["volume-0.img"] == kit.saved["volume-0.img"]
        kit.import_refused(reason)
        with kit.start("asks") as s:
            kit.withheld(s, reason)
            s.finish()
        assert kit.everything() == before


def earlier(base, kind=Used):
    """A backup from an earlier version, started with the current launcher as the guide says. Its record is not trusted, but it can be renewed."""
    kit = kind(base, "earlier")
    record = dict(version=1, images=kit.record()["images"])
    (kit.folder/pairing.RECORD).write_text(json.dumps(record))
    for name in LAUNCHER:
        (kit.folder/name).unlink()
    with zipfile.ZipFile(ARCHIVE) as current:
        current.extractall(kit.folder, LAUNCHER)
    kit.saved, kit.first = kit.everything(), json.dumps(record).encode()
    kit.import_refused(OLDER)
    with kit.start("asks") as s:
        kit.withheld(s, OLDER)
        s.finish()
    assert kit.everything() == kit.saved
    with kit.start("kept") as s:
        kit.choose(s, OLDER)
        s.g.submit("mine", f"read {NOTE}", "first")
        kit.keep(s, "changed")
        assert kit.same_record()
        s.finish()
    kit.recognized("cold", (f"read {NOTE}", "first"), HELLO)
    assert kit.record()["version"] == pairing.VERSION


CASES = dict(whole=whole, once=once, undone=undone, unstored=unstored, returns=returns, files=files, crashed=crashed, controls=controls, earlier=earlier)


def prepared(base):
    base.mkdir()
    with zipfile.ZipFile(ARCHIVE) as kit:
        extract_kit(kit, base)
    with start(base, "prepared", suite="restore") as s:
        s.g.submit("install", "install @downloads/greet.pkg", "Checking package... Ctrl+C to stop.", "Installed. Use apps to check the build.")
        s.g.submit("note", f"write {NOTE} first", "saved revision 1 (durable)")
        s.g.submit("plan", f"write {PLAN} early", "saved revision 1 (durable)")
        s.finish()


def main(names):
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        prepared(base := Path(tmp).resolve()/"base")
        for name in names or CASES:
            CASES[name](base)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the restore tests with Python assertions enabled")
    main(sys.argv[1:])
