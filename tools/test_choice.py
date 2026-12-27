"""Choose a disk that startup did not recognize, from the running desktop of the ordinary kit.

The shipped programs and the launcher's own release code run for real. Only the
drives differ from the packaged launcher, which attaches one Virtio image. All
of them start protected. test_release.py covers the packaged launcher itself.
"""
from contextlib import contextmanager, nullcontext
from hashlib import sha256
import os
from pathlib import Path
import shutil
import struct
import sys
import tempfile
import time

from fixture_io import copy_image, write_image
from bundle import BUILD, make_image
from desk import Desk
import pairing
import release
from mvp_vm import FUNCTIONAL, select_profile
from regression_timeline import phase as report_phase
from storage import GRID_APPS, encode_drive, encode_layout, encode_mounts
from test import recorded_serial
from test_boot import memory, symbols
from test_compute import NOTE, STOPPED, launch, prepare, settle
from test_copies import OFFLINE, attach, digest, later_format, without_data
from test_drives import DISK, OURS, partition
from test_grid import BANNER, DRAFT_NOTICE, PROMPT, editor_rows
from test_hardware_move import A, profile
from test_offline import debug, machine
from test_power_cut import FAILED, failing_from
from volume import PAGE, SECOND, Volume, append, create

HINT = "Disk not recognized. Try storage use."
ASK = "Use for this boot? yes + Enter or Esc> "
PICK = "Disk number + Enter, or Esc> "
USED = "In use for this boot. Check with storage."
LOCKED = ("The VM did not unlock this disk.", "It was not used or changed.")
MOVED = ("Its file changed outside Zosimos. Not used.", "Shut down and start again to look at it.")
UNSURE = ("The VM did not confirm. Disk not used.", "Shut down before you try again.")
KEPT = "Cancelled. No disk was changed."
SAME = "Some of these hold the same files."
TEMPORARY = "@temporary/note"
FIRST, SECOND_DISK = "OTHER-DISK-11111111", "OTHER-DISK-22222222"  # QEMU allows 20 characters.


def facts(path):
    """What the question must say, counted independently of the guest."""
    v = Volume(path)
    files = sum(1 for parent, _, directory, *_ in v.entries.values() if parent and not directory)
    return v.generation, files, len(v.read_registrations())


def amount(n, word):
    return f"{n} {word}" + ("" if n == 1 else "s")


def question(path, drive, serial, number=None):
    saves, files, apps = facts(path)
    row = f"{drive} {path.stat().st_size >> 20} MiB, " + (f"serial ...{serial[-8:]}" if serial else "no serial")
    return ["Startup could not confirm this disk.", row if number is None else f"{number}  {row}",
            ", ".join((amount(saves, "save"), amount(files, "file"), amount(apps, "app"))),
            "It may be an older or different copy.", "Saves change this disk. There is no undo.", ASK]


def row(number, drive, path, serial):
    return f"{number}  {drive} {path.stat().st_size >> 20} MiB  {amount(facts(path)[0], 'save')}  ...{serial[-8:]}"


def ask(g, step, *output, command="storage use"):
    """Submit a command that ends in a question instead of a prompt."""
    g.type(command+"\n")
    g.lines[-1] += command
    g.lines = (g.lines+list(output))[-8:]
    g.verify(step)


def answer(g, step, text, *output, echo=None, reader=PROMPT):
    g.type(text)
    g.lines[-1] += text.strip("\n") if echo is None else echo
    g.lines = (g.lines+[*output, reader])[-8:]
    g.verify(step)


def written(g):
    return sum(d["stats"]["wr_operations"] for d in g.execute("query-blockstats"))


class Kit:
    """One disposable copy of the prepared workspace. Its own disk is not attached unless asked for."""

    def __init__(self, base, root, name, *files, boot="choice.img"):
        self.folder = root/name
        self.folder.mkdir()
        copy_image(base/boot, self.folder/"boot.img")
        for file in files:
            copy_image(base/file, self.folder/file)
        self.name, self.files = name, files
        self.held = self.digests()

    def digests(self):
        return {p.name: digest(p) for p in self.folder.glob("*.img")}

    def path(self, file):
        return self.folder/file

    @contextmanager
    def start(self, step, *drives, debugged=False, namespaces=(), ports={}, change=lambda args: None, launcher=release.Release):
        """launcher answers release requests. None leaves out its answer line altogether."""
        report_phase(f"choice {self.name} {step}")
        args, self.stages, self.locked = profile(A), [], {}
        without_data(args)
        images = []

        def protect(device, file, slot, child=0):
            image = pairing.Image(self.folder, dict(name=file.split(":")[-1]))
            images.append(image)
            self.locked[release.pci_address(slot), child] = release.Drive(device, image, os.fstat(image.fd).st_size//PAGE)
            return file+",snapshot=on"

        for n, (file, serial, model) in enumerate(drives):
            slot = (5, 11, 12)[n]
            namespace = 1 if model == "NVMe" else 0
            attach(args, f"disk{n}", protect(f"disk{n}", file, slot, namespace), f"{slot:02x}", serial,
                   *(("nvme",) if namespace else ()))
        if namespaces:
            args += ["-device", f"nvme,id=n,serial={FIRST},addr=05.0"]
        for n, file in enumerate(namespaces, 1):
            args += ["-drive", f"if=none,format=raw,id=ns{n},file={protect(f'ns{n}', file, 5, n)}",
                     "-device", f"nvme-ns,bus=n,drive=ns{n},nsid={n}"]
        if ports:
            args += ["-device", "ich9-ahci,id=sata,addr=05.0"]
        for port, (file, serial) in ports.items():
            args += ["-drive", f"if=none,format=raw,id=port{port},file={protect(f'port{port}', file, 5, release.sata_place(port))}",
                     "-device", f"ide-hd,bus=sata.{port},drive=port{port},serial={serial}"]
        change(args)
        try:
            # These folders keep no workspace record, so there is none to renew. test_restore.py covers that.
            with launcher(self.locked, lambda image: None) if launcher else nullcontext() as self.unlock, \
                    machine(self.folder, f"choice-{self.name}-{step}", args, wait=False, stages=self.stages,
                            debug=debugged, unlock=self.unlock) as pair:
                yield pair
        finally:
            for image in images:
                os.close(image.fd)

    def states(self):
        return [drive.state for drive in self.locked.values()]

    def booted(self, g, code=0xcf):
        g.verify("boot")
        assert self.stages == [0xb0, 0xb3, 0xb6, code, 0xba, 0xbd], [hex(s) for s in self.stages]

    def unchanged(self, *changed):
        after = self.digests()
        assert {f: d for f, d in after.items() if f not in changed} == \
               {f: d for f, d in self.held.items() if f not in changed}
        for file in changed:
            assert after[file] != self.held[file], file


def off(g, vm, *, lost=False):
    """With lost, no disk is in use and @temporary holds something, so Zosimos asks first."""
    if lost:
        Desk(g).asks("shutdown")
    g.type("yes\n" if lost else "shutdown\n")
    assert vm.wait(timeout=20) == 0


def selected(base, root):
    """Bring storage online beside an unsaved draft, run the installed app and save. Then start again."""
    kit = Kit(base, root, "selected", "volume-0.img")
    disk, drive = kit.path("volume-0.img"), ("volume-0.img", FIRST, "virtio")
    with kit.start("first", drive) as (g, vm):
        kit.booted(g)
        g.submit("offline", f"read @{NOTE}", *OFFLINE)
        g.submit("temporary", f"write {TEMPORARY} safe", "saved revision 1 (volatile)")
        g.edit("draft", f"edit {TEMPORARY}", "safe")
        g.type("my ")
        left, right = g.lines, [BANNER, PROMPT]
        left[-6:] = editor_rows("my safe", column=3)
        g.verify("typed")
        g.key("ctrl", "ret")
        g.verify_pair("second", 1, left, right)
        g.type("storage use\n")
        right = [BANNER, PROMPT+"storage use", *question(disk, "virtio", FIRST)]
        g.verify_pair("question", 1, left, right)
        assert written(g) == 0
        g.type("yes\n")
        right = (right[:-1]+[ASK+"yes", USED, PROMPT])[-8:]
        g.verify_pair("online", 1, left, right)
        # The application was installed on this disk. It starts without a restart.
        running, done = launch(g, left, right, 1)
        g.key("ctrl", "bracket_right")
        settle(g, "back", 0, left, running, done)
        g.key("ctrl", "s")
        left = left[:-6]+["saved revision 2 (volatile)", PROMPT]
        settle(g, "draft-saved", 0, left, running, done)
        command = f"write @{NOTE} chosen"
        g.type(command+"\n")
        left = (left[:-1]+[PROMPT+command, "saved revision 2 (durable)", PROMPT])[-8:]
        settle(g, "durable", 0, left, running, done)
        g.key("ctrl", "bracket_right")
        settle(g, "refocus", 1, left, running, done)
        g.key("ctrl", "c")
        settle(g, "stopped", 1, left, (running[:-1]+[STOPPED, PROMPT])[-8:], done)
        off(g, vm)
    kit.unchanged("volume-0.img")
    assert Volume(disk).read(NOTE) == b"chosen"
    # The choice ended with that session. Nothing may use the disk before a new one.
    before = digest(disk)
    with kit.start("again", drive) as (g, vm):
        kit.booted(g)
        g.submit("offline", f"read @{NOTE}", *OFFLINE)
        assert digest(disk) == before and written(g) == 0
        ask(g, "question", *question(disk, "virtio", FIRST))
        answer(g, "online", "yes\n", USED)
        g.submit("kept", f"read @{NOTE}", "chosen")
        off(g, vm)


def cancelled(base, root):
    """Every way to say no, and no answer at all. Then shut down without ever using the disk."""
    kit = Kit(base, root, "cancelled", "volume-0.img")
    asked = question(kit.path("volume-0.img"), "virtio", FIRST)
    with kit.start("only", ("volume-0.img", FIRST, "virtio")) as (g, vm):
        kit.booted(g)
        for step, text, echo, out in (("escape", "\x1b", "", KEPT), ("word", "no", "", KEPT), ("enter", "\n", "", KEPT),
                                      ("half", "ye\n", "ye", KEPT), ("more", "yess", "yes", KEPT)):
            ask(g, step+"-question", *asked)
            if text == "\x1b":
                g.key("esc")
                answer(g, step, "", out, echo=echo)
            else:
                # A wrong key ends the question. The rest must not become a command.
                g.burst(text)
                g.lines = (g.lines[:-1]+[ASK+echo, out, PROMPT])[-8:]
                g.verify(step)
        ask(g, "stop-question", *asked)
        g.key("ctrl", "c")
        g.lines = (g.lines+["Command cancelled before launch.", PROMPT])[-8:]
        g.verify("stop")
        ask(g, "silent", *asked)
        left, right = g.lines, [BANNER, PROMPT]
        g.key("ctrl", "ret")
        g.verify_pair("second", 1, left, right)
        for command, *out in ((f"write {TEMPORARY} safe", "saved revision 1 (volatile)"), (f"read {TEMPORARY}", "safe"),
                              ("shutdown", "Checking jobs and flushing storage...", "Busy. Finish other commands first.")):
            g.type(command+"\n")
            right = (right[:-1]+[PROMPT+command, *out, PROMPT])[-8:]
            g.verify_pair(command.split()[0], 1, left, right)
        assert vm.poll() is None
        g.key("ctrl", "bracket_right")
        g.verify_pair("return", 0, left, right)
        g.key("esc")
        left = (left+[KEPT, PROMPT])[-8:]
        g.verify_pair("released", 0, left, right)
        # A disk nobody chose does not hold shutdown back. An unsaved draft does, before any question.
        g.type("clear\n")
        g.lines = left = [PROMPT]
        g.verify_pair("clear", 0, left, right)
        g.type(f"edit {TEMPORARY}\n")
        left = [PROMPT+f"edit {TEMPORARY}", *editor_rows("safe")]
        g.verify_pair("edit", 0, left, right)
        g.type("my ")
        left[-6:] = editor_rows("my safe", column=3)
        g.verify_pair("dirty", 0, left, right)
        g.key("ctrl", "c")
        left = (left+[STOPPED, DRAFT_NOTICE, PROMPT])[-8:]
        g.verify_pair("draft-kept", 0, left, right)
        for command, *out in (("shutdown", "Checking jobs and flushing storage...", "Recover or discard the draft first."),
                              ("edit discard draft", "Draft discarded.")):
            g.type(command+"\n")
            left = (left[:-1]+[PROMPT+command, *out, PROMPT])[-8:]
            g.verify_pair(command.split()[0]+"-draft", 0, left, right)
        assert written(g) == 0
        off(g, vm, lost=True)
    kit.unchanged()


def twins(base, root, order):
    """Two similar copies. The one the person names is used, wherever it is attached."""
    kit = Kit(base, root, "twins-"+order, "volume-0.img", "exact.img")
    recorded = recorded_serial(kit.path("boot.img"))
    drives = [("volume-0.img", FIRST, "virtio"), ("exact.img", SECOND_DISK, "NVMe")]
    if order == "reversed":
        drives.reverse()
    if order == "same-serial":
        drives = [(file, recorded, model) for file, _, model in drives]
    file, serial, model = drives[1]
    rows = [row(n+1, d[2], kit.path(d[0]), d[1]) for n, d in enumerate(drives)]
    with kit.start("only", *drives) as (g, vm):
        kit.booted(g, 0xca if order == "same-serial" else 0xcf)
        ask(g, "none", *rows, SAME, PICK)
        g.key("esc")
        g.lines = (g.lines+[KEPT, PROMPT])[-8:]
        g.verify("escape")
        ask(g, "list", *rows, SAME, PICK)
        # The number alone decides nothing yet. Another key instead of Enter cancels.
        g.type("2")
        g.lines = g.lines[:-1]+[PICK+"2"]
        g.verify("number")
        g.type("1")
        g.lines = (g.lines+[KEPT, PROMPT])[-8:]
        g.verify("number-cancelled")
        ask(g, "again", *rows, SAME, PICK)
        g.type("2")
        g.lines = g.lines[:-1]+[PICK+"2"]
        g.verify("number-again")
        g.key("ret")
        g.lines = (g.lines+[*question(kit.path(file), model, serial, 2)])[-8:]
        g.verify("question")
        answer(g, "online", "yes\n", USED)
        g.submit("save", f"write @{NOTE} chosen", "saved revision 2 (durable)")
        off(g, vm)
    kit.unchanged(file)
    assert Volume(kit.path(file)).read(NOTE) == b"chosen"


def changed(base, root):
    """The disk gains a save while the question is open. The old answer must not count,
    and the launcher never unlocks a file that changed since the VM started."""
    kit = Kit(base, root, "changed", "volume-0.img")
    disk = kit.path("volume-0.img")
    with kit.start("only", ("volume-0.img", FIRST, "virtio")) as (g, vm):
        kit.booted(g)
        ask(g, "question", *question(disk, "virtio", FIRST))
        append(Volume(disk), "projects/late", b"late")
        after = digest(disk)
        answer(g, "refused", "yes\n", "The disk changed. It was not used.", "Look again with storage use.")
        g.submit("offline", f"read @{NOTE}", *OFFLINE)
        assert digest(disk) == after and written(g) == 0
        assert kit.states() == ["protected"]
        ask(g, "again", *question(disk, "virtio", FIRST))
        answer(g, "moved", "yes\n", *MOVED)
        assert digest(disk) == after and written(g) == 0 and kit.states() == ["protected"]
        off(g, vm)
    with kit.start("next", ("volume-0.img", FIRST, "virtio")) as (g, vm):
        kit.booted(g)
        ask(g, "question", *question(disk, "virtio", FIRST))
        answer(g, "online", "yes\n", USED)
        g.submit("late", "read @projects/late", "late")
        off(g, vm)


def unsuitable(base, root):
    """Disks that no answer can make usable. Size, format and installation still count."""
    kit = Kit(base, root, "unsuitable", "volume-0.img", "blank.img", "unrelated.img")
    for name in ("later", "older", "grown", "cut"):
        copy_image(kit.path("volume-0.img"), kit.path(name+".img"))
    folder = kit.folder/"later"
    folder.mkdir()
    shutil.move(kit.path("later.img"), folder/"volume-0.img")
    later_format(folder)
    shutil.move(folder/"volume-0.img", kit.path("later.img"))
    with kit.path("older.img").open("r+b") as f:
        for block in (0, 1, SECOND, SECOND+1):
            f.seek(block*PAGE)
            f.write(pairing.OLD_MAGIC)
    size = kit.path("volume-0.img").stat().st_size
    with kit.path("grown.img").open("r+b") as f:
        f.truncate(size+(1 << 20))
    with kit.path("cut.img").open("r+b") as f:
        f.truncate(size-(1 << 20))
    kit.path("volume-0.img").unlink()
    kit.held = kit.digests()
    for step, drives, reasons in (
            ("format", ("later.img", "older.img", "blank.img"), ("needs newer Zosimos", "older format", "no Zosimos volume")),
            ("size", ("grown.img", "cut.img", "unrelated.img"), ("wrong size", "wrong size", "another installation"))):
        with kit.start(step, *((file, f"{FIRST[:-1]}{n}", "virtio") for n, file in enumerate(drives))) as (g, vm):
            kit.booted(g)
            rows = [f"{n+1}  virtio {kit.path(f).stat().st_size >> 20} MiB  {why}" for n, (f, why) in enumerate(zip(drives, reasons))]
            g.submit("refused", "storage use", *rows, "None of these can be used here.")
            g.submit("temporary", f"write {TEMPORARY} safe", "saved revision 1 (volatile)")
            assert written(g) == 0
            off(g, vm, lost=True)
    kit.unchanged()


def placed(base, root):
    """The recorded place inside a partitioned disk applies to a chosen disk as well."""
    kit = Kit(base, root, "placed", "volume-0.img", "exact.img")
    disk, raw = kit.path("volume-0.img"), kit.path("exact.img")
    volume, first, total = Volume(disk), 32, 4096+80
    partition(disk, 512, first, volume.blocks, total)
    with raw.open("r+b") as f:
        f.truncate(total*PAGE)
    build(kit.path("boot.img"), volume, (total, first, volume.blocks, 3), layout=encode_layout(DISK, OURS))
    kit.held = kit.digests()

    def outside():
        data = disk.read_bytes()
        return sha256(data[:first*PAGE]+data[(first+volume.blocks)*PAGE:]).digest()

    before, around = facts(raw_volume(kit, disk, first, volume.blocks)), outside()
    with kit.start("only", ("exact.img", FIRST, "virtio"), ("volume-0.img", SECOND_DISK, "NVMe")) as (g, vm):
        kit.booted(g)
        size = disk.stat().st_size >> 20
        ask(g, "question", f"1  virtio {size} MiB  wrong layout", f"2  NVMe {size} MiB  {amount(before[0], 'save')}  ...{SECOND_DISK[-8:]}",
            "Startup could not confirm this disk.", f"2  NVMe {size} MiB, serial ...{SECOND_DISK[-8:]}",
            ", ".join((amount(before[0], "save"), amount(before[1], "file"), amount(before[2], "app"))),
            "It may be an older or different copy.", "Saves change this disk. There is no undo.", ASK)
        answer(g, "online", "yes\n", USED)
        g.submit("save", f"write @{NOTE} chosen", "saved revision 2 (durable)")
        off(g, vm)
    kit.unchanged("volume-0.img")
    assert outside() == around
    assert Volume(raw_volume(kit, disk, first, volume.blocks)).read(NOTE) == b"chosen"


def raw_volume(kit, disk, first, blocks):
    inside = kit.folder/"inside"
    write_image(inside, disk.read_bytes()[first*PAGE:(first+blocks)*PAGE])
    return inside


def namespaces(base, root):
    """Two drives behind one NVMe controller. Only the chosen one may change."""
    kit = Kit(base, root, "namespaces", "volume-0.img", "unrelated.img")
    disk, serial = kit.path("volume-0.img"), FIRST
    size = disk.stat().st_size >> 20
    with kit.start("only", namespaces=("unrelated.img", "volume-0.img")) as (g, vm):
        kit.booted(g)
        ask(g, "question", f"1  NVMe {size} MiB  another installation", row(2, "NVMe", disk, serial), *question(disk, "NVMe", serial, 2))
        answer(g, "online", "yes\n", USED)
        g.submit("save", f"write @{NOTE} chosen", "saved revision 2 (durable)")
        off(g, vm)
    kit.unchanged("volume-0.img")
    assert Volume(disk).read(NOTE) == b"chosen"


def boot_drive(base, root):
    """The startup disk is never a choice, even when it reports the recorded serial."""
    kit = Kit(base, root, "boot-drive")
    recorded = recorded_serial(kit.path("boot.img"))

    def change(args):
        i = args.index("readonly=on,format=raw,if=virtio,file=boot.img")
        args[i] = "readonly=on,format=raw,if=none,id=system,file=boot.img"
        args += ["-device", f"virtio-blk-pci,drive=system,addr=0c.0,bootindex=1,serial={recorded}"]

    with kit.start("only", change=change) as (g, vm):
        kit.booted(g, 0xc9)
        g.submit("none", "storage use", "No disk to choose.", "Check connections and restart.")
        g.submit("temporary", f"write {TEMPORARY} safe", "saved revision 1 (volatile)")
        off(g, vm, lost=True)
    kit.unchanged()


def incomplete(base, root):
    """The record names a volume but no size. No attached disk may supply it."""
    kit = Kit(base, root, "incomplete", "volume-0.img")
    build(kit.path("boot.img"), Volume(kit.path("volume-0.img")), (0,)*4)
    kit.held = kit.digests()
    with kit.start("only", ("volume-0.img", FIRST, "virtio")) as (g, vm):
        kit.booted(g)
        g.submit("refused", "storage use", "This system has no complete disk record.",
                 "It cannot check a disk, so none is used.")
        g.submit("temporary", f"write {TEMPORARY} safe", "saved revision 1 (volatile)")
        assert written(g) == 0
        off(g, vm, lost=True)
    kit.unchanged()


def early(base, root):
    """Keys typed before the question appears never answer it. A slow disk makes the wait long."""
    kit = Kit(base, root, "early", "volume-0.img")
    asked = question(kit.path("volume-0.img"), "virtio", FIRST)
    with kit.start("only", ("volume-0.img", FIRST, "virtio")) as (g, vm):
        kit.booted(g)

        def reads(limit):
            g.execute("block_set_io_throttle", device="disk0", bps=0, bps_rd=0, bps_wr=0, iops=0, iops_rd=limit, iops_wr=0)

        reads(10)
        g.type("storage use\nyes\n")
        g.lines[-1] += "storage use"
        g.lines = (g.lines+asked)[-8:]
        g.verify("question")
        time.sleep(1)
        g.verify("still-asking", timeout=1)
        # Stop the next look at the disk while it is still reading.
        g.key("esc")
        g.lines = (g.lines+[KEPT, PROMPT])[-8:]
        g.verify("escape")
        g.type("storage use\n")
        time.sleep(.2)
        g.key("ctrl", "c")
        g.lines[-1] += "storage use"
        g.lines = (g.lines+["Command cancelled before launch.", PROMPT])[-8:]
        g.verify("interrupted")
        reads(0)
        g.submit("offline", f"read @{NOTE}", *OFFLINE)
        assert written(g) == 0
        ask(g, "fresh", *asked)
        answer(g, "online", "yes\n", USED)
        off(g, vm)


def rivals(base, root):
    """Two terminals ask at once. The second answer finds the volume in use."""
    kit = Kit(base, root, "rivals", "volume-0.img")
    asked = question(kit.path("volume-0.img"), "virtio", FIRST)
    with kit.start("only", ("volume-0.img", FIRST, "virtio")) as (g, vm):
        kit.booted(g)
        ask(g, "question", *asked)
        left, right = g.lines, [BANNER, PROMPT]
        g.key("ctrl", "ret")
        g.verify_pair("second", 1, left, right)
        g.type("storage use\n")
        right = [BANNER, PROMPT+"storage use", *asked]
        g.verify_pair("both", 1, left, right)
        g.type("yes\n")
        right = (right[:-1]+[ASK+"yes", USED, PROMPT])[-8:]
        g.verify_pair("online", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("return", 0, left, right)
        g.type("yes\n")
        left = (left[:-1]+[ASK+"yes", "This volume is already in use.", PROMPT])[-8:]
        g.verify_pair("late", 0, left, right)
        g.type(f"read @{NOTE}\n")
        left = (left[:-1]+[PROMPT+f"read @{NOTE}", "base", PROMPT])[-8:]
        g.verify_pair("read", 0, left, right)
        off(g, vm)


def short(base, root):
    """No memory for the storage service after the answer. The desktop stays and a retry works."""
    kit = Kit(base, root, "short", "volume-0.img")
    asked = question(kit.path("volume-0.img"), "virtio", FIRST)
    k = symbols(kit.folder, "kernel")
    with kit.start("only", ("volume-0.img", FIRST, "virtio"), debugged=True) as (g, vm):
        debug(kit.folder, ["target remote debug"])
        kit.booted(g)

        def number(name):
            return struct.unpack("<Q", memory(g, kit.folder, k["kernel::"+name], 8))[0]

        def hold(change):
            debug(kit.folder, ["target remote debug", f"set *(long long*){k['kernel::held_frames']} += {change}"])

        ask(g, "question", *asked)
        spare = number("free_count")-number("held_frames")
        hold(spare)
        answer(g, "short", "yes\n", "Not enough memory. Close programs, retry.")
        # The launcher had already unlocked the file. Nothing uses it, and the retry must not repeat that.
        assert kit.states() == ["released"] and written(g) == 0
        kit.unchanged()
        hold(-spare)
        g.submit("temporary", f"write {TEMPORARY} safe", "saved revision 1 (volatile)")
        ask(g, "again", *asked)
        answer(g, "online", "yes\n", USED)
        g.submit("read", f"read @{NOTE}", "base")
        off(g, vm)


class Slots:
    """Take every free program slot that is not reserved, as if that many programs were running, and give exactly those back."""
    TASK, STATE, FREE, BUILDING, RESERVATION = 3424, 728, 0, 1, 32

    def __init__(self, g, kit):
        k = symbols(kit.folder, "kernel")
        self.g, self.folder, self.at, self.taken = g, kit.folder, k["kernel::tasks"], []
        raw = memory(g, kit.folder, k["kernel::reservations"], 32*self.RESERVATION)
        self.reserved = {n for n in range(32) if struct.unpack_from("<Q", raw, n*self.RESERVATION)[0]}

    def state(self, slot):
        return struct.unpack("<Q", memory(self.g, self.folder, self.at+slot*self.TASK+self.STATE, 8))[0]

    def put(self, slots, state):
        debug(self.folder, ["target remote debug", *(f"set *(long long*){self.at+n*self.TASK+self.STATE} = {state}" for n in slots)])

    def take(self):
        self.taken = [n for n in range(32) if n not in self.reserved and self.state(n) == self.FREE]
        assert self.taken and self.reserved
        self.put(self.taken, self.BUILDING)

    def give(self):
        assert all(self.state(n) == self.BUILDING for n in self.taken), "something used a slot that was taken"
        self.put(self.taken, self.FREE)


def crowded(base, root):
    """No program slot for the storage service after the answer. The desktop stays, and a retry works once one is free."""
    kit = Kit(base, root, "crowded", "volume-0.img")
    asked = question(kit.path("volume-0.img"), "virtio", FIRST)
    with kit.start("only", ("volume-0.img", FIRST, "virtio"), debugged=True) as (g, vm):
        debug(kit.folder, ["target remote debug"])
        kit.booted(g)
        slots = Slots(g, kit)
        ask(g, "question", *asked)
        slots.take()
        answer(g, "refused", "yes\n", "Not enough memory. Close programs, retry.")
        assert kit.states() == ["released"] and written(g) == 0
        kit.unchanged()
        g.submit("temporary", f"write {TEMPORARY} safe", "saved revision 1 (volatile)")
        slots.give()
        ask(g, "again", *asked)
        answer(g, "online", "yes\n", USED)
        g.submit("read", f"read @{NOTE}", "base")
        off(g, vm)


PENDING = ("This disk will become your permanent disk", "after a successful shutdown or reboot.", "To undo that: storage keep --cancel")


def keeping(drive, path, serial):
    return [f"{drive} {path.stat().st_size >> 20} MiB, serial ...{serial[-8:]}", "No disk is recorded for this system yet.",
            "After a shutdown or reboot this disk opens", "at every start with its own files and apps.", "Nothing is copied, merged or deleted.",
            "To undo before then: storage keep --cancel", "Keep it? yes + Enter or Esc> "]


def kept(base, root):
    """Keep one of two drives behind an NVMe controller with no memory and no program slot left. Only that one is meant."""
    kit = Kit(base, root, "kept", "volume-0.img", "unrelated.img")
    disk = kit.path("volume-0.img")
    size = disk.stat().st_size >> 20
    with kit.start("only", namespaces=("unrelated.img", "volume-0.img"), debugged=True) as (g, vm):
        debug(kit.folder, ["target remote debug"])
        kit.booted(g)
        for drive in kit.locked.values():
            drive.image.recognize({}, FIRST, drive.blocks)
        other, mine = kit.locked.values()
        ask(g, "question", f"1  NVMe {size} MiB  another installation", row(2, "NVMe", disk, FIRST), *question(disk, "NVMe", FIRST, 2))
        answer(g, "online", "yes\n", USED)
        k, slots = symbols(kit.folder, "kernel"), Slots(g, kit)
        free, held = (struct.unpack("<Q", memory(g, kit.folder, k["kernel::"+name], 8))[0] for name in ("free_count", "held_frames"))
        hold = lambda change: debug(kit.folder, ["target remote debug", f"set *(long long*){k['kernel::held_frames']} += {change}"])
        slots.take()
        hold(free-held)
        ask(g, "keep", *keeping("NVMe", disk, FIRST), command="storage keep")
        assert not mine.pending
        answer(g, "pending", "yes\n", *PENDING)
        assert mine.pending and not other.pending
        hold(held-free)
        slots.give()
        g.submit("save", f"write @{NOTE} chosen", "saved revision 2 (durable)")
        off(g, vm)
        # The kernel's own word and QEMU's matching reason. test_keep.py checks what the packaged launcher makes of them.
        assert release.CLEAN.get(kit.stages[-1]) == kit.unlock.finish() == "guest-shutdown"
        assert mine.image.same() and not other.pending
    kit.unchanged("volume-0.img")
    assert Volume(disk).read(NOTE) == b"chosen"


def ports(base, root):
    """Two copies on one SATA controller, and the launcher could unlock either. Only the port in the request tells them apart."""
    for pick in (0, 1):
        kit = Kit(base, root, f"ports-{pick+1}", "volume-0.img", "exact.img")
        disks = [("volume-0.img", FIRST), ("exact.img", SECOND_DISK)]
        file, serial = disks[pick]
        disk = kit.path(file)
        rows = [row(n+1, "AHCI", kit.path(f), known) for n, (f, known) in enumerate(disks)]
        with kit.start("only", ports=dict(zip((0, 4), disks))) as (g, vm):
            kit.booted(g)
            for drive in kit.locked.values():
                drive.image.recognize({}, FIRST, drive.blocks)
            mine, other = (list(kit.locked.values())[n] for n in (pick, 1-pick))
            ask(g, "list", *rows, SAME, PICK)
            asked = question(disk, "AHCI", serial, pick+1)
            answer(g, "question", f"{pick+1}\n", *asked[:-1], reader=asked[-1])
            assert kit.states() == ["protected"]*2
            answer(g, "online", "yes\n", USED)
            assert (mine.state, other.state) == ("released", "protected")
            ask(g, "keep", *keeping("AHCI", disk, serial), command="storage keep")
            answer(g, "pending", "yes\n", *PENDING)
            assert mine.pending and not other.pending
            g.submit("save", f"write @{NOTE} chosen", "saved revision 2 (durable)")
            off(g, vm)
        kit.unchanged(file)
        assert Volume(disk).read(NOTE) == b"chosen"


def failing(base, root):
    """A chosen disk that fails later still holds shutdown back, like any other used storage."""
    kit = Kit(base, root, "failing", "volume-0.img")
    disk = kit.path("volume-0.img")
    failing_from(kit.folder, 0, [1])
    with kit.start("only", ("blkdebug:gone.conf:volume-0.img", FIRST, "virtio")) as (g, vm):
        kit.booted(g)
        ask(g, "question", *question(disk, "virtio", FIRST))
        answer(g, "online", "yes\n", USED)
        g.submit("read", f"read @{NOTE}", "base")
        g.submit("lost", f"write @{NOTE} chosen", *FAILED)
        g.submit("held", "shutdown", "Checking jobs and flushing storage...", "Flush failed. Check storage and retry.")
        assert vm.poll() is None
        g.submit("temporary", f"write {TEMPORARY} safe", "saved revision 1 (volatile)")


def protected(base, root):
    """A VM whose launcher has no way to answer. Zosimos says so and changes nothing."""
    kit = Kit(base, root, "protected", "volume-0.img", boot="boot.img")
    with kit.start("only", ("volume-0.img", FIRST, "virtio"), launcher=None) as (g, vm):
        kit.booted(g)
        ask(g, "question", *question(kit.path("volume-0.img"), "virtio", FIRST))
        answer(g, "refused", "yes\n", *LOCKED)
        g.submit("offline", f"write @{NOTE} risky", *OFFLINE)
        g.submit("temporary", f"write {TEMPORARY} safe", "saved revision 1 (volatile)")
        assert written(g) == 0
        off(g, vm, lost=True)
    kit.unchanged()


class Slow(release.Release):
    """The launcher's own code with a hold before or after its work, or an answer kept back."""
    before = after = staticmethod(lambda: None)
    kept, keep = None, False

    def _release(self, drive):
        self.before()
        result = super()._release(drive)
        self.after()
        return result

    def answer(self, frame):
        self.frames = getattr(self, "frames", [])+[frame]
        if not self.keep:
            return super().answer(frame)
        real, self.line = self.line, Kept()
        try:
            return super().answer(frame)
        finally:
            self.kept, self.line = self.line.data, real


class Kept:
    def settimeout(self, _):
        pass

    def sendall(self, data):
        self.data = data


def silent(base, root):
    """The launcher unlocks the disk but its answer is late. It must not count for that question or the next."""
    kit = Kit(base, root, "silent", "volume-0.img")
    disk = kit.path("volume-0.img")
    asked = question(disk, "virtio", FIRST)
    with kit.start("only", ("volume-0.img", FIRST, "virtio"), launcher=Slow) as (g, vm):
        kit.booted(g)
        left, right = [BANNER, PROMPT], [BANNER, PROMPT]
        g.key("ctrl", "ret")
        g.verify_pair("second", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("first", 0, left, right)
        kit.unlock.keep = True
        g.type("storage use\n")
        left = [BANNER, PROMPT+"storage use", *asked]
        g.verify_pair("question", 0, left, right)
        g.type("yes\n")
        g.key("ctrl", "bracket_right")
        left = (left[:-1]+[ASK+"yes", ""])[-8:]
        g.verify_pair("switched", 1, left, right, timeout=3)
        # The other terminal keeps working while this one waits.
        for command, *out in ((f"write {TEMPORARY} safe", "saved revision 1 (volatile)"), (f"read @{NOTE}", *OFFLINE)):
            g.type(command+"\n")
            right = (right[:-1]+[PROMPT+command, *out, PROMPT])[-8:]
        g.verify_pair("waiting", 1, left, right, timeout=4)
        left = (left[:-1]+[*UNSURE, PROMPT])[-8:]
        g.verify_pair("unanswered", 1, left, right)
        assert kit.states() == ["released"] and digest(disk) == kit.held["volume-0.img"] and written(g) == 0
        # The old answer arrives now, just before a question whose own answer is also kept back.
        kit.unlock.line.sendall(kit.unlock.kept)
        g.key("ctrl", "bracket_right")
        g.verify_pair("back", 0, left, right)
        for step, kept, out in (("late", True, UNSURE), ("answered", False, (USED,))):
            kit.unlock.keep = kept
            g.type("storage use\n")
            left = (left[:-1]+[PROMPT+"storage use", *asked])[-8:]
            g.verify_pair(step+"-question", 0, left, right)
            if kept:
                kit.unlock.line.sendall(kit.unlock.kept)
            g.type("yes\n")
            left = (left[:-1]+[ASK+"yes", *out, PROMPT])[-8:]
            g.verify_pair(step, 0, left, right, timeout=15)
        assert len(kit.unlock.frames) == len(set(kit.unlock.frames)) == 3
        g.type(f"write @{NOTE} chosen\n")
        left = (left[:-1]+[PROMPT+f"write @{NOTE} chosen", "saved revision 2 (durable)", PROMPT])[-8:]
        g.verify_pair("saved", 0, left, right)
        off(g, vm)
    kit.unchanged("volume-0.img")
    assert Volume(disk).read(NOTE) == b"chosen"


def raced(base, root):
    """The file changes at the two worst moments: before the launcher looks, and right after it unlocked the file."""
    kit = Kit(base, root, "raced", "volume-0.img")
    disk = kit.path("volume-0.img")
    for step, out, state in (("before", MOVED, "protected"), ("after", ("The disk changed. It was not used.", "Look again with storage use."), "released")):
        with kit.start(step, ("volume-0.img", FIRST, "virtio"), launcher=Slow) as (g, vm):
            kit.booted(g)
            ask(g, "question", *question(disk, "virtio", FIRST))
            setattr(kit.unlock, step, lambda: append(Volume(disk), "projects/"+step, b"late"))
            answer(g, "refused", "yes\n", *out)
            after = digest(disk)
            assert kit.states() == [state] and written(g) == 0
            g.submit("offline", f"write @{NOTE} risky", *OFFLINE)
            g.submit("temporary", f"write {TEMPORARY} safe", "saved revision 1 (volatile)")
            off(g, vm, lost=True)
        assert digest(disk) == after
    volume = Volume(disk)
    assert volume.read(NOTE) == b"base" and volume.read("projects/before") == volume.read("projects/after") == b"late"


def left(base, root):
    """The person interrupts the command while the launcher is working. Nothing comes online by itself."""
    kit = Kit(base, root, "left", "volume-0.img")
    disk = kit.path("volume-0.img")
    with kit.start("only", ("volume-0.img", FIRST, "virtio"), launcher=Slow) as (g, vm):
        kit.booted(g)
        ask(g, "question", *question(disk, "virtio", FIRST))
        kit.unlock.after = lambda: time.sleep(2)
        g.type("yes\n")
        time.sleep(.5)
        g.key("ctrl", "c")
        g.lines = (g.lines[:-1]+[ASK+"yes", "Command cancelled before launch.", PROMPT])[-8:]
        g.verify("interrupted")
        time.sleep(2)
        g.submit("offline", f"read @{NOTE}", *OFFLINE)
        assert kit.states() == ["released"] and digest(disk) == kit.held["volume-0.img"] and written(g) == 0
        off(g, vm)
    kit.unchanged()


def build(path, volume, region, *, layout=None):
    make_image(path, GRID_APPS, binaries=BUILD/"mvp-paired", paired=True, mounts=encode_mounts(
        [volume.identity, 0, 0], [volume.identity]*5, [region, (0,)*4, (0,)*4], [encode_drive(recorded_serial(path))],
        *([[layout]] if layout else [])))


CASES = dict(selected=selected, cancelled=cancelled, twins=lambda *a: twins(*a, "forward"),
             reversed=lambda *a: twins(*a, "reversed"), same=lambda *a: twins(*a, "same-serial"), changed=changed,
             unsuitable=unsuitable, placed=placed, namespaces=namespaces, incomplete=incomplete, **{"boot-drive": boot_drive}, early=early, rivals=rivals, short=short,
             crowded=crowded, kept=kept, ports=ports,
             failing=failing, protected=protected, silent=silent, raced=raced, left=left)


def main(names):
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        root = Path(tmp).resolve()
        base = root/"base"
        base.mkdir()
        prepare(base)
        original = base/"volume-0.img"
        copy_image(original, base/"exact.img")
        create(base/"unrelated.img")
        append(Volume(base/"unrelated.img"), "projects/note", b"not yours")
        with (base/"blank.img").open("wb") as f:
            f.truncate(original.stat().st_size)
        copy_image(base/"boot.img", base/"choice.img")
        volume = Volume(original)
        build(base/"choice.img", volume, (volume.blocks, 0, volume.blocks, 3))
        for name in names or CASES:
            CASES[name](base, root)
            print("PASS choice", name, flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the choice tests with Python assertions enabled")
    main(sys.argv[1:])
