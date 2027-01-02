"""Keep several volumes on one controller apart on the ordinary kit.

Each volume has its own drive, namespace or partition behind a controller that
one driver owns. A save, an application and a second volume run together. A
missing, repeated or failing drive must leave the others usable and unchanged.
"""
from hashlib import sha256
import json
from pathlib import Path
import signal
import struct
import subprocess
import sys
import tempfile
from uuid import UUID

from fixture_io import copy_image, restore_image, write_image
from bundle import BUILD, make_image
from desk import Desk
from mvp import PAIRED_BUILD
from mvp_vm import FUNCTIONAL, select_profile
from regression_timeline import phase as report_phase
import pairing
from storage import BULK, GRID_APPS, WORK, encode_drive, encode_layout, encode_mounts
from test import recorded_serial
from test_boot import memory, tasks
from test_compute import NOTE, STOPPED, check_saved, open_pair, prepare, save_beside_worker, settle, stored
from test_copies import OFFLINE, digest, without_data
from test_drives import DISK, LINUX, NVME_MODEL, failing, nvme, virtio
from test_grid import PROMPT, picker_rows
from test_hardware_move import A, profile
from test_layout import ADDRESS
from test_migrate import STEPS
from test_offline import machine
from test_recovery import Schedule, journey as fault_journey, offline, symbols
from test_system import point_at
from volume import PAGE, Volume, append, create

FAILED = ("storage I/O error", "Check the volume before retrying.")
# Distinct lines, at the editor's limit.
FULL = "\r\n".join(f"line {i:03} ".ljust(62, chr(97+i%26)) for i in range(64)).encode()+b"!!"
assert len(FULL) == 4096
DEVICE_PAGES = 0x48020000  # the description, then the transfer pages
PARTS = UUID(int=0xa1), UUID(int=0xb2)


class Kit:
    """The first volume holds the note and the application, the second one documents."""

    def __init__(self, base, name):
        self.folder = base.parent/name
        self.folder.mkdir()
        for file in ("boot.img", "volume-0.img"):
            copy_image(base/file, self.folder/file)
        self.source = base/"volume-0.img"
        self.serial = recorded_serial(self.folder/"boot.img")
        self.files = [self.folder/f"volume-{i}.img" for i in range(2)]
        create(self.files[1])
        self.volumes = [Volume(self.files[0]), append(Volume(self.files[1]), "documents/base", b"beside")]
        self.saves = 0

    def record(self, drives, regions=None, layouts=None, extra=None, projects=0, **programs):
        ids = [v.identity for v in self.volumes]
        regions = regions or [(v.blocks, 0, v.blocks, 3) for v in self.volumes]
        if extra:
            ids, regions, drives = [*ids, extra.identity], [*regions, (extra.blocks, 0, extra.blocks, 3)], [*drives, encode_drive("DRIVE-C")]
        # home, documents, projects, downloads, archive
        bindings = [ids[0], ids[1], ids[projects], ids[0], ids[-1] if extra else ids[1]]
        make_image(self.folder/"boot.img", {**GRID_APPS, **programs}, binaries=PAIRED_BUILD, paired=True, mounts=encode_mounts(
            ids+[0]*(3-len(ids)), bindings, regions+[(0,)*4]*(3-len(ids)), drives, layouts))

    def neighbor(self, name, *, of=None):
        path = self.folder/name
        if of is None:
            create(path)
        else:
            copy_image(self.files[of], path)
            append(Volume(path), "home/copy", b"newer work in the copy")
        return path

    def run(self, name, devices, *, usable=(True, True), beside=(), before=None, fails=None, places=("documents",), look=None, projects=0):
        """Use both volumes. Pass before for an edit beside a running application that also saves to places."""
        report_phase("shared "+name)
        held = {path: digest(path) for path in (*beside, *(f for f, ok in zip(self.files, usable) if not ok and f.exists()))}
        args = profile(A)
        without_data(args)
        with machine(self.folder, "shared-"+name, args+devices) as (g, vm):
            if look:
                look(g, self.folder)
            if before:
                self.edit(g, name, places)
            else:
                g.submit("first", f"read @{NOTE}", *(["base"] if usable[projects] else OFFLINE))
                g.submit("second", "read @documents/base", *(["beside"] if usable[1] else OFFLINE))
                for ok, step, place in zip((usable[0], usable[1] and not fails), ("save-first", "save-second"), ("home", "documents")):
                    if fails and not ok:
                        fails(g)
                    elif ok:
                        g.submit(step, f"write @{place}/{name} kept", "saved revision 1 (durable)")
                    else:
                        g.submit(step, f"write @{place}/{name} kept", *OFFLINE)
            if all(usable) and not fails:
                g.type("shutdown\n")
                assert vm.wait(timeout=20) == 0
        if before:
            check_saved(before, stored(self.files[projects]))
        assert {path: digest(path) for path in held} == held, f"{name} changed a disk it should not use"
        print("PASS shared", name, flush=True)

    def edit(self, g, name, places=("documents",)):
        left, running, done = open_pair(g)
        if name == "three":
            # The busiest layout must keep pointing while both command
            # slots are in use. Hover must leave the worker focused.
            point_at(g, "three-point", 300, 505)
            settle(g, "three-hover", 1, left, running, done)
        g.key("ctrl", "bracket_right")
        settle(g, "return", 0, left, running, done)
        left = save_beside_worker(g, left, running, done)
        lines = [step for place in places for step in ((f"{place}-save", f"write @{place}/{name} kept", "saved revision 1 (durable)"),
                                                       (f"{place}-read", f"read @{place}/{name}", "kept"))]
        for step, line, output in (*lines, ("mine", f"read @{NOTE}", "my base")):
            g.type(line+"\n")
            left[-1] += line
            left = (left+[output, PROMPT])[-8:]
            settle(g, step, 0, left, running, done)
        g.key("ctrl", "bracket_right")
        settle(g, "refocus", 1, left, running, done)
        g.key("ctrl", "c")
        settle(g, "cancel", 1, left, running[:-1]+[STOPPED, PROMPT], done)


def namespaces(base, before, kernel):
    kit = Kit(base, "namespaces")
    unique = 0x5254001122334455, 0x5254001122334466
    kit.record([encode_drive("CONTROLLER", "nvme", NVME_MODEL, child=n, unique=u.to_bytes(8, "big")) for n, u in zip((2, 4), unique)])
    first, second = (kit.files[0], unique[0]), (kit.files[1], unique[1])
    other, copy = kit.neighbor("other.img"), kit.neighbor("copy.img", of=1)
    kit.run("namespaces", nvme("CONTROLLER", {1: (other, 1), 2: first, 4: second}), beside=(other,), before=before,
            look=lambda g, folder: check_transfers(transfers(g, folder, kernel)))
    restore_image(kit.source, kit.files[0])
    kit.run("missing", nvme("CONTROLLER", {1: second, 2: first, 3: (copy, 3)}), usable=(True, False), beside=(copy,))
    # The copy answers with the same identity behind another controller.
    twin = nvme("CONTROLLER", {4: (copy, unique[1])}, address="0b.0", controller="m", prefix="e")
    kit.run("repeated", nvme("CONTROLLER", {2: first, 4: second})+twin, usable=(True, False), beside=(copy,))

    def sibling_continues(g):
        g.submit("lost", "write @documents/lost risky", *FAILED)
        g.submit("offline", "read @documents/base", *OFFLINE)
        g.submit("still", "write @home/still here", "saved revision 1 (durable)")
        g.submit("reread", "read @home/still", "here")

    kit.run("fails", nvme("CONTROLLER", {2: first, 4: (failing(kit.folder, kit.files[1], "write_aio"), unique[1])}), fails=sibling_continues)
    kit.run("returned", nvme("CONTROLLER", {2: first, 4: second}))


def transfers(g, folder, kernel):
    """Follow each storage task's page tables to the pages it shares with a driver."""
    def read(address, size, physical=False):
        return memory(g, folder, address, size, physical=physical)

    found = []
    for name, task in tasks(read, kernel):
        if name not in ("block", "persistent", "temporary"):
            continue
        table, = struct.unpack_from("<Q", task, 688)
        for shift in (39, 30, 21):
            table, = struct.unpack("<Q", read((table & ADDRESS)+8*(DEVICE_PAGES >> shift & 511), 8, True))
            if not table & 1:
                break
        entries = struct.unpack("<8Q", read((table & ADDRESS)+8*(DEVICE_PAGES >> 12 & 511), 64, True)) if table & 1 else ()
        found.append((name, [e & ADDRESS for e in entries if e & 1]))
    print("Storage pages", [(name, [hex(p) for p in pages]) for name, pages in found], flush=True)
    return found


def check_transfers(found):
    """A provider holds one page and the driver behind it the same one. No provider has a sibling's."""
    drivers = [pages[1:] for name, pages in found if name == "block"]  # its own first page describes the device
    providers = [pages for name, pages in found if name == "persistent"]
    assert [pages for name, pages in found if name == "temporary"] == [[]], found
    assert len(providers) == len(drivers[0]) and all(len(p) == 1 for p in providers), found
    assert len({p[0] for p in providers}) == len(providers) and {p[0] for p in providers} == set(drivers[0]), found


def beside(third):
    """The third volume behind its own controller."""
    return virtio(third, "DRIVE-C", address="06.0", drive_id="c")


def controllers(base, before):
    kit = Kit(base, "controllers")
    kit.record([encode_drive(kit.serial), encode_drive("DRIVE-B")])
    far = nvme(kit.serial, {1: (kit.files[0], 0)}, address="0b.0")
    kit.run("controllers", virtio(kit.files[1], "DRIVE-B")+far, before=before)
    # Every volume and controller the installation can record, beside an editor and an application.
    restore_image(kit.source, kit.files[0])
    third = kit.folder/"volume-2.img"
    create(third)
    kit.record([encode_drive(kit.serial), encode_drive("DRIVE-B")], extra=Volume(third))
    kit.run("three", virtio(kit.files[1], "DRIVE-B")+far+beside(third), before=before, places=("documents", "archive"))
    assert Volume(third).read("archive/three") == b"kept"


def moved(base):
    """Move the note to the other disk with the public command, stopped on both sides of the switch.
    The desktop starts each time, and the editor saves on the moved disk while an application runs from the first one."""
    kit = Kit(base, "moved")
    folder, ids, drives = kit.folder, [v.identity for v in kit.volumes], [encode_drive(kit.serial), encode_drive("DRIVE-B")]
    disks = [dict(kind=kind, name=f.name, id=v.identity, serial=serial, blocks=v.blocks)
             for kind, f, v, serial in zip(("nvme-ssd", "virtio"), kit.files, kit.volumes, (kit.serial, "DRIVE-B"))]
    state = dict(disks=disks, bindings=dict(home=ids[0], documents=ids[1], projects=ids[0], downloads=ids[0], archive=ids[1]),
                 work=list(WORK), bulk=list(BULK), pin={})
    pairing.pair(folder, state)
    pairing.publish(folder/"mounts.json", state)

    def session(name, **kw):
        """What the launcher does around a session. It only starts serial workspaces with several disks."""
        now = json.loads((folder/"mounts.json").read_text())
        kit.files = [folder/d["name"] for d in now["disks"]]
        kit.volumes = [Volume(f) for f in kit.files]
        projects = [d["id"] for d in now["disks"]].index(now["bindings"]["projects"])
        kit.record(drives, projects=projects)
        with pairing.workspace(folder, now) as held:
            held.require()
            held.begin()
            far = nvme(kit.serial, {1: (kit.files[0], 0)}, address="0b.0")
            kit.run(name, virtio(kit.files[1], "DRIVE-B")+far, projects=projects, **kw)
            held.finish()

    def binding():
        return json.loads((folder/"mounts.json").read_text())["bindings"]["projects"]

    def stopped(reached):
        for stop in range(1, 60):
            done = subprocess.run([sys.executable, "-c", STEPS, str(stop), "kill", "--folder", folder, "migrate", "@projects", str(ids[1])], capture_output=True)
            if reached():
                assert done.returncode == -signal.SIGKILL
                return
        raise AssertionError("the move was never stopped there")

    stopped(lambda: (folder/"volume-2.img").exists() and (folder/"volume-2.img").stat().st_size)
    assert binding() == ids[0]
    session("moving")
    held = {name: digest(folder/name) for name in ("volume-0.img", "volume-1.img")}
    stopped(lambda: binding() == ids[1])
    assert (folder/"volume-1.img").exists() and {name: digest(folder/name) for name in held} == held
    new = folder/next(d["name"] for d in json.loads((folder/"mounts.json").read_text())["disks"] if d["id"] == ids[1])
    assert Volume(new).read("documents/moving") == b"kept", "work saved between the two attempts is missing"
    session("moved", before=stored(new), places=("home", "downloads"))
    files = {f.name: digest(f) for f in folder.glob("*.img") if f.name != "boot.img"} | {n: digest(folder/n) for n in ("mounts.json", pairing.RECORD)}
    tool = [sys.executable, "tools/storage.py", "--folder", folder]
    done = subprocess.run([*tool, "migrate", "@projects", str(ids[1])], capture_output=True, text=True)
    assert done.returncode == 0 and "Nothing was changed." in done.stdout, done
    assert all(digest(folder/n) == d for n, d in files.items())
    subprocess.run([*tool, "export", "@"+NOTE, folder/"out"], check=True)
    assert (folder/"out").read_bytes() == b"my base" and Volume(folder/"volume-0.img").read(NOTE) == b"base"


def partitions(base, before):
    kit = Kit(base, "partitions")
    size = kit.volumes[0].blocks
    assert kit.volumes[1].blocks == size
    starts, total = (32, 32+size+8), 32+2*size+8+48
    disk = kit.folder/"disk.img"
    write_image(disk, b"\x53"*(32*PAGE)+kit.files[0].read_bytes()+b"\x97"*(8*PAGE)+kit.files[1].read_bytes()+b"\x35"*(48*PAGE))
    script = [f"label: gpt\nlabel-id: {DISK}\nfirst-lba: 48"]
    script += [f"start={at*8}, size={n*8}, type={LINUX}" + (f", uuid={part}" if part else "")
               for at, n, part in ((starts[0], size, PARTS[0]), (starts[0]+size, 8, None), (starts[1], size, PARTS[1]))]
    subprocess.run(["sfdisk", "--quiet", "--no-reread", "--no-tell-kernel", "--wipe", "never", disk],
                   input="\n".join(script)+"\n", text=True, check=True, stdout=subprocess.DEVNULL)

    def split():
        raw, spans = disk.read_bytes(), [(at*PAGE, (at+size)*PAGE) for at in starts]
        for file, (at, end) in zip(kit.files, spans):
            write_image(file, raw[at:end])
        return sha256(raw[:spans[0][0]]+raw[spans[0][1]:spans[1][0]]+raw[spans[1][1]:]).hexdigest()

    outside = split()
    regions = [(total, at, size, 3) for at in starts]
    layouts = [encode_layout(DISK, part) for part in PARTS]
    kit.record([encode_drive(kit.serial)]*2, regions, layouts)

    def run(name, *, refused=False):
        report_phase("shared "+name)
        args = profile(A)
        without_data(args)
        with machine(kit.folder, "shared-"+name, args+virtio(disk, kit.serial)) as (g, vm):
            if refused:
                g.submit("first", f"read @{NOTE}", *OFFLINE)
                g.submit("second", "read @documents/base", *OFFLINE)
                g.submit("temporary", "write @temporary/note safe", "saved revision 1 (volatile)")
                desk = Desk(g)
                desk.asks("shutdown")
                desk.ends(vm.wait)
            else:
                kit.edit(g, name)
                g.type("shutdown\n")
                assert vm.wait(timeout=20) == 0
        assert split() == outside, "a save changed the table or a neighbor"
        print("PASS shared", name, flush=True)

    run("partitions")
    check_saved(before, stored(kit.files[0]))
    assert Volume(kit.files[1]).read("documents/partitions") == b"kept"
    # A record that gives both volumes the same space describes neither.
    kept = digest(disk)
    kit.record([encode_drive(kit.serial)]*2, [regions[0]]*2, [layouts[0]]*2)
    run("same-partition", refused=True)
    assert digest(disk) == kept


def loss(base, before, images):
    """Stop the shared driver during a save. The application, the draft and other storage continue."""
    kit = Kit(base, "loss")
    pair = [encode_drive("CONTROLLER", "nvme", NVME_MODEL, child=n) for n in (1, 2)]
    kit.record(pair)
    devices = nvme("CONTROLLER", {1: (kit.files[0], 0), 2: (kit.files[1], 0)})
    args = profile(A)
    without_data(args)
    second = digest(kit.files[1])

    def lost(g, left, right, *rest):
        offline(g, left, right, *rest)
        # An idle volume learns of the loss on first use.
        for step, output in (("second", FAILED), ("second-again", OFFLINE)):
            g.type("read @documents/base\n")
            left[-1] += "read @documents/base"
            left[:] = (left+[*output, PROMPT])[-8:]
            g.verify_pair(step, 0, left, right)

    report_phase("shared loss")
    with machine(kit.folder, "shared-loss", args+devices, debug=True) as (g, vm):
        fault_journey(g, kit.folder, images, "driver-flush", before, lost)
    # The interrupted save was never published.
    assert stored(kit.files[0]) == before and digest(kit.files[1]) == second
    print("PASS shared loss", flush=True)

    # A volume behind another controller keeps saving.
    third = kit.folder/"volume-2.img"
    create(third)
    kit.record(pair, extra=Volume(third))
    healthy = beside(third)
    for op, name, place, line, answer in (
            (0, "read", "documents", "read @documents/base", FAILED),
            (1, "write", "home", "write @home/lost risky", FAILED),
            (2, "flush", "home", "write @home/lost risky", ("save uncertain, reopen before retry",))):
        plan = Schedule(images)
        plan.stop("block", f"$rdi == 4 && *(long long*)0x401fe010 == {op}")
        plan.commands.append("set $pc = 0")
        report_phase("shared loss beside "+name)
        with machine(kit.folder, "shared-lost-"+name, args+devices+healthy, debug=True) as (g, vm):
            with plan.run(kit.folder):
                g.submit("lost", line, *answer)
            # The volume in use is offline at once. The idle one learns of it on first use.
            for number, (at, path) in enumerate((("home", NOTE), ("documents", "documents/base"))):
                if at != place:
                    g.submit(f"idle-{number}", f"read @{path}", *FAILED)
                g.submit(f"offline-{number}", f"read @{path}", *OFFLINE)
            g.submit("healthy", f"write @archive/{name} safe", "saved revision 1 (durable)")
            g.submit("kept", f"read @archive/{name}", "safe")
        assert stored(kit.files[0]) == before and digest(kit.files[1]) == second
        assert Volume(third).read("archive/"+name) == b"safe"
        print("PASS shared lost", name, flush=True)
    kit.run("restarted", devices+healthy)

    # One provider dies while it publishes. Its sibling uses the same driver and never notices.
    append(Volume(kit.files[0]), "home/full", FULL)
    plan = Schedule(images)
    plan.stop("filesystem", "$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 12", "persistent")
    plan.commands.append("set $pc = 0")
    report_phase("shared provider")
    with machine(kit.folder, "shared-provider", args+devices+healthy, debug=True) as (g, vm):
        g.submit("warm", "read @documents/base", "beside")
        with plan.run(kit.folder):
            g.submit("lost", "write @home/unknown kept", "save uncertain, reopen before retry")
        g.submit("sibling", "write @documents/during kept", "saved revision 1 (durable)")
        g.submit("replaced", "read @home/unknown", "kept")
        g.submit("again", "write @home/unknown after", "saved revision 2 (durable)")
        # The largest document an editor holds, read through the new provider and saved through the old one.
        g.edit("full", "edit @home/full", FULL.decode().replace("\r\n", "\n"))
        g.key("ctrl", "k")
        g.lines[-6:] = picker_rows("@home/full-copy")
        g.verify("full-picker")
        g.type("@documents/full\n")
        g.quit_copy("full", g.lines, "@documents/full", FULL.decode().replace("\r\n", "\n"), 0)
        g.lines[-2:] = ["Save As > @documents/full", "saved revision 1 (durable)", PROMPT]
        g.verify("full-saved")
        g.type("shutdown\n")
        assert vm.wait(timeout=20) == 0
    assert Volume(kit.files[0]).read("home/unknown") == b"after"
    assert Volume(kit.files[1]).read("documents/during") == b"kept"
    assert Volume(kit.files[0]).read("home/full") == Volume(kit.files[1]).read("documents/full") == FULL
    print("PASS shared provider", flush=True)


def main():
    select_profile(FUNCTIONAL)
    # Include a namespace drive ID in the path. Renaming a controller's
    # drives must leave every disk filename intact.
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="d4-") as tmp:
        base = Path(tmp).resolve()/"base"
        base.mkdir()
        before, _, _ = prepare(base)
        images = {name: symbols(base.parent, name) for name in ("kernel", "filesystem", "shell", "block")}
        namespaces(base, before, images["kernel"])
        controllers(base, before)
        partitions(base, before)
        moved(base)
        loss(base, before, images)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the shared controller tests with Python assertions enabled")
    main()
