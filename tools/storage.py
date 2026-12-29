"""Provision private QEMU data images, bind collections and move them between disks offline."""
import argparse
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import shlex
import struct
import subprocess
import sys
import tempfile

import pairing
from bundle import BUILD, make_image
from migrate import migrate, unfinished
from mvp_vm import attachment
from provision import settle
from volume import DATA, NAMES, Volume, append, check, create

PROFILES = ("virtio", "hdd", "ssd", "nvme-ssd")
WORK = ("nvme-ssd", "ssd", "hdd", "unknown")
BULK = ("hdd", "nvme-ssd", "ssd", "unknown")
APPS = {k:k for k in "init console display shell echo filesystem files block appcheck appstage".split()}

GRID_APPS = {**APPS, "grid": "grid", "grid-view": "grid-view", "keyboard": "keyboard", "appload": "appload"}
GRID_DEVICES = ["-device", "bochs-display,addr=04.0,xres=1920,yres=1080,vgamem=67108864",
                "-device", "virtio-keyboard-pci,disable-legacy=on,addr=09.0"]


publish = pairing.publish


@contextmanager
def exclusive(folder):
    folder.mkdir(exist_ok=True)
    with (folder / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield lock


def configure(state, policy):
    check(isinstance(policy, dict) and set(policy) <= {"work", "bulk", "pin"}, "invalid policy")
    for group in ("work", "bulk"):
        if group in policy:
            check(sorted(policy[group]) == sorted(WORK), "invalid preference order")
            state[group] = policy[group]
    # Pins in a create policy refer to profile positions before IDs exist.
    pins = policy.get("pin", {})
    check(isinstance(pins, dict) and set(pins) <= {"work", "bulk"}, "invalid pin group")
    for group, index in pins.items():
        check(type(index) is int and 0 <= index < len(state["disks"]), "invalid pin index")
    return pins


def provision(folder, profiles, policy=None):
    state = create_inventory(folder, profiles, policy)
    pairing.pair(folder, state)
    publish(folder / "mounts.json", state)
    return state


def create_inventory(folder, profiles, policy=None):
    """Create new disks. The caller publishes the inventory after setup."""
    path = folder / "mounts.json"
    check(1 <= len(profiles) <= 3 and all(k in PROFILES for k in profiles), "invalid drives")
    check(not os.path.lexists(path), "workspace already provisioned")
    disks = [dict(kind=kind, name=f"volume-{i}.img") for i, kind in enumerate(profiles)]
    state = dict(disks=disks, bindings={}, work=list(WORK), bulk=list(BULK))
    pins = configure(state, policy if policy is not None else {})
    for disk in disks:
        check(not os.path.lexists(folder/disk["name"]), "refusing to replace a data image")
    for disk in disks:
        disk["id"] = create(folder/disk["name"])
        disk["serial"] = pairing.new_serial()
        disk["blocks"] = (folder/disk["name"]).stat().st_size//4096
    state["pin"] = {group: disks[pos]["id"] for group, pos in pins.items()}
    place(state)
    return state


def place(state):
    disks = state["disks"]
    check(len({d["id"] for d in disks}) == len(disks), "ambiguous volume ID")
    for purpose in ("work", "bulk"):
        check(sorted(state[purpose]) == sorted(WORK), "invalid preference order")
    for name in NAMES:
        if name in state["bindings"]:
            continue
        purpose = "bulk" if name == "archive" else "work"
        pin = state.get("pin", {}).get(purpose)
        eligible = [d for d in disks if not any(d.get(flag) for flag in ("disabled", "read_only", "full"))
                    and (pin is None or d["id"] == pin)]
        check(eligible, "no eligible volume for "+name)
        state["bindings"][name] = min(eligible, key=lambda d: (
            state[purpose].index("unknown" if d["kind"] == "virtio" else d["kind"]), d["id"]))["id"]


def disk_path(folder, disk):
    name = disk["name"]
    check(Path(name).name == name and name.endswith(".img") and "," not in str(folder/name),
          "invalid data image path")
    return folder/name


def recorded_blocks(disk):
    """The size this installation gave the disk, or None. Never ask the disk itself."""
    blocks = disk.get("blocks")
    return blocks if type(blocks) is int and DATA < blocks <= 16384 else None


NO_DRIVE = bytes(88)
DRIVE_KINDS = {"ata": 1, "nvme": 2, "virtio": 3, "assigned": 4}


def encode_drive(serial, kind="assigned", model="", *, child=None, unique=b""):
    """Private storage.Drive_Identity. A launcher records the serial it assigns.
    The other kinds describe what a physical drive reports about itself."""
    if not serial:
        return NO_DRIVE  # Matches no drive.
    return struct.pack("<II20s40sI16s", DRIVE_KINDS[kind], (kind == "nvme") if child is None else child,
                       serial.encode("ascii").ljust(20), model.encode("ascii").ljust(40) if model else bytes(40), 0, unique)


def encode_layout(disk=None, partition=None):
    """Private storage.Block_Layout. Without identifiers the image owns its whole medium."""
    if disk is None:
        return struct.pack("<Q32x", 1)
    return struct.pack("<Q16s16s", 2, disk.bytes_le, partition.bytes_le)


def encode_mounts(ids, bindings, regions, drives, layouts=None):
    # Private storage.Mounts v3, one range and one drive per data slot in 4 KiB blocks.
    layouts = [encode_layout() for _ in drives] if layouts is None else layouts
    return (struct.pack("<21Q", 3, *ids, *bindings, *(value for region in regions for value in region)) +
            b"".join(drives).ljust(3*len(NO_DRIVE), b"\0") + b"".join(layouts).ljust(3*40, b"\0"))


def prepare(folder, state, image, programs=APPS, *, binaries=BUILD, images=None):
    """Rebuild the immutable boot image. Never initialize an unknown volume.

    Pass the checked images of a pairing.workspace for anything a person starts.
    Without them the caller vouches for the files, as only disposable test
    fixtures may, and each is attached as the recorded drive."""
    if "migration" in state:
        raise ValueError(unfinished(folder, state))
    ids, flags = [0, 0, 0], []
    regions, drives = [(0, 0, 0, 0)] * 3, [NO_DRIVE] * 3
    disks = state["disks"]
    check(1 <= len(disks) <= 3 and len(set(d["id"] for d in disks)) == len(disks),
          "invalid inventory")
    for i, disk in enumerate(disks):
        path = disk_path(folder, disk)
        held = images[i] if images else None
        if not path.exists() or held and held.fd is None:
            continue
        check(path.resolve() != image.resolve(), "boot and data image collision")
        device = f"data{i}"
        kind = disk["kind"]
        file, serial = path, disk.get("serial", "")
        if held:
            # Attach the file that was checked, whatever its name leads to by now.
            file, serial = attachment(held), held.serial
        blocks = recorded_blocks(disk)
        if not (held and held.reason):
            # A disk we do not recognize never says how large it should be.
            volume = Volume(path)
            check(volume.identity == disk["id"], "volume identity mismatch")
            check(blocks in (None, volume.blocks), "volume size mismatch")
            blocks = volume.blocks
        ids[i] = disk["id"]
        if blocks:  # Without a recorded size the guest accepts no disk here.
            regions[i] = (blocks, 0, blocks, 3)  # Read and write the provisioned data image.
        drives[i] = encode_drive(disk.get("serial"))
        slot = f"serial={serial},addr={5+i:02x}.0"
        flags += ["-drive", f"if=none,format=raw,id={device},file={file}"]
        if kind == "virtio":
            flags += ["-device", f"virtio-blk-pci,disable-legacy=on,drive={device},{slot}"]
        elif kind in ("ssd", "hdd"):
            rpm = 1 if kind == "ssd" else 7200
            flags += ["-device", f"ich9-ahci,id=sata{i},addr={5+i:02x}.0", "-device",
                      f"ide-hd,drive={device},bus=sata{i}.0,rotation_rate={rpm},serial={serial}"]
        elif kind == "nvme-ssd":
            flags += ["-device", f"nvme,drive={device},{slot}"]
        else:
            raise ValueError("unknown transport")
    bindings = [state["bindings"][key] for key in NAMES]
    check(set(bindings) <= {d["id"] for d in disks}, "unknown binding")
    make_image(image, programs, mounts=encode_mounts(ids, bindings, regions, drives), binaries=binaries,
               paired=binaries in (BUILD / "mvp-paired", BUILD / "registration-writer"))
    return flags


def display_state(folder):
    """Create a missing workspace. Never reset a missing disk."""
    manifest = folder / "mounts.json"
    if not os.path.lexists(manifest):
        check(all(p.name == "lock" for p in folder.iterdir()),
              "missing grid inventory in a nonempty directory; restore mounts.json")
        provision(folder, ["virtio"])
    state = json.loads(manifest.read_text())
    check(len(state["disks"]) == 1, "the graphical profile uses one data volume")
    return state


def prepare_display(folder, image, programs=GRID_APPS):
    """For test fixtures. See prepare."""
    return GRID_DEVICES + prepare(folder, display_state(folder), image, programs)


def launch(folder, state, image, programs, options, lock):
    """Run a source workspace. Only a successful QEMU exit closes its disks."""
    state = settle(folder, state)
    with pairing.workspace(folder, state) as disks:
        disks.report()
        devices = prepare(folder, state, image, programs, images=disks.images)
        keep = (lock.fileno(), *(i.fd for i in disks.images if i.fd is not None))
        disks.begin()
        subprocess.run([os.environ["QEMU"], *options, *devices, "-drive", f"readonly=on,format=raw,if=virtio,file={image}"],
                       check=True, pass_fds=keep)
        disks.finish()


def bound_volume(folder, state, key, *, whole=True, identity=None):
    """Before a change the whole volume has to be sound. Reading needs only the part that is asked for,
    and may look at a collection on a disk that is not in use for it."""
    if whole and "migration" in state:
        raise ValueError(unfinished(folder, state))
    collection = key.split("/")[0]
    check(collection in NAMES, "expected a persistent collection")
    identity = state["bindings"][collection] if identity is None else identity
    disks = [d for d in state["disks"] if d["id"] == identity]
    check(len(disks) == 1, "unknown or ambiguous volume")
    v = Volume(disk_path(folder, disks[0]))
    check(v.identity == identity, "volume identity mismatch")
    if whole:
        v.verify()
    else:
        read_first(v, key)
    return v


def read_first(volume, key):
    """Find damage in what was asked for before anything is written."""
    for name, oid in volume.paths.items():
        if (name == key or name.startswith(key+"/")) and not volume.entries[oid][2]:
            volume.read(name)


def export_alone(path, key, dest):
    """Read one disk file without its workspace. Any copy will do, also a read-only one. It is never changed."""
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK)
    try:
        check(not pairing.in_use(fd), f"{path.name} is in use. Shut Zosimos down first")
        volume = Volume(path, held=fd)
        check(key in volume.paths, f"there is no @{key} on {path.name}")
        read_first(volume, key)
        export_tree(volume, key, dest)
    finally:
        os.close(fd)


def check_import(volume, src, key):
    """Find an ordinary mistake before the disk is marked in use."""
    parent, name = key.rsplit("/", 1)
    check(parent in volume.paths and volume.entries[volume.paths[parent]][2], "the destination folder does not exist")
    check(key not in volume.paths and name not in ("", ".", ".."), "invalid or duplicate name")
    pending, entries, blocks = [src], 0, 0
    while pending:
        path = pending.pop()
        entries += 1
        check(not path.is_symlink(), "refusing a symbolic link")
        check(len(path.name.encode()) <= 255, "invalid or duplicate name")
        if path.is_dir():
            pending += path.iterdir()
            continue
        check(path.is_file() and os.access(path, os.R_OK), "invalid input file")
        blocks += (path.stat().st_size+4095)//4096
    check(len(volume.entries)+entries <= 256, "too many entries")
    check(len(volume.used)+blocks <= volume.blocks, "insufficient space")


def import_tree(volume, src, key):
    """Create a new object or tree. Each successful entry is durable separately."""
    check(not src.is_symlink(), "refusing a symbolic link")
    if src.is_dir():
        volume = append(volume, key)
        for child in sorted(src.iterdir()):
            volume = import_tree(volume, child, key + "/" + child.name)
        return volume
    check(src.is_file() and src.stat().st_size <= volume.blocks*4096, "invalid input file")
    data = src.read_bytes()
    volume = append(volume, key, data)
    check(volume.read(key) == data, "import verification failed")
    return volume


def export_tree(volume, key, dest):
    """Only create new paths. Every component from disk passed the volume validator."""
    oid = volume.paths[key]
    if volume.entries[oid][2]:
        dest.mkdir()
        for entry in volume.entries.values():
            if entry[0] == oid:
                export_tree(volume, key + "/" + entry[1], dest/entry[1])
    else:
        data = volume.read(key)
        with dest.open("xb") as out:
            out.write(data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--folder", type=Path, default=Path(".zosimos-data"))
    parser.add_argument("--policy", type=Path, help="placement policy for create")
    actions = ["create", "run", "display", "migrate", "status", "import", "export", "record"]
    # v0.1.0 had an upgrade command, so people and old notes still ask for it. Answer with what to do instead.
    parser.add_argument("action", choices=[*actions, "upgrade"], metavar="{"+",".join(actions)+"}")
    parser.add_argument("values", nargs="*")
    parser.add_argument("--volume", type=int, metavar="ID", help="export a collection from this disk instead of the one in use for it")
    parser.add_argument("--disk", type=Path, metavar="FILE", help="export from this disk file alone, without a workspace")
    args = parser.parse_args()
    if args.disk is not None and (args.action != "export" or args.volume is not None):
        parser.error("--disk only applies to export, without --volume")
    if args.volume is not None and args.action != "export":
        parser.error("--volume only applies to export")
    if args.policy and args.action != "create":
        parser.error("--policy only applies to initial placement")
    if args.action in ("migrate", "import", "export") and len(args.values) != 2:
        parser.error("expected two arguments")
    if args.action == "record" and args.values:
        parser.error("record takes no arguments and always asks")
    if args.disk is not None:
        export_alone(args.disk, args.values[0].removeprefix("@"), Path(args.values[1]))
        return
    folder = args.folder
    if args.action == "record":
        from legacy import register  # It uses this module.
        check((folder/"mounts.json").exists(), f"there is no Zosimos workspace at {folder}")
        with exclusive(folder):
            register(folder)
        return
    with exclusive(folder) as lock:
        if args.action == "display":
            programs = {name: name for name in args.values} if args.values else GRID_APPS
            options = ["-machine", "q35,pit=off,hpet=off,i8042=off", "-cpu", "max", "-accel", "tcg", "-smp", "4", "-m", "2G",
                       "-bios", os.environ["OVMF"], "-vga", "none", "-monitor", "none", "-serial", "none", "-net", "none",
                       *GRID_DEVICES]
            launch(folder, display_state(folder), BUILD / "grid-storage.img", {**programs, "block": "block"}, options, lock)
            return
        if args.action == "create":
            policy = json.loads(args.policy.read_text()) if args.policy else {}
            provision(folder, args.values or ["virtio"], policy)
        state = json.loads((folder / "mounts.json").read_text())
        if args.action == "run":
            launch(folder, state, BUILD / "storage.img", APPS, shlex.split(os.environ["QEMU_FLAGS"]), lock)
            return
        if args.action == "import":
            state = settle(folder, state)
        with pairing.workspace(folder, state) as disks:
            maintain(args.action, args.values, folder, state, disks, args.volume)


def maintain(action, values, folder, state, disks, volume=None):
    """Stay with the launcher's rule. Work only on a recognized disk and close it only after success."""
    def names(*ids):
        return [disk["name"] for disk in state["disks"] if disk["id"] in ids]

    if action == "upgrade":
        raise ValueError("this version has no upgrade command. Nothing was changed. "
                         + (disks.advice or "Only disks from before v0.1.0 need converting, and this workspace has none."))
    if action == "import":
        src, dest = Path(values[0]), values[1]
        key = dest.removeprefix("@")
        check("/" in key, "specify the destination name")
        collection = key.split("/")[0]
        check(collection in state["bindings"], "expected a persistent collection")
        disks.require(*names(state["bindings"][collection]))
        volume = bound_volume(folder, state, key)
        check_import(volume, src, key)
        disks.begin()
        import_tree(volume, src, key)
        disks.finish()
    elif action == "migrate":
        collection, target = values[0].removeprefix("@"), int(values[1]) if values[1].isdecimal() else None
        check(collection in state["bindings"] and names(target), "expected a collection such as @projects and the ID of a disk from status")
        migrate(folder, state, collection, target, disks)
    else:
        # Reading changes nothing, so an unrecognized disk stays inspectable.
        for image in disks.images:
            if image.reason:
                print(f"storage: warning, {image.name} is not recognized: {image.reason}", file=sys.stderr)
        if action == "export":
            src, dest = values
            key = src.removeprefix("@")
            export_tree(bound_volume(folder, state, key, whole=False, identity=volume), key, Path(dest))
        else:
            print(json.dumps({key: value for key, value in state.items() if key != "kit"}, indent=2))


if __name__ == "__main__":
    try:
        main()
    except BlockingIOError:
        raise SystemExit("storage: this workspace is already in use") from None
    except (ValueError, OSError) as error:
        raise SystemExit(f"storage: {error}") from None
