"""Choose and keep a disk behind a standalone SATA controller, through the packaged launcher.

The extracted kit, its launcher and every program run unchanged. The launcher is
asked for its other controller. Several journeys are those of test_release.py,
test_keep.py and test_restore.py, run once more on SATA. Extra disks on the same controller come from
the QEMU command, like a person's own VM. They are writable, so a write to the
wrong one would show. Only healthy() has no launcher, because the kit's own one
attaches a single disk.
"""
from contextlib import contextmanager
import os
from pathlib import Path
import signal
import sys
import tempfile
import time
import zipfile

from fixture_io import copy_image, restore_image
from bundle import BUILD
from desk import CHECKING, SAVED, WORDS, Desk
from mvp import ARCHIVE
import pairing
from test_choice import KEPT as NOT_USED, LOCKED, MOVED, PICK, SAME, TEMPORARY, USED, answer, ask, question, row
from test_compute import prepare
from test_copies import digest
from test_drives import failing, sata
import test_keep as keep
from test_keep import DIFFERENT, DONE, MOVED as SWAPPED, Kept
from test_mvp import extract_kit
from test_power_cut import FAILED, failing_from
import test_release as release
from test_release import rebooted, registrations, serial_of
import test_restore as restore
from test_shared import Kit, encode_drive
from test_workspace import NOTE, OFFLINE, alive, command, gone, start
from volume import Volume, append, create

UNCERTAIN = ("save uncertain, reopen before retry",)
GREET = ("greet", "Hello from a local application!")
PLAN = "@projects/plan"


class Sata(Kept):
    """A copy of the prepared kit. The launcher puts its disk on port 1 of a separate SATA controller."""
    suite, KIND, LOST = "sata", "AHCI", "Storage unavailable. Check and retry."

    @contextmanager
    def start(self, step, point=None, *, beside=(), port=1, **options):
        """beside holds (port, file, serial) for disks the launcher did not attach."""
        extra = [a for n, (at, file, serial) in enumerate(beside) for a in (
            "-drive", f"if=none,format=raw,id=beside{n},file={file}", "-device", f"ide-hd,bus=sata.{at},drive=beside{n},serial={serial}")]
        if port != 1:
            options["swap"] = "bus=sata.1,", f"bus=sata.{port},"
        launcher = command(self.folder, options.get("accel", "tcg"), options.get("window"))
        with super().start(step, point, launcher=[*launcher, "--controller", "sata"], extra=[*options.pop("extra", ()), *extra], **options) as s:
            if not options.get("window") and self.disk.exists():
                line = Path(f"/proc/{s.vm}/cmdline").read_text()
                assert f"ide-hd,bus=sata.{port},drive=data0" in line and "virtio-blk-pci,disable-legacy" not in line, line
            yield s


class Used(Sata, restore.Used):
    """The same, but recognized from the start and with a backup of its whole folder."""


def prepared(base):
    """An installation with a document, then a backup of its disk, then an application and a second document."""
    base.mkdir()
    with zipfile.ZipFile(ARCHIVE) as kit:
        extract_kit(kit, base)
    how = dict(suite="sata", launcher=[*command(base), "--controller", "sata"])
    with start(base, "first", **how) as s:
        # A new kit sets itself up and opens its own disk on this controller as on the usual one.
        assert "offline" not in s.log.read_text(), s.log.read_text()
        s.g.submit("write", f"write {PLAN} early", "saved revision 1 (durable)")
        s.finish()
    copy_image(base/"volume-0.img", base/"early.img")
    with start(base, "prepared", **how) as s:
        s.g.submit("install", "install @downloads/greet.pkg", "Checking package... Ctrl+C to stop.",
                   "Installed. Use apps to check the build.")
        s.g.submit("write", f"write {NOTE} first", "saved revision 1 (durable)")
        s.finish()
        assert "id=release" not in s.log.read_text()


def ordinary(base):
    """The usual Virtio start beside SATA hardware of every kind. Nothing about it changes, and only a true double stops it."""
    kit = Sata(base, "ordinary")
    with kit.start("keep") as s:
        kit.choose(s)
        kit.keep(s)
        s.finish()
    copy = kit.root/"copy.img"
    copy_image(kit.disk, copy)
    append(Volume(copy), "projects/copy", b"newer")
    held = digest(copy)
    recorded = pairing.json.loads((kit.folder/"mounts.json").read_text())["disks"][0]["serial"]

    def disk(bus, serial):
        return ["-drive", f"if=none,format=raw,id=copy,file={copy}", "-device", f"ide-hd,bus={bus},drive=copy,serial={serial}"]

    port = ["-device", "pcie-root-port,id=p1,chassis=1,slot=3,addr=03.0"]
    own = ["-device", "ich9-ahci,id=own,addr=0b.0"]
    # Built in, behind a bridge or sharing its device: not looked at, whatever such a disk says it is.
    cases = dict(built_in=disk("ide.0", recorded), bridge=[*port, "-device", "ich9-ahci,id=far,bus=p1", *disk("far.0", recorded)],
                 function=["-device", "ich9-ahci,id=part,addr=0c.0,multifunction=on", *disk("part.0", recorded)],
                 # Standing alone, it is looked at and has to differ.
                 empty=own, optical=[*own, "-device", "ide-cd,bus=own.2"], copy=[*own, *disk("own.3", "OTHER-COPY-22222222")])
    for revision, (name, extra) in enumerate(cases.items(), 2):
        with start(kit.folder, "ordinary-"+name.replace("_", "-"), suite="sata", extra=extra) as s:
            assert "offline" not in s.log.read_text(), s.log.read_text()
            s.g.submit("read", f"read {NOTE}", "first" if revision == 2 else str(revision-1))
            s.g.submit("write", f"write {NOTE} {revision}", f"saved revision {revision} (durable)")
            s.finish()
        assert digest(copy) == held and kit.names()
    before = kit.held_now()
    with start(kit.folder, "ordinary-double", suite="sata", extra=[*own, *disk("own.3", recorded)]) as s:
        assert "(CA)" in s.log.read_text(), s.log.read_text()
        s.g.submit("offline", f"read {NOTE}", *OFFLINE)
        s.g.submit("temporary", f"write {TEMPORARY} safe", "saved revision 1 (volatile)")
        s.finish(lost=True)
    assert (digest(copy), kit.held_now()[0]) == (held, before[0])


def ports(base, mine):
    """Four disks on one controller. Say no, name two wrong ones, then use and keep the right one.
    It opens by itself after a shutdown (older) and a reboot (newer), and at every start from then on."""
    kit = Sata(base, "ports-"+mine)
    others = {n: kit.root/f"{n}.img" for n in ("other", "unrelated", "twin")}
    if mine == "older":
        restore_image(base/"early.img", kit.disk)
    copy_image(base/("volume-0.img" if mine == "older" else "early.img"), others["other"])
    append(Volume(others["other"]), "projects/copy", b"went its own way")
    create(others["unrelated"])
    append(Volume(others["unrelated"]), "projects/note", b"not yours")
    copy_image(kit.disk, others["twin"])
    held = {n: digest(p) for n, p in others.items()}
    names = {n: f"DISK-{n.upper()}" for n in others}
    apps = registrations(kit.folder)
    assert bool(apps) == (mine == "newer") != bool(Volume(others["other"]).read_registrations())
    # On both sides of the launcher's own port.
    beside = [(0, others["other"], names["other"]), (3, others["unrelated"], names["unrelated"]), (5, others["twin"], names["twin"])]
    text, own = ("early", PLAN) if mine == "older" else ("first", NOTE)
    with kit.start("first", beside=beside) as s:
        g, d = s.g, Desk(s.g)
        serial = serial_of(s)
        size = kit.disk.stat().st_size >> 20
        rows = [row(1, "AHCI", others["other"], names["other"]), row(2, "AHCI", kit.disk, serial),
                f"3  AHCI {size} MiB  another installation", row(4, "AHCI", others["twin"], names["twin"]), SAME]

        def named(number, file, known):
            d.put("storage use", *rows, reader=PICK)
            asked = question(file, "AHCI", known, number)
            d.put(str(number), *asked[:-1], reader=asked[-1])

        d.put("write @temporary/one alpha", SAVED.format(1))
        for key, echo in ((["esc"], ""), (["3"], ""), (["2"], None)):
            d.put("storage use", *rows, reader=PICK)
            if echo is None:
                g.type("2")
                d.panes[0][-1] += "2"
                key = ["1"]
            d.says(key, NOT_USED)
        # The launcher attached none of these, so it can vouch for none. The place in the request says which one is meant.
        named(1, others["other"], names["other"])
        d.put("yes", *LOCKED)
        named(4, others["twin"], names["twin"])
        d.put("yes", *LOCKED)
        named(2, kit.disk, serial)
        d.says(["esc"], NOT_USED)
        d.put(f"read {own}", *OFFLINE)
        assert release.written(s) == 0 and kit.held_now()[0] == (base/("early.img" if mine == "older" else "volume-0.img")).read_bytes()
        named(2, kit.disk, serial)
        d.put("yes", USED)
        d.put(f"read {own}", text)
        d.put("read @projects/copy", "not found", "Check names with ls or collections.")
        if mine == "newer":
            d.put(*GREET)
        d.put(f"write {own} kept", "saved revision 2 (durable)")
        asked = kit.question(s, "other")
        d.put("storage keep", *asked[:-1], reader=asked[-1])
        d.put("yes", *keep.PENDING)
        d.put("read @temporary/one", "alpha")
        assert kit.same_record()
        if mine == "older":
            s.finish()
            assert DONE in s.log.read_text(), s.log.read_text()
        else:
            # The launcher records the disk and starts the next VM itself, which opens it without a question.
            g.type("reboot\n")
            rebooted(s, f"ports-{mine}-next")
            assert "Zosimos restarted with the disk you kept." in s.log.read_text(), s.log.read_text()
            s.g.submit("open", f"read {own}", "kept")
            s.g.submit("app", *GREET)
            s.finish()
    assert kit.names() and Volume(kit.disk).read(own[1:]) == b"kept" and registrations(kit.folder) == apps
    # A cold start with the same four disks, then with every one of them on another port, then alone on the usual controller.
    opens = [(f"read {own}", "kept"), *([GREET] if mine == "newer" else [])]
    kit.recognized("cold", *opens, beside=beside)
    kit.recognized("swapped", *opens, beside=[(5-at, file, serial) for at, file, serial in beside], port=4)
    with start(kit.folder, f"ports-{mine}-virtio", suite="sata") as s:
        assert "offline" not in s.log.read_text()
        s.g.submit("read", f"read {own}", "kept")
        s.finish()
    assert {n: digest(p) for n, p in others.items()} == held


def changed(base):
    """The disk changes during the question, before the yes. Then its file is replaced after it was to be kept."""
    kit = Sata(base, "changed")
    with kit.start("asked") as s:
        ask(s.g, "question", *question(kit.disk, "AHCI", serial_of(s)))
        append(Volume(kit.disk), "projects/late", b"late")
        after = digest(kit.disk)
        answer(s.g, "refused", "yes\n", "The disk changed. It was not used.", "Look again with storage use.")
        ask(s.g, "again", *question(kit.disk, "AHCI", serial_of(s)))
        answer(s.g, "outside", "yes\n", *MOVED)
        s.g.submit("offline", f"write {NOTE} risky", *OFFLINE)
        s.finish()
    assert digest(kit.disk) == after and kit.same_record()
    with kit.start("used") as s:
        kit.choose(s)
        s.g.submit("late", "read @projects/late", "late")
        kit.keep(s)
        mine = kit.root/"mine.img"
        copy_image(kit.disk, kit.root/"twin.img")
        kit.disk.rename(mine)
        (kit.root/"twin.img").rename(kit.disk)
        s.g.submit("noticed", "storage keep", *SWAPPED)
        s.finish()
        assert DONE not in s.log.read_text()
    assert kit.same_record()


def lost(base):
    """The disk stops at the first write of a save, at its first flush and at its last one. Everything else goes on."""
    kit = Sata(base, "lost")
    with kit.start("measure") as s:
        kit.choose(s)
        stats = lambda: next(d["stats"] for d in s.g.execute("query-blockstats") if d.get("device") == "data0")
        before = stats()
        s.g.submit("save", f"write {NOTE} one", "saved revision 2 (durable)")
        writes, flushes = (stats()[k]-before[k] for k in ("wr_operations", "flush_operations"))
        s.finish()
    assert flushes == 2
    revision, text = 2, "one"
    for name, step, said in (("write", 0, FAILED), ("flush", writes-2, UNCERTAIN), ("last-flush", writes+1, UNCERTAIN)):
        failing_from(kit.root, step, [writes-2, 2])
        with kit.start(name, "fault") as s:
            kit.choose(s)
            kit.keep(s)
            s.g.lines = s.g.lines[-8:]
            d = Desk(s.g)
            d.put(f"write {NOTE} {name}", *said)
            d.second()
            d.put("write @temporary/one alpha", SAVED.format(1))
            for word in WORDS:
                # Zosimos used this disk, so unlike a disk that never started it holds a shutdown back.
                d.put(word, CHECKING, kit.LOST)
            d.put("read @temporary/one", "alpha")
            assert alive(s.vm) and kit.same_record()
            keep.monitor(s, "quit")
            assert s.launcher.wait(timeout=20) == 0
            assert "was not made permanent" in s.log.read_text() and DONE not in s.log.read_text(), s.log.read_text()
        assert kit.same_record() and kit.text() in (text, name)
        text = kit.text()
        assert text == ("one" if name == "write" else text)
        print("After the lost", name, "the disk holds", text, flush=True)
    # The disk is back. It has to be chosen again, and this time keeping it works.
    with kit.start("returned") as s:
        kit.choose(s)
        s.g.submit("read", f"read {NOTE}", text)
        kit.keep(s)
        s.finish()
    kit.recognized("kept", (f"read {NOTE}", text), GREET)


def away(base):
    """A kept disk is missing at one start and back at the next."""
    kit = Sata(base, "away")
    with kit.start("keep") as s:
        kit.choose(s)
        kit.keep(s)
        s.finish()
    record = kit.held_now()[1]
    kit.disk.rename(kit.root/"away.img")
    with kit.start("without") as s:
        assert "it is missing" in s.log.read_text() and "(C9)" in s.log.read_text(), s.log.read_text()
        s.g.submit("offline", f"read {NOTE}", *OFFLINE)
        s.g.submit("nothing", "storage use", "No disk to choose.", "Check connections and restart.")
        s.g.submit("temporary", "write @temporary/one safe", "saved revision 1 (volatile)")
        s.finish(lost=True)
    (kit.root/"away.img").rename(kit.disk)
    assert kit.held_now()[1] == record
    kit.recognized("back", (f"read {NOTE}", "first"), GREET)


def ending(base):
    """Lose the VM or the launcher after Zosimos said goodbye and before the VM is gone. Nothing becomes permanent."""
    for word in WORDS:
        for who in ("vm", "launcher"):
            kit = Sata(base, f"ending-{word}-{who}")
            # QEMU stops where it would otherwise exit.
            with kit.start("only", extra=["-no-shutdown"]) as s:
                kit.choose(s)
                kit.keep(s)
                s.g.submit("save", f"write {NOTE} second", "saved revision 2 (durable)")
                s.g.type(word+"\n")
                until = time.monotonic()+20
                while s.g.execute("query-status")["status"] != "shutdown":
                    assert time.monotonic() < until
                    time.sleep(.02)
                old = s.vm
                if who == "launcher":
                    s.launcher.kill()
                    s.launcher.wait(timeout=5)
                os.kill(old, signal.SIGKILL)
                gone(old)
                if who == "vm":
                    assert s.launcher.wait(timeout=20) not in (0, None) and "was not made permanent" in s.log.read_text(), s.log.read_text()
                assert DONE not in s.log.read_text() and len(s.started()) == 1
            assert kit.same_record() and kit.text() == "second"
            kit.refused("next")


def healthy(base):
    """Two recorded disks on one controller. One fails during a save, the other one keeps saving, and shutdown waits for both."""
    prepare(two := base.parent/"two")  # beside the shared kit, which later cases back up whole
    kit = Kit(two, "sata-two")
    kit.record([encode_drive(kit.serial), encode_drive("DISK-B")])

    def one_lost(g):
        g.submit("lost", "write @documents/lost risky", *FAILED)
        g.submit("offline", "read @documents/base", *OFFLINE)
        g.submit("still", "write @home/still here", "saved revision 1 (durable)")
        g.submit("temporary", "write @temporary/one safe", "saved revision 1 (volatile)")
        for word in WORDS:
            g.submit(word, word, CHECKING, "Storage unavailable. Check and retry.")
        g.submit("on", "read @temporary/one", "safe")
        g.submit("reread", "read @home/still", "here")

    before = digest(kit.files[1])
    kit.run("sata-one-fails", sata({0: (kit.files[0], kit.serial), 4: (failing(kit.folder, kit.files[1], "write_aio"), "DISK-B")}), fails=one_lost)
    assert digest(kit.files[1]) == before
    kit.run("sata-returned", sata({4: (kit.files[0], kit.serial), 0: (kit.files[1], "DISK-B")}))
    assert Volume(kit.files[0]).read("home/still") == b"here"


JOURNEYS = dict(replaced=lambda b: keep.replaced(b, Sata), interrupted=lambda b: keep.interrupted(b, Sata), cancelled=lambda b: keep.cancelled(b, Sata),
                **{"ended-"+n: lambda b, n=n: keep.ended(b, n, Sata) for n in keep.ENDINGS},
                **{"lost-"+p: lambda b, p=p: release.interrupted(b, p, Sata) for p in ("question", "commit", "ready", "answer")},
                vm=lambda b: release.lost_vm(b, Sata), saving=lambda b: release.saving(b, Sata),
                **{"restored-"+n: lambda b, n=n: restore.CASES[n](b, Used) for n in ("whole", "once", "undone", "unstored", "files", "crashed")})
CASES = dict(ordinary=ordinary, older=lambda b: ports(b, "older"), newer=lambda b: ports(b, "newer"), changed=changed, lost=lost, away=away,
             ending=ending, healthy=healthy, **JOURNEYS)
# Run by hand, like the window cases in test_keep.py and for the same reasons.
WINDOWS = {n: lambda b, n=n: keep.windowed(b, n, Sata) for n in ("qemu-gtk", "gtk", "vulkan")}


def main(names):
    # A shell starts background jobs with Ctrl+C ignored, and the launcher under test would inherit that.
    signal.signal(signal.SIGINT, signal.default_int_handler)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        prepared(base := Path(tmp).resolve()/"base")
        for name in names or CASES:
            (CASES | WINDOWS)[name](base)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the SATA tests with Python assertions enabled")
    main(sys.argv[1:])
