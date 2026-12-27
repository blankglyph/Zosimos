"""Find the recorded drive, child and partition over each transport. Leave every other byte alone.

Serial diagnostic guests with disposable media. sfdisk writes the partition
tables, so the guest never checks a table that its own code produced.
"""
from hashlib import sha256
from pathlib import Path
import subprocess
import tempfile
from uuid import UUID

from bundle import BUILD, make_image
from fixture_io import copy_image, write_image
from storage import APPS, encode_drive, encode_layout, encode_mounts, provision
from test import boot
from test_display import configure_q35
from volume import PAGE, Volume, append, create

OFFLINE = "provider unavailable\r\nCheck available volumes with storage.\r\n"
SATA_MODEL, NVME_MODEL = "QEMU HARDDISK", "QEMU NVMe Ctrl"
DISK, OURS = UUID("6b1f0a52-9c1d-4e57-8a63-2f0d5c7e9b14"), UUID("0d9a7c3e-51f2-4b86-a7de-93c4186f2b05")
LINUX = "0FC63DAF-8483-4772-8E79-3D69D8477DE4"


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def drive(name, file):
    return ["-drive", f"if=none,format=raw,id={name},file={file}"]


def virtio(file, serial="", *, address="05.0", drive_id="d"):
    device = f"virtio-blk-pci,disable-legacy=on,drive={drive_id},addr={address}"
    return [*drive(drive_id, file), "-device", device+(f",serial={serial}" if serial else "")]


def sata(ports, options=""):
    """One controller. Each port holds (file, serial) or "cd"."""
    args = ["-device", "ich9-ahci,id=sata,addr=05.0"]
    for port, item in ports.items():
        if item == "cd":
            args += ["-device", f"ide-cd,bus=sata.{port}"]
            continue
        file, serial = item
        args += [*drive(f"d{port}", file), "-device", f"ide-hd,drive=d{port},bus=sata.{port}{options}"+(f",serial={serial}" if serial else "")]
    return args


def nvme(serial, namespaces, options="", *, address="05.0", controller="n", prefix="d"):
    """One controller. Each namespace holds (file, eui64)."""
    args = ["-device", f"nvme,id={controller},serial={serial},addr={address}"]
    for number, (file, unique) in namespaces.items():
        drive_id = f"{prefix}{number}"
        args += [*drive(drive_id, file), "-device",
                 f"nvme-ns,drive={drive_id},bus={controller},nsid={number}"+(f",eui64={unique:#x}" if unique else "")+options]
    return args


class Fixture:
    def __init__(self, base, name):
        self.folder = base/name
        self.folder.mkdir()
        state = provision(self.folder, ["virtio"])
        self.image, self.disk = self.folder/"boot.img", self.folder/"volume-0.img"
        self.volume = append(Volume(self.disk), "documents/base", b"original")
        self.serial = state["disks"][0]["serial"]
        self.saves = 0

    def record(self, record=None, region=None, layout=None):
        v = self.volume
        make_image(self.image, APPS, mounts=encode_mounts(
            [v.identity, 0, 0], [v.identity]*5, [region or (v.blocks, 0, v.blocks, 3), (0,)*4, (0,)*4],
            [encode_drive(self.serial) if record is None else record], [layout or encode_layout()]))

    def neighbor(self, name, *, copy=False):
        """Another disk of the same size. A copy also shares every stored identity."""
        path = self.folder/name
        if copy:
            copy_image(self.disk, path)
            append(Volume(path), "documents/copy", b"newer work in the copy")
        else:
            create(path)
        return path

    def run(self, name, args, *, used, medium=None):
        """Save through the recorded drive, or stay offline beside temporary work."""
        medium = medium or self.disk
        media = [Path(a.split("file=", 1)[1].split(",")[0]) for a in args if "file=" in a]
        held = {path: digest(path) for path in media if not used or path != medium}
        with boot("drives-"+name, self.image, args) as s:
            s.prompt()
            if used:
                self.saves += 1
                s.command("read @documents/base", "original\r\n")
                s.command(f"write @documents/note {name}", f"saved revision {self.saves} (durable)\r\n")
                s.command("read @documents/note", name+"\r\n")
            else:
                for command in ("read @documents/base", "write @documents/note risky"):
                    s.command(command, OFFLINE)
            s.command("write @temporary/t safe", "saved revision 1 (volatile)\r\n")
            s.command("read @temporary/t", "safe\r\n")
        for path, before in held.items():
            assert digest(path) == before, f"{name} changed {path.name}"

    def saved(self, body=None):
        path = self.disk
        if body is not None:
            path = self.folder/"inside.img"
            write_image(path, body)
        v = Volume(path)
        v.verify()
        return v.read("documents/note")


def identity(base):
    """The recorded drive answers with its own serial, whichever protocol carries it."""
    for kind, attach, physical in (("virtio", lambda f, s: virtio(f, s), ("virtio", "")),
                                   ("sata", lambda f, s: sata({0: (f, s)}), ("ata", SATA_MODEL)),
                                   ("nvme", lambda f, s: nvme(s, {1: (f, 0)}), ("nvme", NVME_MODEL))):
        f = Fixture(base, "identity-"+kind)
        for name, record, serial, used in (
                ("recorded", encode_drive("DRIVE-A"), "DRIVE-A", True),
                ("other", encode_drive("DRIVE-A"), "DRIVE-B", False),
                ("shortened", encode_drive("DRIVE-A"), "DRIVE", False),
                ("blank", encode_drive("DRIVE-A"), "", False),
                ("unrecorded", bytes(88), "DRIVE-A", False),
                ("physical", encode_drive("DRIVE-A", physical[0], physical[1]), "DRIVE-A", True),
                ("other-protocol", encode_drive("DRIVE-A", "ata" if kind != "sata" else "virtio", physical[1]), "DRIVE-A", False),
                ("other-model", encode_drive("DRIVE-A", physical[0], "ANOTHER MODEL"), "DRIVE-A", False)):
            if kind == "nvme" and name == "blank":
                continue  # The emulated controller requires a serial.
            f.record(record)
            f.run(f"{kind}-{name}", attach(f.disk, serial), used=used)


def durability(base):
    """A drive that cannot promise a flush, or cannot be written, is never treated as storage for saves."""
    f = Fixture(base, "durability")
    f.record(encode_drive("DRIVE-A"))
    args = virtio(f.disk, "DRIVE-A")
    f.run("no-flush", [*args[:-1], args[-1]+",write-cache=off,x-enable-wce-if-config-wce=off,config-wce=off"], used=False)
    f.run("write-protected", [args[0], args[1]+",readonly=on", *args[2:]], used=False)
    f.run("flush-returned", args, used=True)


def ports(base):
    f = Fixture(base, "ports")
    f.record(encode_drive("DRIVE-A", "ata", SATA_MODEL))
    other, copy = f.neighbor("other.img"), f.neighbor("copy.img", copy=True)
    f.run("port-3", sata({0: (other, "DRIVE-B"), 1: "cd", 3: (f.disk, "DRIVE-A"), 4: (copy, "DRIVE-C")}), used=True)
    f.run("port-moved", sata({0: (copy, "DRIVE-C"), 5: (f.disk, "DRIVE-A")}), used=True)
    f.run("port-missing", sata({0: (copy, "DRIVE-C"), 2: (other, "DRIVE-B")}), used=False)
    f.run("port-shared", sata({1: (f.disk, "DRIVE-A"), 4: (copy, "DRIVE-A")}), used=False)
    f.run("port-returned", sata({0: (f.disk, "DRIVE-A")}), used=True)
    assert f.saved() == b"port-returned"


def namespaces(base):
    f = Fixture(base, "namespaces")
    unique = 0x5254001122334455
    f.record(encode_drive("CONTROLLER", "nvme", NVME_MODEL, child=3, unique=unique.to_bytes(8, "big")))
    other, copy = f.neighbor("other.img"), f.neighbor("copy.img", copy=True)
    f.run("namespace-3", nvme("CONTROLLER", {1: (other, 1), 2: (copy, 2), 3: (f.disk, unique)}), used=True)
    # The same number and size on the same controller, holding a different namespace.
    f.run("namespace-recreated", nvme("CONTROLLER", {1: (f.disk, unique), 3: (copy, 9)}), used=False)
    f.run("namespace-inactive", nvme("CONTROLLER", {1: (copy, unique), 4: (f.disk, 4)}), used=False)
    f.run("namespace-beyond", nvme("CONTROLLER", {1: (f.disk, unique)}), used=False)
    f.run("namespace-returned", nvme("CONTROLLER", {3: (f.disk, unique)}), used=True)
    assert f.saved() == b"namespace-returned"


def failing(folder, file, event):
    """A drive that works until this kind of access, then refuses it for good."""
    config = folder/"fail.conf"
    config.write_text(f'[inject-error]\nevent = "{event}"\nerrno = "5"\nonce = "off"\nimmediately = "on"\n')
    return f"blkdebug:{config}:{file}"


def siblings(base):
    """Two recorded drives behind one SATA controller, each with its own volume."""
    f = Fixture(base, "siblings")
    second = f.folder/"volume-1.img"
    create(second)
    beside = append(Volume(second), "projects/base", b"beside")
    v = f.volume
    whole = lambda v: (v.blocks, 0, v.blocks, 3)
    make_image(f.image, APPS, mounts=encode_mounts(
        [v.identity, beside.identity, 0], [v.identity, v.identity, beside.identity, v.identity, v.identity],
        [whole(v), whole(beside), (0,)*4], [encode_drive("DRIVE-A"), encode_drive("DRIVE-B", "ata", SATA_MODEL)]))
    a, b = (f.disk, "DRIVE-A"), (second, "DRIVE-B")
    other, copy = f.neighbor("other.img"), f.folder/"copy.img"
    copy_image(second, copy)
    append(Volume(copy), "projects/copy", b"newer work in the copy")

    def run(name, ports, *, paired=True, fails=False):
        media = [Path(item[0]) for item in ports.values() if item != "cd" and "blkdebug" not in str(item[0])]
        used = {f.disk, second} if paired else {f.disk}
        held = {path: digest(path) for path in media if path not in used}
        with boot("drives-"+name, f.image, sata(ports)) as s:
            s.prompt()
            s.command("read @documents/base", "original\r\n")
            s.command("read @projects/base", "beside\r\n" if paired else OFFLINE)
            if fails:
                s.command("write @projects/lost risky", "storage I/O error\r\nCheck the volume before retrying.\r\n")
                s.command("read @projects/base", OFFLINE)
            else:
                s.command(f"write @projects/{name} second", "saved revision 1 (durable)\r\n" if paired else OFFLINE)
            # The first drive keeps working, whatever happened to the second.
            s.command(f"write @documents/{name} first", "saved revision 1 (durable)\r\n")
            s.command(f"read @documents/{name}", "first\r\n")
        for path, before in held.items():
            assert digest(path) == before, f"{name} changed {path.name}"
        for path, key, text in ((f.disk, "documents", b"first"), *([(second, "projects", b"second")] if paired and not fails else [])):
            after = Volume(path)
            after.verify()
            assert after.read(f"{key}/{name}") == text

    run("siblings", {0: (other, "OTHER"), 1: a, 2: "cd", 4: b})
    run("siblings-moved", {0: b, 3: (copy, "COPY"), 5: a})
    run("siblings-missing", {1: a, 3: (copy, "COPY")}, paired=False)
    run("siblings-repeated", {1: a, 3: (copy, "DRIVE-B"), 4: b}, paired=False)
    before = digest(second)
    run("siblings-fail", {1: a, 4: (failing(f.folder, second, "write_aio"), "DRIVE-B")}, fails=True)
    assert digest(second) == before
    run("siblings-returned", {1: a, 4: b})


def partition(path, sector, first, size, total, *, start=None, name=OURS):
    """Lay out neighbor, ours and neighbor in whole 4 KiB blocks. Fill everything outside our range."""
    unit = PAGE//sector
    begin = first if start is None else start
    body = path.read_bytes()[:size*PAGE] if start is None else None
    if body is not None:
        write_image(path, b"\x53"*(first*PAGE) + body + b"\x97"*((total-first-size)*PAGE))
    script = [f"label: gpt\nlabel-id: {DISK}\nfirst-lba: {6*unit}",
              f"start={8*unit}, size={8*unit}, type={LINUX}",
              f"start={begin*unit}, size={size*unit}, type={LINUX}, uuid={name}",
              f"start={(begin+size)*unit}, size={16*unit}, type={LINUX}"]
    subprocess.run(["sfdisk", "--quiet", "--no-reread", "--no-tell-kernel", "--wipe", "never", "--sector-size", str(sector), path],
                   input="\n".join(script)+"\n", text=True, check=True, stdout=subprocess.DEVNULL)


def partitions(base):
    for label, sector, attach in (
            ("virtio", 512, lambda f: virtio(f, "DRIVE-A")),
            ("sata", 512, lambda f: sata({2: (f, "DRIVE-A")}, ",physical_block_size=4096")),
            ("nvme-4k", 4096, lambda f: nvme("DRIVE-A", {1: (f, 0)}, ",logical_block_size=4096,physical_block_size=4096"))):
        f = Fixture(base, "partitions-"+label)
        size, first = f.volume.blocks, 32
        total = first+size+48
        medium = f.folder/"medium.img"
        copy_image(f.disk, medium)
        partition(medium, sector, first, size, total)
        region, layout = (total, first, size, 3), encode_layout(DISK, OURS)
        edge = first*PAGE, (first+size)*PAGE
        outside = lambda: sha256(medium.read_bytes()[:edge[0]]+medium.read_bytes()[edge[1]:]).hexdigest()
        kept = outside()
        f.record(encode_drive("DRIVE-A"), region, layout)
        f.run(f"partition-{label}", attach(medium), used=True, medium=medium)
        assert outside() == kept, "a save changed the table or a neighbor"
        assert f.saved(medium.read_bytes()[edge[0]:edge[1]]) == f"partition-{label}".encode()
        good = medium.read_bytes()

        def refuse(name):
            f.run(f"partition-{label}-{name}", attach(medium), used=False, medium=medium)
            write_image(medium, good)

        # Firmware repairs a damaged copy before any OS runs. Host tests cover
        # damage. Here both copies are whole and firmware leaves them alone.
        partition(medium, sector, first, size, total, start=first+1)
        backup = medium.read_bytes()[-5*PAGE:]
        refuse("moved")
        write_image(medium, good[:-5*PAGE]+backup)
        refuse("copies-disagree")
        write_image(medium, good[:466]+b"\x83"+good[467:])
        refuse("hybrid")
        partition(medium, sector, first, size, total, start=first, name=UUID(int=7))
        refuse("replaced")
        f.record(encode_drive("DRIVE-A"), region)
        refuse("recorded-as-raw")


def main():
    configure_q35()
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        base = Path(tmp).resolve()
        for scenario in (identity, durability, ports, siblings, namespaces, partitions):
            scenario(base)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the drive tests with Python assertions enabled")
    main()
