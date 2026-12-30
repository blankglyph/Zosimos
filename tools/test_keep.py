"""Make a chosen disk image the workspace's own with storage keep, through the packaged launcher.

The extracted kit runs unchanged. The record may change only after Zosimos has
shut down or restarted by itself, and only for the exact file a person chose.
"""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

from fixture_io import copy_image
from bundle import BUILD
import pairing
from test_choice import STOPPED, TEMPORARY, USED, answer, ask, question
from test_grid import BANNER, DRAFT_NOTICE, PROMPT, editor_rows
from test_power_cut import FAILED, failing_from
from test_release import Copy, Desktop, Screen, prepared, rebooted, registrations, serial_of
from test_workspace import NOTE, OFFLINE, alive, command, gone

KEEP = "Keep it? yes + Enter or Esc> "
PENDING = ("This disk will become your permanent disk", "after a successful shutdown or reboot.", "To undo that: storage keep --cancel")
UNDONE = ("This disk will not be kept. It stays in use", "for this boot. Your saves are not changed.")
NOT_NOW = "Cancelled. For this boot only."
NONE = "No disk was chosen for this boot."
MOVED = ("Its file was moved or replaced meanwhile.", "This disk will not be kept.")
SILENT = ("The VM did not answer. This disk may not be", "kept. Check with storage keep.")
STILL = ("The VM did not answer. This disk may still", "be kept. Check with storage keep.")
REFUSED = ("The VM cannot keep this disk.", "It stays in use for this boot only.")
BUSY = "Another terminal is asking about a disk."
MEANING = dict(other=("It replaces the disk recorded before. That", "one stays as it is but no longer opens."),
               unclosed=("This system already used this disk. Its last", "session did not end normally."),
               changed=("This system already used this disk. It may", "have been changed or restored since then."),
               first=("No disk is recorded for this system yet.",))
DIFFERENT, UNCLOSED, CHANGED = "different file", "did not close normally", "changed after"
DONE = "is now this workspace's permanent disk"


class Kept(Copy):
    """A copy of the prepared kit whose disk a person may keep."""
    suite = "keep"

    def __init__(self, base, name):
        super().__init__(base, name)
        self.first = (self.folder/pairing.RECORD).read_bytes()

    def record(self):
        return json.loads((self.folder/pairing.RECORD).read_text())

    def names(self, disk=None):
        """The record names exactly this file, as it is now, and calls it closed."""
        with open(disk or self.disk, "rb") as f:
            return self.record()["images"][self.disk.name] == dict(file=pairing.file_identity(f.fileno()), **pairing.closing(f.fileno()))

    def choose(self, s, reason=DIFFERENT, step="chosen"):
        text = s.log.read_text()
        assert reason in text and "(CF)" in text, text
        ask(s.g, step+"-question", *question(self.disk, self.KIND, serial_of(s)))
        answer(s.g, step, "yes\n", USED)

    def question(self, s, meaning):
        return [f"{self.KIND} {self.disk.stat().st_size >> 20} MiB, serial ...{serial_of(s)[-8:]}", *MEANING[meaning],
                "After a shutdown or reboot this disk opens", "at every start with its own files and apps.",
                "Nothing is copied, merged or deleted.", "To undo before then: storage keep --cancel", KEEP]

    def keep(self, s, meaning="other", step="keep"):
        ask(s.g, step+"-question", *self.question(s, meaning), command="storage keep")
        answer(s.g, step, "yes\n", *PENDING)

    def recognized(self, name, *commands, **how):
        """The next start opens the disk by itself, with the ordinary VM and without a question."""
        with self.start(name, **how) as s:
            text = s.log.read_text()
            assert "offline" not in text and "id=release" not in Path(f"/proc/{s.vm}/cmdline").read_text(), text
            for i, (command, *out) in enumerate(commands):
                s.g.submit(f"open-{i}", command, *out)
            s.g.submit("nothing", "storage keep", NONE)
            s.finish()
            assert DONE not in s.log.read_text()
        assert self.names()

    def refused(self, name, reason=DIFFERENT):
        """The next start keeps the disk offline and changes neither it nor the record."""
        before = self.held_now()
        with self.start(name) as s:
            assert reason in s.log.read_text() and "(CF)" in s.log.read_text(), s.log.read_text()
            s.g.submit("offline", f"write {NOTE} risky", *OFFLINE)
            s.finish()
        assert self.held_now() == before

    def held_now(self):
        return self.disk.read_bytes(), (self.folder/pairing.RECORD).read_bytes()

    def same_record(self):
        return (self.folder/pairing.RECORD).read_bytes() == self.first


def last(g, step, *rows):
    """Check only the end of a long answer, then clear it."""
    g.lines = [""]*(7-len(rows))+[*rows, PROMPT]
    g.verify(step, first_row=7-len(rows))
    g.clear(step+"-clear")


def other_terminal(g):
    left, right = g.lines, [BANNER, PROMPT]
    g.key("ctrl", "ret")
    g.verify_pair("second", 1, left, right)
    return left, right


def replaced(base, kind=Kept):
    """Look around, keep a replacement disk, go on working and shut down. It then opens by itself and a copy of it does not."""
    kit, prepared = kind(base, "replaced"), (base/"volume-0.img").read_bytes()
    with kit.start("first") as s:
        g = s.g
        g.submit("nothing", "storage keep", "Choose a disk first with storage use.")
        kit.choose(s)
        g.submit("document", f"read {NOTE}", "first")
        g.submit("app", "greet", "Hello from a local application!")
        g.type("storage\n")
        last(g, "for-now", "Disk is for this boot. See storage keep.")
        g.submit("before", f"write {NOTE} second", "saved revision 2 (durable)")
        for step, press in (("escape", lambda: g.key("esc")), ("word", lambda: g.type("n"))):
            ask(g, step+"-question", *kit.question(s, "other"), command="storage keep")
            press()
            answer(g, step, "", NOT_NOW, echo="")
        assert "You asked to keep" not in s.log.read_text()
        left, right = other_terminal(g)
        g.type("greet --wait\n")
        right = [BANNER, PROMPT+"greet --wait", "Waiting. Press Ctrl+C to stop.", ""]
        g.verify_pair("running", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("back", 0, left, right)
        # Another program keeps running and gets no part in the question.
        g.type("storage keep\n")
        left = kit.question(s, "other")
        g.verify_pair("question", 0, left, right)
        g.type("yes\n")
        left = [*left[-4:-1], KEEP+"yes", *PENDING, PROMPT]
        g.verify_pair("pending", 0, left, right)
        g.type(f"write {NOTE} third\n")
        left = (left[:-1]+[PROMPT+f"write {NOTE} third", "saved revision 3 (durable)", PROMPT])[-8:]
        g.verify_pair("after", 0, left, right)
        assert kit.same_record()
        g.key("ctrl", "bracket_right")
        g.verify_pair("stopping", 1, left, right)
        g.key("ctrl", "c")
        right = right[:-1]+[STOPPED, PROMPT]
        g.verify_pair("stopped", 1, left, right)
        s.finish()
        text = s.log.read_text()
        assert "Zosimos shut down." in text and DONE in text and "The disk recorded before was not changed." in text, text
        assert "asks about this disk again" not in text, text
    assert kit.names() and kit.text() == "third" and registrations(kit.folder) == registrations(base)
    kit.recognized("next", (f"read {NOTE}", "third"), ("greet", "Hello from a local application!"),
                   (f"write {NOTE} fourth", "saved revision 4 (durable)"))
    # The workspace that this disk came from was never part of it.
    assert (base/"volume-0.img").read_bytes() == prepared
    # An identical copy under the same name is still another file.
    kit.disk.rename(kit.root/"mine.img")
    copy_image(kit.root/"mine.img", kit.disk)
    kit.refused("copy")
    os.replace(kit.root/"mine.img", kit.disk)
    kit.recognized("restored", (f"read {NOTE}", "fourth"))


# Run the extracted launcher. Only the host storage calls during its one
# requested keep see an error. The next VM uses the actual record on disk.
FAILED_SYNC = """
import os, runpy, stat, sys
from pathlib import Path
from unittest.mock import patch

_, point, *sys.argv = sys.argv
sys.path.insert(0, str(Path(sys.argv[0]).parent))
import pairing
original = pairing.Workspace.keep

def keep(workspace, image):
    sync, read, failed = os.fsync, pairing.read, False
    def store(fd):
        nonlocal failed
        if stat.S_ISDIR(os.fstat(fd).st_mode) == (point == "directory"):
            assert not failed
            failed = True
            raise OSError(5, "test record sync failure")
        sync(fd)
    def verify(folder):
        return (None, None) if failed else read(folder)
    with patch.object(os, "fsync", store), patch.object(pairing, "read", verify):
        return original(workspace, image)

pairing.Workspace.keep = keep
runpy.run_path(sys.argv[0], run_name="__main__")
"""


def confirmation(base):
    """The same host error before or after replacement calls for different advice."""
    for point in ("temporary", "directory"):
        kit = Kept(base, "confirmation-" + point)
        python, *args = command(kit.folder)
        with kit.start("save", launcher=[python, "-c", FAILED_SYNC, point, *args]) as s:
            kit.choose(s)
            s.g.submit("write", f"write {NOTE} second", "saved revision 2 (durable)")
            kit.keep(s)
            if point == "directory":
                s.g.type("reboot\n")
                rebooted(s, "confirmation-recheck")
                s.g.submit("open", f"read {NOTE}", "second")
            s.finish()
            text = s.log.read_text()
            assert "test record sync failure" in text and DONE not in text, text
            if point == "temporary":
                assert "The earlier record is unchanged" in text and "could not confirm" not in text, text
                assert len(s.started()) == 1
            else:
                assert "could not confirm that the record is safely stored" in text and "will check" in text, text
                assert all(p not in text for p in ("unchanged", "protected again", "disk you kept")), text
                assert len(s.started()) == 2
        if point == "temporary":
            assert kit.same_record() and kit.text() == "second"
            kit.refused("next")
        else:
            assert kit.names()
            kit.recognized("next", (f"read {NOTE}", "second"))


def interrupted(base, kind=Kept):
    """Lose the kept disk's VM without a shutdown. Zosimos asks once, knows the disk and a guest reboot settles it."""
    kit = kind(base, "interrupted")
    with kit.start("first") as s:
        kit.choose(s)
        kit.keep(s)
        s.finish()
    with kit.start("lost") as s:
        s.g.submit("save", f"write {NOTE} second", "saved revision 2 (durable)")
        s.launcher.kill()
        s.launcher.wait(timeout=5)
    with kit.start("again") as s:
        g = s.g
        kit.choose(s, UNCLOSED)
        g.submit("survived", f"read {NOTE}", "second")
        kit.keep(s, "unclosed")
        g.edit("editor", f"edit {NOTE}", "second")
        g.type("my ")
        g.lines[-6:] = editor_rows("my second", column=3)
        g.verify("dirty")
        g.key("ctrl", "c")
        g.lines = (g.lines+[STOPPED, DRAFT_NOTICE, PROMPT])[-8:]
        g.verify("draft")
        g.submit("held", "reboot", "Checking jobs and flushing storage...", "Recover or discard the draft first.")
        assert UNCLOSED in s.log.read_text() and DONE not in s.log.read_text() and alive(s.vm)
        g.submit("discard", "edit discard draft", "Draft discarded.")
        g.submit("later", f"write {NOTE} third", "saved revision 3 (durable)")
        g.type("reboot\n")
        rebooted(s, "interrupted-next")
        text = s.log.read_text()
        assert DONE in text and "Zosimos restarted with the disk you kept." in text and "protected again" not in text, text
        assert "recorded before was not changed" not in text, text
        s.g.submit("open", f"read {NOTE}", "third")
        s.g.submit("nothing", "storage keep", NONE)
        s.finish()
        assert len(s.started()) == 2
    kit.recognized("next", (f"read {NOTE}", "third"))
    # Someone else writes to the closed file. Its record no longer describes it.
    os.utime(kit.disk, ns=(1, 1))
    with kit.start("touched") as s:
        kit.choose(s, CHANGED)
        kit.keep(s, "changed")
        s.finish()
    kit.recognized("settled", (f"read {NOTE}", "third"))


def returned(base):
    """Keep a second disk, then go back to the first one. Neither changes while the other one is in use."""
    kit = Kept(base, "returned")
    other = kit.root/"other.img"
    with kit.start("one") as s:
        kit.choose(s)
        s.g.submit("save", f"write {NOTE} second", "saved revision 2 (durable)")
        kit.keep(s)
        s.finish()
    old = kit.disk.read_bytes()
    kit.disk.rename(other)
    copy_image(base/"volume-0.img", kit.disk)
    with kit.start("two") as s:
        kit.choose(s)
        kit.keep(s)
        s.finish()
    kit.recognized("new", (f"read {NOTE}", "first"))
    new = kit.disk.read_bytes()
    assert other.read_bytes() == old and kit.names()
    kit.disk.rename(kit.root/"new.img")
    other.rename(kit.disk)
    kit.refused("ask-first")
    with kit.start("back") as s:
        kit.choose(s)
        s.g.submit("mine", f"read {NOTE}", "second")
        kit.keep(s)
        s.finish()
    kit.recognized("old", (f"read {NOTE}", "second"))
    assert (kit.root/"new.img").read_bytes() == new


def cancelled(base, kind=Kept):
    """Change your mind before shutdown, from either terminal. Saves stay and the record does not change."""
    kit = kind(base, "cancelled")
    with kit.start("first") as s:
        g = s.g
        kit.choose(s)
        g.submit("none", "storage keep --cancel", *UNDONE)
        kit.keep(s)
        g.submit("shown", "storage keep", *PENDING)
        g.type("storage\n")
        last(g, "listed", "Disk to become permanent. See storage keep.")
        g.submit("cancel", "storage keep --cancel", *UNDONE)
        g.type("storage\n")
        last(g, "for-now", "Disk is for this boot. See storage keep.")
        g.submit("save", f"write {NOTE} second", "saved revision 2 (durable)")
        # The other terminal answers the same question and then cancels for both.
        ask(g, "open-question", *kit.question(s, "other"), command="storage keep")
        left, right = other_terminal(g)
        g.type("storage keep\n")
        right = kit.question(s, "other")
        g.verify_pair("both", 1, left, right)
        g.type("yes\n")
        right = [*right[-4:-1], KEEP+"yes", *PENDING, PROMPT]
        g.verify_pair("second-pending", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("first-focused", 0, left, right)
        g.type("yes\n")
        left = [*left[-4:-1], KEEP+"yes", *PENDING, PROMPT]
        g.verify_pair("first-pending", 0, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("second-focused", 1, left, right)
        g.type("storage keep --cancel\n")
        right = (right[:-1]+[PROMPT+"storage keep --cancel", *UNDONE, PROMPT])[-8:]
        g.verify_pair("second-cancels", 1, left, right)
        g.type("storage keep --cancel\n")
        right = (right[:-1]+[PROMPT+"storage keep --cancel", *UNDONE, PROMPT])[-8:]
        g.verify_pair("twice", 1, left, right)
        s.finish()
        text = s.log.read_text()
        assert DONE not in text and "asks about this disk again" in text and "not made permanent" not in text, text
    assert kit.same_record() and kit.text() == "second"
    with kit.start("next") as s:
        kit.choose(s)
        s.g.submit("kept", f"read {NOTE}", "second")
        s.finish()
    assert kit.same_record()


def moved(base, kind=Kept):
    """The chosen file is replaced by an identical one, before the question and after the answer."""
    kit = kind(base, "moved")
    mine = kit.root/"mine.img"

    def swap():
        copy_image(kit.disk, kit.root/"twin.img")
        kit.disk.rename(mine)
        (kit.root/"twin.img").rename(kit.disk)

    with kit.start("before") as s:
        kit.choose(s)
        swap()
        s.g.submit("refused", "storage keep", *MOVED)
        s.g.submit("working", f"write {NOTE} second", "saved revision 2 (durable)")
        s.finish()
        text = s.log.read_text()
        assert "was moved, replaced or resized" in text and DONE not in text, text
    assert kit.same_record() and kit.text() == "first"
    os.replace(mine, kit.disk)
    assert kit.text() == "second"
    with kit.start("after") as s:
        kit.choose(s)
        kit.keep(s)
        swap()
        twin = kit.disk.read_bytes()
        s.g.submit("working", f"write {NOTE} third", "saved revision 3 (durable)")
        s.finish()
        text = s.log.read_text()
        assert "not made permanent, because its file was moved" in text and "moved or replaced meanwhile" in text and DONE not in text, text
    # Neither file is recorded, and the save is in the one that was chosen.
    assert kit.same_record() and kit.disk.read_bytes() == twin
    os.replace(mine, kit.disk)
    assert kit.text() == "third"
    kit.refused("next")


def unrecorded(base):
    """A damaged record is never replaced. Entries for other disks survive a successful one."""
    kit = Kept(base, "unrecorded")
    path = kit.folder/pairing.RECORD
    whole = kit.record()
    path.write_text("{")
    with kit.start("damaged") as s:
        kit.choose(s, "unreadable")
        s.g.submit("refused", "storage keep", *REFUSED)
        s.finish()
        assert "because the workspace record is unreadable" in s.log.read_text()
    assert path.read_text() == "{"
    whole["images"]["volume-9.img"] = elsewhere = dict(file="ext:00:1:00", state="closed", size=1, modified=2)
    path.write_text(json.dumps(whole))
    with kit.start("others") as s:
        kit.choose(s)
        kit.keep(s)
        s.finish()
    # The record came with this copy of the folder. The answer covers one disk, so nobody vouches for the other one.
    assert kit.record()["images"]["volume-9.img"] == dict(elsewhere, state="unconfirmed") and kit.names()
    pairing.save(kit.folder, {"volume-9.img": elsewhere})
    with kit.start("first") as s:
        kit.choose(s, "no record of this disk")
        kit.keep(s, "first")
        s.finish()
    # This time the record was this workspace's own, so the other entry stays exactly as it was.
    assert kit.record()["images"]["volume-9.img"] == elsewhere and kit.names()
    kit.recognized("next", (f"read {NOTE}", "first"))


def monitor(s, command, **arguments):
    """A command that may end the VM before it replies."""
    try:
        s.g.execute(command, **arguments)
    except (OSError, EOFError, ValueError, AssertionError):
        pass


def fault(s):
    """The guest loses its page tables, so the processor resets the machine. QEMU reports it exactly like a reboot from Zosimos."""
    with tempfile.TemporaryDirectory(prefix="zosimos-") as tmp:
        s.g.execute("human-monitor-command", **{"command-line": f"gdbserver unix:{tmp}/gdb,server=on,wait=off"})
        wipe = ("python root = int(gdb.execute('info registers cr3', to_string=True).split()[1], 16); "
                "gdb.selected_inferior().write_memory(root, bytes(4096)); "
                # Load the same root again, so that no cached translation can still reach a fault handler.
                "gdb.execute('maintenance packet P1d='+root.to_bytes(8, 'little').hex())")
        steps = [f"target remote {tmp}/gdb", "maintenance packet Qqemu.PhyMemMode:1", wipe, "maintenance packet Qqemu.PhyMemMode:0", "detach"]
        subprocess.run(["gdb", "-nx", "-batch", *(a for step in steps for a in ("-ex", step))],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20, check=True)
    s.g.key("a")  # An idle processor needs an interrupt before it notices.


ENDINGS = dict(closed=(lambda s: monitor(s, "quit"), 0),  # QEMU reports a closed GTK window in the same way.
               reset=(lambda s: monitor(s, "system_reset"), 1),
               fault=(fault, 1),
               vm=(lambda s: os.kill(s.vm, signal.SIGKILL), 1),
               stopped=(lambda s: os.kill(s.vm, signal.SIGTERM), 0),
               launcher=(lambda s: s.launcher.kill(), -signal.SIGKILL))


def ended(base, name, kind=Kept):
    """Every end other than a Zosimos shutdown leaves the record alone and keeps the saves."""
    kit = kind(base, "ended-"+name)
    end, status = ENDINGS[name]
    with kit.start("only") as s:
        kit.choose(s)
        kit.keep(s)
        s.g.submit("save", f"write {NOTE} second", "saved revision 2 (durable)")
        old = s.vm
        end(s)
        assert s.launcher.wait(timeout=20) == status, s.log.read_text()
        if name in ("reset", "fault"):
            # Even a guest-reset event needs the kernel's deliberate restart byte.
            assert len(s.started()) == 1 and "Session interrupted. No automatic restart." in s.log.read_text()
        if name == "launcher":
            assert alive(old)
            s.g.submit("unknown", "storage keep", *SILENT)
            s.g.submit("not-cancelled", "storage keep --cancel", *STILL)
            s.g.type("shutdown\n")
            gone(old)
        else:
            text = s.log.read_text()
            assert "was not made permanent, because Zosimos did not shut down or restart by itself" in text and DONE not in text, text
    assert kit.same_record() and kit.text() == "second"
    with kit.start("next") as s:
        if name in ("reset", "fault"):
            held = kit.held_now()
            s.g.submit("offline", f"write {NOTE} risky", *OFFLINE)
            assert kit.held_now() == held
        kit.choose(s)
        s.g.submit("kept", f"read {NOTE}", "second")
        s.finish()


def failure(base, kind=Kept):
    """The drive fails after the answer. Zosimos cannot shut down cleanly, so the disk does not become permanent."""
    kit = kind(base, "failure")
    # Count what one save writes before each flush, on a disk that works.
    with kit.start("measure") as s:
        kit.choose(s)
        stats = lambda: next(d["stats"] for d in s.g.execute("query-blockstats") if d.get("device") == "data0")
        before = stats()
        s.g.submit("save", f"write {NOTE} second", "saved revision 2 (durable)")
        after = stats()
        writes, flushes = (after[k]-before[k] for k in ("wr_operations", "flush_operations"))
        s.finish()
    assert flushes == 2
    # test_power_cut.py checks this order: the contents, a flush, two writes that commit them and a flush.
    failing_from(kit.root, writes+flushes, [writes-2, 2]*2)
    with kit.start("only", "fault") as s:
        g = s.g
        kit.choose(s)
        g.submit("before", f"write {NOTE} third", "saved revision 3 (durable)")
        kit.keep(s)
        g.submit("lost", f"write {NOTE} fourth", *FAILED)
        g.submit("temporary", f"write {TEMPORARY} safe", "saved revision 1 (volatile)")
        for step in ("shutdown", "reboot"):
            g.submit(step, step, "Checking jobs and flushing storage...", kit.LOST)
        assert alive(s.vm) and kit.same_record()
        g.submit("still", "storage keep", *PENDING)
        monitor(s, "quit")
        assert s.launcher.wait(timeout=20) == 0
        text = s.log.read_text()
        assert "was not made permanent" in text and DONE not in text, text
    assert kit.same_record() and kit.text() == "third"
    with kit.start("next") as s:
        kit.choose(s)
        s.g.submit("kept", f"read {NOTE}", "third")
        s.finish()


def slow(base):
    """The launcher does not answer for a while. Others keep working, and only a real answer counts."""
    kit = Kept(base, "slow")
    with kit.start("only") as s:
        g = s.g
        kit.choose(s)
        ask(g, "question", *kit.question(s, "other"), command="storage keep")
        left, right = other_terminal(g)
        g.key("ctrl", "bracket_right")
        g.verify_pair("first", 0, left, right)
        os.kill(s.launcher.pid, signal.SIGSTOP)
        g.type("yes\n")
        left = [*left[1:-1], KEEP+"yes", ""]
        began = time.monotonic()
        g.key("ctrl", "bracket_right")
        g.verify_pair("switched", 1, left, right, timeout=2)
        g.type(f"write {TEMPORARY} safe\n")
        right = right[:-1]+[PROMPT+f"write {TEMPORARY} safe", "saved revision 1 (volatile)", PROMPT]
        g.verify_pair("working", 1, left, right, timeout=2)
        g.type("storage keep\n")
        right = (right[:-1]+[PROMPT+"storage keep", BUSY, PROMPT])[-8:]
        g.verify_pair("busy", 1, left, right, timeout=2)
        assert time.monotonic()-began < 4
        left = [*left[2:-1], *SILENT, PROMPT]
        g.verify_pair("silent", 1, left, right, timeout=10)
        assert kit.same_record()
        os.kill(s.launcher.pid, signal.SIGCONT)
        # The late answer belongs to an old question. The launcher did note the wish, and only it can say so.
        g.type("storage keep\n")
        right = (right[:-1]+[PROMPT+"storage keep", *PENDING, PROMPT])[-8:]
        g.verify_pair("known", 1, left, right)
        g.type("storage keep --cancel\n")
        right = (right[:-1]+[PROMPT+"storage keep --cancel", *UNDONE, PROMPT])[-8:]
        g.verify_pair("undone", 1, left, right)
        s.finish()
    assert kit.same_record()


def windowed(base, frontend, kind=Kept):
    """The shipped launcher with its own window. Closing it settles nothing. A reboot from Zosimos does."""
    accel, title = {"qemu-gtk": ("tcg", "QEMU"), "gtk": ("tcg", "Zosimos - GTK"), "vulkan": ("kvm", "Vulkan")}[frontend]
    kit = kind(base, "window-"+frontend)
    with (Screen if frontend != "vulkan" else Desktop)() as screen:
        with kit.start("closed", window=frontend, accel=accel, env=screen.env) as s:
            screen.launcher = s.launcher.pid
            shown = screen.one(title)
            kit.choose(s)
            kit.keep(s)
            s.g.submit("save", f"write {NOTE} second", "saved revision 2 (durable)")
            screen.close(shown)
            if frontend != "qemu-gtk":
                # This window only gives advice. Losing it pauses the VM, and Ctrl+C then ends the session.
                assert screen.one("type shutdown in the guest") == shown
                os.kill(s.launcher.pid, signal.SIGINT)
            assert (s.launcher.wait(timeout=20) == 0) == (frontend == "qemu-gtk")
            text = s.log.read_text()
            assert "was not made permanent" in text and DONE not in text, text
        assert kit.same_record() and kit.text() == "second"
        with kit.start("kept", window=frontend, accel=accel, env=screen.env) as s:
            screen.launcher = s.launcher.pid
            shown = screen.one(title)
            kit.choose(s)
            kit.keep(s)
            if frontend != "qemu-gtk":
                os.kill(shown[1], signal.SIGKILL)
                shown = screen.one(title, other=shown)
                until = time.monotonic()+10
                while not s.g.execute("query-status")["running"]:
                    assert time.monotonic() < until, s.log.read_text()
                    time.sleep(.05)
                s.g.submit("reconnected", "storage keep", *PENDING)
            s.g.type("reboot\n")
            rebooted(s, "window-"+frontend+"-next")
            screen.one(title, other=shown)
            assert "Zosimos restarted with the disk you kept." in s.log.read_text()
            s.g.submit("open", f"read {NOTE}", "second")
            s.finish()
    assert kit.names()


# Run by hand, like the two window cases in test_release.py and for the same reasons.
WINDOWS = {n: lambda b, n=n: windowed(b, n) for n in ("qemu-gtk", "gtk", "vulkan")}
CASES = dict(replaced=replaced, confirmation=confirmation, interrupted=interrupted, returned=returned, cancelled=cancelled, moved=moved, unrecorded=unrecorded,
             **{name: lambda b, name=name: ended(b, name) for name in ENDINGS}, failure=failure, slow=slow)


def main(names):
    # A shell starts background jobs with Ctrl+C ignored, and the launcher under test would inherit that.
    signal.signal(signal.SIGINT, signal.default_int_handler)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        prepared(base := Path(tmp).resolve()/"base", "keep")
        for name in names or CASES:
            (CASES | WINDOWS)[name](base)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the keep tests with Python assertions enabled")
    main(sys.argv[1:])
