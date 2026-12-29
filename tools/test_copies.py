"""Attach copies, backups and unrelated disks beside the recorded drive on the ordinary kit.

Only the drive's own serial tells the original from an exact copy. Position,
volume ID, revision and age must not matter, and no other disk may change.
"""
from hashlib import sha256
import json
from pathlib import Path
import struct
import sys
import tempfile
import zipfile

from fixture_io import copy_image, restore_image, write_image
from bundle import BUILD, make_image
from desk import CHECKING, Desk
from mvp import ARCHIVE
from mvp_vm import FUNCTIONAL, select_profile
from provision import filled
from regression_timeline import phase as report_phase
from storage import GRID_APPS, encode_drive, encode_layout, encode_mounts
from test import recorded_serial
from test_compute import NOTE, STOPPED, check_saved, open_pair, prepare, save_beside_worker, settle, stored
from test_drives import DISK, OURS, partition
from test_grid import PROMPT
from test_hardware_move import A, profile
from test_offline import machine
from test_offline_functional import install
from volume import MAGIC, PAGE, SECOND, Volume, append, create, digest as volume_digest

OFFLINE = ("provider unavailable", "Check available volumes with storage.")
READY, REFUSED, ABSENT, SHARED, OTHER = None, 0, 0xc9, 0xca, 0xcf


def attach(args, name, file, address, serial="", model="virtio-blk-pci,disable-legacy=on", bus=""):
    args += ["-drive", f"if=none,format=raw,id={name},file={file}", "-device",
             f"{model},drive={name}"+(f",serial={serial}" if serial else "")+f"{bus},addr={address}.0"]


def without_data(args):
    i = args.index("if=none,format=raw,id=data0,file=volume-0.img")
    del args[i-1:i+3]


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def journey(g, vm, before, folder, placed=None):
    """Edit and save beside a running application, stop it, then shut down."""
    g.verify("boot")
    left, running, done = open_pair(g)
    g.key("ctrl", "bracket_right")
    settle(g, "return", 0, left, running, done)
    left = save_beside_worker(g, left, running, done)
    g.key("ctrl", "bracket_right")
    settle(g, "refocus", 1, left, running, done)
    g.key("ctrl", "c")
    settle(g, "cancel", 1, left, running[:-1]+[STOPPED, PROMPT], done)
    g.type("shutdown\n")
    assert vm.wait(timeout=20) == 0
    disk = folder/"volume-0.img"
    if placed:
        disk = folder/"inside.img"
        write_image(disk, placed.unwrap(folder/"volume-0.img"))
    check_saved(before, stored(disk))


def remove_application(base, before):
    """Let an ordinary session change the copy, as someone working from it would."""
    folder = base.parent/"copy"
    folder.mkdir()
    copy_image(base/"boot.img", folder/"boot.img")
    copy_image(base/"newer.img", folder/"volume-0.img")
    with machine(folder, "copies-diverge", profile(A)) as (g, vm):
        g.submit("remove", "apps --remove compute", "App removed. Documents kept.")
        g.submit("later", f"write @{NOTE} newer", "saved revision 2 (durable)")
        g.type("shutdown\n")
        assert vm.wait(timeout=20) == 0
    restore_image(folder/"volume-0.img", base/"newer.img")
    newer = stored(base/"newer.img")
    assert newer["volume"] == before["volume"] and newer["generation"] > before["generation"]
    assert len(newer["registrations"]) < len(before["registrations"])


def older_record(folder):
    """The boot record as it was before it named a drive."""
    volume = Volume(folder/"volume-0.img")
    old = struct.pack("<21Q", 2, volume.identity, 0, 0, *[volume.identity]*5, volume.blocks, 0, volume.blocks, 3, *[0]*8)
    make_image(folder/"boot.img", GRID_APPS, binaries=BUILD/"mvp-paired", paired=True, mounts=old)


def older_record_case():
    """Only change the boot record, then restore it on the same installed disk."""
    report_phase("copies older-record")
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        folder = Path(tmp).resolve()
        before, _, supported = install(folder, name="copies-record-setup")
        boot, disk = folder/"boot.img", folder/"volume-0.img"
        serial, original = recorded_serial(boot), digest(disk)
        # A missing drive and a missing binding should both point to storage.
        for name, outcome in (("record-absent-drive", ABSENT), ("older-record", OTHER)):
            args, stages = profile(A), []
            without_data(args)
            if outcome == OTHER:
                saved = boot.rename(folder/"supported.img")
                older_record(folder)
                attach(args, "original", disk.name, "05", serial)
            held = digest(boot)
            with machine(folder, "copies-"+name, args, wait=False, stages=stages) as (g, vm):
                g.verify("boot")
                g.submit("read", f"read @{NOTE}", *OFFLINE)
                g.submit("write", f"write @{NOTE} risky", *OFFLINE)
                desk = Desk(g)
                desk.put("greet", "App storage unavailable. Check storage.")
                desk.put("ps", "No running commands.")
                desk.second()
                desk.put("write @temporary/note safe", "saved revision 1 (volatile)")
                desk.turn()
                desk.put("read @temporary/note", "safe")
                desk.put("greet", "App storage unavailable. Check storage.")
                desk.put("ps", "No running commands.")
                assert stages == [0xb0, 0xb3, 0xb6, outcome, 0xba, 0xbd], [hex(s) for s in stages]
                desk.asks("shutdown")
                desk.ends(vm.wait)
            assert digest(boot) == held and digest(disk) == original
            print(name, "storage unavailable twice, no jobs, sibling work intact, disk", original, flush=True)
        saved.replace(boot)
        with machine(folder, "copies-record-restored", profile(A)) as (g, vm):
            g.submit("launch", "greet", "Hello from a local application!")
            g.submit("note", f"read @{NOTE}", "base")
            g.submit("idle", "ps", "No running commands.")
            g.type("shutdown\n")
            assert vm.wait(timeout=20) == 0
        assert digest(boot) == supported.hex() and digest(disk) == original
        assert stored(disk) == before
    print("PASS copies older-record", flush=True)


def later_format(folder):
    """Every root names a format this provider does not know. Their checks still pass."""
    disk = folder/"volume-0.img"
    raw = bytearray(disk.read_bytes())
    for at in (block*PAGE for slot in (0, 1) for block in (slot, slot+SECOND)):
        assert raw[at:at+8] == struct.pack("<Q", MAGIC)
        struct.pack_into("<Q", raw, at, MAGIC+(1 << 56))
        struct.pack_into("<Q", raw, at+PAGE-8, volume_digest(raw[at:at+PAGE-8]))
    write_image(disk, raw)


def case(base, before, name, outcome, change, others, placed=None, *, alter=None, then=None):
    report_phase("copies "+name)
    folder = base.parent/name
    folder.mkdir()
    for file in ("boot.img", "volume-0.img", *others):
        copy_image(base/file, folder/file)
    if placed:
        placed.wrap(folder)
    serial = recorded_serial(folder/"boot.img")
    if alter:
        alter(folder)
    held = {file: digest(folder/file) for file in ("boot.img", "volume-0.img", *others)}
    args, stages = profile(A), []
    change(args, serial)
    with machine(folder, "copies-"+name, args, wait=False, stages=stages) as (g, vm):
        if outcome is READY:
            journey(g, vm, before, folder, placed)
            assert stages == [0xb0, 0xb3, 0xb6, 0xba, 0xbd, 0xd3], [hex(s) for s in stages]
            del held["volume-0.img"]
        elif outcome is REFUSED:
            g.verify("boot")
            # The drive is right, so startup goes on. The provider will not open the contents.
            assert stages == [0xb0, 0xb3, 0xb6, 0xba, 0xbd], [hex(s) for s in stages]
            g.submit("read", f"read @{NOTE}", *OFFLINE)
            g.submit("write", f"write @{NOTE} risky", *OFFLINE)
            g.submit("temporary", "write @temporary/note safe", "saved revision 1 (volatile)")
            # That provider ran, so only a working one can end its duty.
            g.submit("power", "shutdown", CHECKING, "Storage unavailable. Check and retry.")
            g.submit("again", "read @temporary/note", "safe")
        else:
            g.verify("boot")
            g.submit("read", f"read @{NOTE}", *OFFLINE)
            g.submit("write", f"write @{NOTE} risky", *OFFLINE)
            g.submit("temporary", "write @temporary/note safe", "saved revision 1 (volatile)")
            g.submit("again", "read @temporary/note", "safe")
            assert stages == [0xb0, 0xb3, 0xb6, outcome, 0xba, 0xbd], [hex(s) for s in stages]
            desk = Desk(g)
            desk.asks("shutdown")
            desk.ends(vm.wait)
    if then:
        # Move the drives again. The same one must still be in use, with the earlier save.
        args = profile(A)
        then(args, serial)
        with machine(folder, "copies-again-"+name, args) as (g, vm):
            g.submit("read", f"read @{NOTE}", "my base")
            g.submit("later", "write @documents/later kept", "saved revision 1 (durable)")
            g.type("shutdown\n")
            assert vm.wait(timeout=20) == 0
        assert Volume(folder/"volume-0.img").read("documents/later") == b"kept"
    assert {file: digest(folder/file) for file in held} == held
    print("PASS copies", name, flush=True)


class Partition:
    """The volume in the middle one of three partitions, with the boot record to match."""

    def __init__(self, blocks):
        self.first, self.size, self.total = 32, blocks, blocks+80

    def wrap(self, folder):
        disk, volume = folder/"volume-0.img", Volume(folder/"volume-0.img")
        serial = recorded_serial(folder/"boot.img")
        partition(disk, 512, self.first, self.size, self.total)
        make_image(folder/"boot.img", GRID_APPS, binaries=BUILD/"mvp-paired", paired=True, mounts=encode_mounts(
            [volume.identity, 0, 0], [volume.identity]*5, [(self.total, self.first, self.size, 3), (0,)*4, (0,)*4],
            [encode_drive(serial)], [encode_layout(DISK, OURS)]))
        self.outside = self.split(disk)[1]

    def split(self, disk):
        raw = disk.read_bytes()
        at, end = self.first*PAGE, (self.first+self.size)*PAGE
        return raw[at:end], sha256(raw[:at]+raw[end:]).digest()

    def unwrap(self, disk):
        body, outside = self.split(disk)
        assert outside == self.outside, "a save changed the partition table or a neighbor"
        return body


def main():
    select_profile(FUNCTIONAL)
    if sys.argv[1:] == ["--older-record"]:
        return older_record_case()
    if sys.argv[1:]:
        raise SystemExit("Usage: test_copies.py [--older-record]")
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        base = Path(tmp).resolve()/"base"
        base.mkdir()
        before, _, _ = prepare(base)
        original = base/"volume-0.img"
        # An exact copy, a copy that moved on without the application, a backup
        # from before it was installed and someone else's disk.
        copy_image(original, base/"exact.img")
        copy_image(original, base/"newer.img")
        remove_application(base, before)
        with zipfile.ZipFile(ARCHIVE) as kit:
            # As it was right after this installation was set up.
            place, own = json.loads(kit.read("mounts.json"))["kit"], json.loads((base/"mounts.json").read_text())["disks"][0]
            write_image(base/"older.img", filled(kit.read("volume-0.img"), place["disk"], (place["id"], place["serial"]), (own["id"], own["serial"])))
        assert Volume(base/"older.img").identity == before["volume"]
        assert Volume(base/"older.img").generation < before["generation"]
        create(base/"unrelated.img")
        append(Volume(base/"unrelated.img"), "projects/note", b"not yours")

        def moved(args, _):
            # The newer copy takes the original's place. The original moves behind it.
            i = args.index("virtio-blk-pci,disable-legacy=on,drive=data0,addr=05.0")
            args[i] = args[i].replace("addr=05.0", "addr=0c.0")
            attach(args, "newer", "newer.img", "05", "COPY-1")

        def returned(args, _):
            attach(args, "newer", "newer.img", "0c", "COPY-1")

        def boot_drive(args, serial):
            # The startup disk claims to be the recorded one.
            i = args.index("readonly=on,format=raw,if=virtio,file=boot.img")
            args[i] = "readonly=on,format=raw,if=none,id=system,file=boot.img"
            args += ["-device", f"virtio-blk-pci,drive=system,addr=0c.0,bootindex=1,serial={serial}"]

        def boot_alone(args, serial):
            without_data(args)
            boot_drive(args, serial)

        def mixed(args, _):
            attach(args, "exact", "exact.img", "02", "COPY-2", "nvme")
            attach(args, "older", "older.img", "0b")  # reports no serial at all

        def sibling(args, serial):
            # Two namespaces on one controller. The launcher's serial names the first.
            without_data(args)
            args += ["-device", f"nvme,id=n,serial={serial},addr=05.0"]
            for number, file in ((1, "volume-0.img"), (2, "newer.img")):
                args += ["-drive", f"if=none,format=raw,id=ns{number},file={file}", "-device", f"nvme-ns,bus=n,drive=ns{number},nsid={number}"]

        def lone(file, serial):
            def change(args, _):
                without_data(args)
                attach(args, "only", file, "05", serial)
            return change

        def twin(args, serial):
            attach(args, "exact", "exact.img", "0b", serial, "nvme")

        def crowd(args, _):
            for n, file in enumerate(("exact.img", "newer.img", "unrelated.img")):
                attach(args, f"extra{n}", file, f"{0xb+n:02x}", f"COPY-{n}")

        def hidden(args, serial):
            # This kit cannot examine a disk behind a bridge, so it cannot rule it out.
            args += ["-device", "pcie-root-port,id=p1,chassis=1,slot=3,addr=03.0"]
            attach(args, "exact", "exact.img", "00", serial, bus=",bus=p1")

        for name, outcome, change, others in (
                ("mixed-disks", READY, mixed, ("exact.img", "older.img")),
                ("sibling-namespace", READY, sibling, ("newer.img",)),
                ("lone-copy", OTHER, lone("exact.img", "COPY-1"), ("exact.img",)),
                ("lone-blank", OTHER, lone("exact.img", ""), ("exact.img",)),
                ("unrelated", OTHER, lone("unrelated.img", "COPY-1"), ("unrelated.img",)),
                ("boot-drive", READY, boot_drive, ()),
                ("boot-drive-alone", ABSENT, boot_alone, ()),
                ("missing", ABSENT, lambda args, _: without_data(args), ()),
                ("same-identity", SHARED, twin, ("exact.img",)),
                ("too-many", SHARED, crowd, ("exact.img", "newer.img", "unrelated.img")),
                ("unreachable", SHARED, hidden, ("exact.img",))):
            case(base, before, name, outcome, change, others)
        case(base, before, "newer-copy-in-place", READY, moved, ("newer.img",), then=returned)
        older_record_case()
        case(base, before, "later-format", REFUSED, lambda args, _: None, (), alter=later_format)
        case(base, before, "partitioned", READY, lambda args, _: None, (), Partition(Volume(original).blocks))


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the copy tests with Python assertions enabled")
    main()
