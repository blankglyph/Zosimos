"""Record the disks of a workspace made before Zosimos kept disk records.

One deliberate host command. It reads the disks and writes two small files
beside them. It never writes, converts or repairs a disk, and it never finishes
an interrupted migration.
"""
from io import BytesIO
import json
import os
import shutil
import stat
import struct
import subprocess
import sys
import tarfile
import termios
import time

import pairing
from migrate import unfinished
from mvp_vm import PAIRED
from storage import PROFILES, WORK
from volume import NAMES, OldFormat, OtherFormat, Volume, check

# No old version recorded a size, and the disk being checked cannot vouch for
# itself. These two come from the old commands: each new disk had 4,096 blocks,
# and v0.1.0's upgrade added two to every disk of a workspace. A direct call to
# their Python functions can make other valid sizes. Nothing confirms those.
SIZES = (4096, 4098)
FIELDS = {"disks", "bindings", "work", "bulk", "pin"}
KEPT = "Nothing was changed."


def inventory(state):
    """Accept exactly what the old tools wrote. Missing fields alone prove nothing about age."""
    try:
        disks, ids = state["disks"], [d["id"] for d in state["disks"]]
        job = state.get("migration", dict(collection="home", source=ids[0], generation=0, target=ids[0]))
        good = (FIELDS <= state.keys() <= FIELDS | {"display", "migration"}
                and 1 <= len(disks) <= 3 and all(d.keys() == {"kind", "name", "id"} and d["kind"] in PROFILES for d in disks)
                and {d["name"] for d in disks} == {f"volume-{i}.img" for i in range(len(disks))}
                and len(set(ids)) == len(ids) and all(type(i) is int and 0 < i < 1 << 64 for i in ids)
                and state["bindings"].keys() == set(NAMES) and set(state["bindings"].values()) <= set(ids)
                and state["pin"].keys() <= {"work", "bulk"} and set(state["pin"].values()) <= set(ids)
                and all(sorted(state[group]) == sorted(WORK) for group in ("work", "bulk"))
                and ("display" not in state or state["display"] == PAIRED and [d["kind"] for d in disks] == ["virtio"])
                and job.keys() == {"collection", "source", "generation", "target"} and job["collection"] in NAMES
                and {job["source"], job["target"]} <= set(ids) and type(job["generation"]) is int)
    except (KeyError, TypeError, AttributeError, IndexError):
        good = False
    check(good, "mounts.json is not an inventory that an older version wrote")


def sealed(folder):
    """What the last boot image in this folder says about its disks, or None.
    Only graphical workspaces keep one. It is evidence besides the disk itself."""
    try:
        image = open(folder/"boot.img", "rb")
    except OSError:
        return None
    with image:
        check(shutil.which("mcopy"), "reading boot.img needs mcopy from the mtools package")
        tar = subprocess.run(["mcopy", "-i", f"/proc/self/fd/{image.fileno()}", "::/BOOT.TAR", "-"],
                             pass_fds=[image.fileno()], capture_output=True).stdout
    try:
        with tarfile.open(fileobj=BytesIO(tar)) as bundle:
            data = bundle.extractfile("mounts").read()
    except (KeyError, tarfile.TarError):
        return None
    if len(data) == 64:  # v0.1.0 named the volumes and no size.
        return dict(zip(struct.unpack("<3Q", data[:24]), (0, 0, 0))), False
    if len(data) < 168 or data[0] not in (2, 3):
        return None
    words = struct.unpack("<21Q", data[:168])
    # Version 3 also names drives. An old workspace started by this version leaves them empty.
    return dict(zip(words[1:4], words[9::4])), any(data[168:168+3*88])


def inspect(image, disk, earlier):
    """Read everything through the open file, so a new file under this name cannot answer for it."""
    name = image.name
    check(not image.reason, f"{name} cannot be used: {image.reason}")
    image.identity = pairing.file_identity(image.fd)
    check(image.identity, f"{name} is on a filesystem that gives files no lasting identity, so Zosimos could not tell it from a "
                          "replacement later. Move the workspace to ext4, XFS or Btrfs and try again")
    check(not image.in_use(), f"{name} is in use by another program, perhaps a VM that is still running")
    check(earlier is None or earlier["file"] == image.identity,
          f"{name} is not the file that an earlier, unfinished attempt checked. Put that file back")
    image.before = image.snapshot()
    try:
        volume = Volume(image.path, held=image.fd)
    except OldFormat:
        raise ValueError(f"{name} has {pairing.OLD_FORMAT}") from None
    except OtherFormat:
        raise
    except (ValueError, OSError) as error:
        raise ValueError(f"{name} is damaged ({error}). Restore a backup of the whole workspace") from error
    check(volume.identity == disk["id"], f"{name} belongs to another workspace or another place in this one")
    check(volume.blocks in SIZES, f"{name} has {volume.blocks:,} blocks. Older versions gave their disks 4,096 blocks, or 4,098 after an "
                                  "upgrade, and nothing else confirms that this size is right")
    try:
        volume.verify()
    except (ValueError, OSError) as error:
        raise ValueError(f"{name} has a damaged document or app ({error})") from error
    return volume


def gather(problems, check_one, *args):
    try:
        return check_one(*args)
    except (ValueError, OSError) as error:
        problems.append(str(error))


def listed(names, limit=6):
    more = f" and {len(names)-limit} more" if len(names) > limit else ""
    return ", ".join(map(pairing.plain, names[:limit]))+more if names else "none"


def describe(folder, state, images, volumes, repeated):
    paired, holding = state.get("display") == PAIRED, set()
    yield "This workspace is from before Zosimos recorded its disks."
    if repeated:
        yield "An earlier attempt to record it did not finish. It approved nothing."
    yield f"\n  Folder       {pairing.plain(str(folder.resolve()), 200)}"
    for disk, image, volume in zip(state["disks"], images, volumes):
        size, modified = image.before[3], image.before[4]
        documents = sorted("@"+key for key, oid in volume.paths.items() if not volume.entries[oid][2])
        holding.update(document.split("/")[0] for document in documents)
        apps = sorted(r.command.decode(errors="replace") for r in volume.read_registrations().values())
        yield f"\n  Disk         {image.name}, {volume.blocks:,} blocks of 4 KiB ({size/2**20:.2f} MiB)"
        yield f"  Last change  {time.strftime('%Y-%m-%d %H:%M', time.localtime(modified/1e9))}, {volume.generation} saves"
        yield f"  Collections  {listed(['@'+n for n in NAMES if state['bindings'][n] == disk['id']])}"
        yield f"  Documents    {len(documents)}: {listed(documents)}" if documents else "  Documents    none"
        yield f"  Apps         {listed(apps)}"
        if repeated and repeated[image.name]["modified"] != modified:
            yield "  Note         This file changed after the earlier attempt."
    yield "\nWhat recording does"
    yield "  It writes pairing.json and adds each disk's size and a new serial number to mounts.json."
    yield "  From then on this version opens exactly these files by itself after a normal close."
    yield "What stays as it is"
    yield "  The disks, documents, apps, collections and preferences. Nothing is converted, merged or repaired."
    if job := state.get("migration"):
        yield f"  An unfinished move of @{job['collection']} to another disk stays unfinished. Until you finish it, the workspace does not start."
    yield "  The version you used before still opens this folder. If it changes a disk, this version keeps that disk offline"
    yield "  until you confirm it with storage use." if paired else "  and can then only export its documents."
    if (folder/"run.py").exists():  # An extracted kit cannot rebuild its boot image.
        yield "  Recording leaves boot.img alone, but starting this version here replaces it. The kit's own run.py then keeps"
        yield "  the disk offline until you put back boot.img from the original ZIP. Copy the folder first if you still need it."
    yield "Before you decide"
    yield "  This cannot show whether these are your latest files. An older or separately changed copy can look"
    yield "  the same and hold different work."
    if holding and "migration" not in state:
        yield "  To look inside first, cancel and copy a collection to a new folder:"
        yield f"  {pairing.tool(folder)} export {sorted(holding)[0]} NEW_FOLDER"
    yield ""


def ask():
    """Only a person at a terminal can answer, and only after the question. There is no switch for this."""
    check(sys.stdin.isatty(), f"a person has to answer this at a terminal. {KEPT}")
    sys.stdout.flush()
    termios.tcflush(sys.stdin, termios.TCIFLUSH)
    try:
        return input("Type yes to record this workspace. Anything else cancels: ").strip() == "yes"
    except (EOFError, KeyboardInterrupt):
        print()
        return False


def content(path):
    """The bytes of an ordinary file, or None if there is nothing at this name."""
    try:
        check(stat.S_ISREG(path.lstat().st_mode), f"{path.name} is not an ordinary file")
        return path.read_bytes()
    except FileNotFoundError:
        return None


REFUSALS = {
    "recorded": "this workspace already has its disk records",
    "damaged": "this workspace has disk records, but they are damaged or incomplete",
    "conflicting": "mounts.json has no disk records, but pairing.json does and is not from an unfinished attempt",
}


def rescue(folder, state):
    """The next step for the work itself. Offer export only for a disk that it can read."""
    formats = []
    for disk in state["disks"]:
        try:
            Volume(folder/disk["name"])
            formats.append("readable")
        except OldFormat:
            return f"{pairing.CONVERT}."
        except (ValueError, OSError, KeyError, TypeError):
            continue
    return f"To read intact documents, use {pairing.tool(folder)} export." if formats else ""


def register(folder, ask=ask):
    """The caller holds the workspace lock. Return whether the workspace was recorded."""
    manifest, record = folder/"mounts.json", folder/pairing.RECORD
    files = {manifest: content(manifest), record: content(record)}
    check(files[manifest] is not None, f"there is no Zosimos workspace at {folder}")
    try:
        state = json.loads(files[manifest])
        age = pairing.age(folder, state)
    except (ValueError, KeyError, TypeError, AttributeError) as error:
        raise ValueError(f"mounts.json is damaged. {KEPT}") from error
    paired = state.get("display") == PAIRED
    if age in REFUSALS:
        choosable = paired and all(d.get("serial") and d.get("blocks") for d in state["disks"])
        use = "If a disk stays offline, start the workspace and type storage use. " if choosable else ""
        restore = "" if age == "recorded" else f"{pairing.RESTORE}. "
        raise ValueError(f"{REFUSALS[age]}. This command is only for a workspace that never had any. {KEPT} {use}{restore}{rescue(folder, state)}".rstrip())
    repeated = pairing.load(folder) if age == "interrupted" else {}
    images = []
    try:
        problems = []
        gather(problems, inventory, state)
        if not problems:
            images = [pairing.Image(folder, disk) for disk in state["disks"]]
            volumes = [gather(problems, inspect, image, disk, repeated.get(disk["name"]))
                       for image, disk in zip(images, state["disks"])]
        if not problems:
            gather(problems, agree, folder, state, volumes)
        check(not problems, "this workspace cannot be recorded.\n  "+"\n  ".join(p+"." for p in problems)+f"\n{KEPT} {rescue(folder, state)}".rstrip())
        print("\n".join(describe(folder, state, images, volumes, repeated)))
        if not ask():
            print(f"Cancelled. {KEPT}")
            return False
        return publish(folder, state, images, volumes, files)
    finally:
        for image in images:
            if image.fd is not None:
                os.close(image.fd)


def agree(folder, state, volumes):
    """The disks passed one by one. Now the workspace has to make sense as a whole."""
    # upgrade converted every disk of a workspace together.
    check(len({v.blocks for v in volumes}) == 1, "Its disks have different sizes, which no older version could leave behind")
    if (boot := sealed(folder)) is None:
        return
    sizes, drives = boot
    # A disk that was missing at that start is zero here.
    check(sizes.keys() - {0} <= {v.identity for v in volumes}, "boot.img belongs to another workspace")
    check(not drives, "boot.img names a recorded drive, so this workspace once had disk records")
    for v in volumes:
        check(sizes.get(v.identity, 0) in (0, v.blocks), f"boot.img expects {sizes.get(v.identity, 0):,} blocks, but a disk has {v.blocks:,}")


def publish(folder, state, images, volumes, files):
    """First the exact files together with the planned inventory, then the inventory itself. Until the
    second is in place the workspace still counts as unrecorded, and the first allows only the same files."""
    def unchanged():
        for image in images:
            check(image.in_place() and pairing.file_identity(image.fd) == image.identity
                  and image.snapshot() == image.before and not image.in_use(),
                  f"{image.name} was changed, moved or replaced while you were asked")
        for path, data in files.items():
            check(content(path) == data, f"{path.name} changed while you were asked")

    disks = [disk | dict(serial=pairing.new_serial(), blocks=volume.blocks) for disk, volume in zip(state["disks"], volumes)]
    # The size and time seen before the question. Any later change shows up at the next start.
    entries = {i.name: dict(file=i.identity, state="closed", size=i.before[3], modified=i.before[4]) for i in images}
    record, manifest = folder/pairing.RECORD, folder/"mounts.json"
    started = False
    try:
        for image in images:
            os.fsync(image.fd)
        unchanged()
        started = True
        pairing.publish(record, dict(version=pairing.VERSION, images=entries, recording=disks))
        files[record] = content(record)
        unchanged()
        pairing.publish(manifest, state | dict(disks=disks))
    except (Exception, KeyboardInterrupt) as error:
        reason = str(error) or "it was interrupted"
        raise ValueError(f"{reason}. {KEPT}" if not started else
                         f"recording did not finish: {reason}. No disk was changed. Run the same command again") from error
    with pairing.workspace(folder, state | dict(disks=disks)) as held:
        changed = [f"{i.name} stays offline: {i.reason}." for i in held.images if i.reason]
    print("Recorded. No disk was changed.", *changed)
    if "migration" in state:
        print(f"Before you start this workspace: {unfinished(folder, state)}.")
    elif not changed:
        print("Start the workspace as usual. It opens by itself from now on.")
    return True
