"""Provision private QEMU data images, bind collections and migrate offline."""
import argparse
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import shlex
import struct
import subprocess
import tempfile

from bundle import BUILD, make_image
from volume import NAMES, Volume, append, check, create, upgrade_copy

PROFILES = ("virtio", "hdd", "ssd", "nvme-ssd")
WORK = ("nvme-ssd", "ssd", "hdd", "unknown")
BULK = ("hdd", "nvme-ssd", "ssd", "unknown")
APPS = {k:k for k in "init console display shell echo filesystem files block appcheck appstage".split()}

GRID_APPS = {**APPS, "grid": "grid", "grid-view": "grid-view", "keyboard": "keyboard", "appload": "appload"}
GRID_DEVICES = ["-device", "bochs-display,addr=04.0,xres=1920,yres=1080,vgamem=67108864",
                "-device", "virtio-keyboard-pci,disable-legacy=on,addr=09.0"]


def publish(path, state):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as f:
        json.dump(state, f, indent=2)
        f.flush()
        os.fsync(f.fileno())
    os.replace(f.name, path)
    fd = os.open(path.parent, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


@contextmanager
def exclusive(folder):
    folder.mkdir(exist_ok=True)
    with (folder / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield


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


def upgrade(folder, state, target):
    """Caller holds the source lock. Publish no bindings until every copy verifies."""
    check("migration" not in state, "finish migration with the original tools first")
    ids = {d["id"] for d in state["disks"]}
    check(1 <= len(ids) == len(state["disks"]) <= 3 and
          all(state["bindings"][name] in ids for name in NAMES), "invalid inventory")
    check(not os.path.lexists(target), "upgrade requires a new destination folder")
    target.mkdir(mode=0o700)
    with exclusive(target):
        for disk in state["disks"]:
            upgrade_copy(disk_path(folder, disk), disk_path(target, disk), disk["id"])
        publish(target/"mounts.json", state)


def encode_mounts(ids, bindings, regions):
    # Private storage.Mounts v2, one range per data slot in 4 KiB blocks.
    return struct.pack("<21Q", 2, *ids, *bindings, *(value for region in regions for value in region))


def prepare(folder, state, image, programs=APPS, *, binaries=BUILD):
    """Rebuild the immutable boot image. Never initialize an unknown volume."""
    check("migration" not in state, "resume the offline migration first")
    ids, flags = [0, 0, 0], []
    regions = [(0, 0, 0, 0)] * 3
    disks = state["disks"]
    check(1 <= len(disks) <= 3 and len(set(d["id"] for d in disks)) == len(disks),
          "invalid inventory")
    for i, disk in enumerate(disks):
        path = disk_path(folder, disk)
        if not path.exists():
            continue
        check(path.resolve() != image.resolve(), "boot and data image collision")
        volume = Volume(path)
        check(volume.identity == disk["id"], "volume identity mismatch")
        ids[i] = volume.identity
        regions[i] = (volume.blocks, 0, volume.blocks, 3)  # Read and write the provisioned data image.
        device = f"data{i}"
        slot = f"addr={5+i:02x}.0"
        kind = disk["kind"]
        flags += ["-drive", f"if=none,format=raw,id={device},file={path}"]
        if kind == "virtio":
            flags += ["-device", f"virtio-blk-pci,disable-legacy=on,drive={device},{slot}"]
        elif kind in ("ssd", "hdd"):
            rpm = 1 if kind == "ssd" else 7200
            flags += ["-device", f"ich9-ahci,id=sata{i},{slot}", "-device",
                      f"ide-hd,drive={device},bus=sata{i}.0,rotation_rate={rpm},serial={volume.identity}"]
        elif kind == "nvme-ssd":
            flags += ["-device", f"nvme,drive={device},serial={volume.identity},{slot}"]
        else:
            raise ValueError("unknown transport")
    bindings = [state["bindings"][key] for key in NAMES]
    check(set(bindings) <= {d["id"] for d in disks}, "unknown binding")
    make_image(image, programs, mounts=encode_mounts(ids, bindings, regions), binaries=binaries,
               paired=binaries == BUILD / "mvp-paired")
    return flags


def prepare_display(folder, image, programs=GRID_APPS):
    """Caller holds the workspace lock through QEMU exit. Never reset a missing disk."""
    manifest = folder / "mounts.json"
    if not os.path.lexists(manifest):
        check(all(p.name == "lock" for p in folder.iterdir()),
              "missing grid inventory in a nonempty directory; restore mounts.json")
        provision(folder, ["virtio"])
    state = json.loads(manifest.read_text())
    check(len(state["disks"]) == 1, "the graphical profile uses one data volume")
    return GRID_DEVICES + prepare(folder, state, image, programs)


def migrate(folder, state, collection, target, checkpoint=None):
    """Require an offline workspace. Resume by matching already copied entries."""
    path = folder / "mounts.json"
    disks = {d["id"]: d for d in state["disks"]}
    src = Volume(disk_path(folder, disks[state["bindings"][collection]]))
    dst = Volume(disk_path(folder, disks[target]))
    check(src.identity == state["bindings"][collection] and dst.identity == target
          and target != src.identity, "invalid migration volumes")
    src.verify()
    dst.verify()
    job = dict(collection=collection, source=src.identity, generation=src.generation, target=target)
    prefix = collection+"/"
    keys = {k for k in src.paths if k.startswith(prefix)}
    if "migration" in state:
        check(state["migration"] == job, "another migration pending or source changed")
    else:
        check(not any(k.startswith(prefix) for k in dst.paths), "destination must be empty")
        # Check all allocation limits before making the workspace unavailable.
        check(len(dst.entries) + len(keys) <= 256, "too many entries for destination")
        occupied = dst.used.copy()
        for key in sorted(keys):
            need = (src.entries[src.paths[key]][4]+4095)//4096
            if not need:
                continue
            run = 0
            for block in range(dst.blocks):
                run = 0 if block in occupied else run+1
                if run == need:
                    occupied.update(range(block+1-need, block+1))
                    break
            else:
                raise ValueError("insufficient contiguous space for migration")
        state["migration"] = job
        publish(path, state)
    if checkpoint:
        checkpoint("prepared")
    check(all(k in keys for k in dst.paths if k.startswith(prefix)), "unexpected destination data")
    for key in sorted(keys):
        directory = src.entries[src.paths[key]][2]
        data = None if directory else src.read(key)
        if key not in dst.paths:
            dst = append(dst, key, data)
        check(dst.entries[dst.paths[key]][2] == directory and
              (directory or dst.read(key) == data), "destination differs")
        if checkpoint:
            checkpoint(key)
    dst.verify()
    if checkpoint:
        checkpoint("verified")
    state["bindings"][collection] = target
    del state["migration"]
    publish(path, state)
    if checkpoint:
        checkpoint("published")


def bound_volume(folder, state, key):
    check("migration" not in state, "resume the offline migration first")
    collection = key.split("/")[0]
    check(collection in NAMES, "expected a persistent collection")
    identity = state["bindings"][collection]
    disks = [d for d in state["disks"] if d["id"] == identity]
    check(len(disks) == 1, "ambiguous volume")
    v = Volume(disk_path(folder, disks[0]))
    check(v.identity == identity, "volume identity mismatch")
    v.verify()
    return v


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
    parser.add_argument("action", choices=["create", "run", "display", "migrate", "status", "import", "export", "upgrade"])
    parser.add_argument("values", nargs="*")
    args = parser.parse_args()
    if args.policy and args.action != "create":
        parser.error("--policy only applies to initial placement")
    if args.action in ("migrate", "import", "export") and len(args.values) != 2:
        parser.error("expected two arguments")
    if args.action == "upgrade" and len(args.values) != 1:
        parser.error("upgrade requires a new destination folder")
    folder = args.folder
    with exclusive(folder):
        if args.action == "display":
            image = BUILD / "grid-storage.img"
            programs = {name: name for name in args.values} if args.values else GRID_APPS
            devices = prepare_display(folder, image, {**programs, "block": "block"})
            subprocess.run([os.environ["QEMU"], "-machine", "q35,pit=off,hpet=off,i8042=off",
                            "-cpu", "max", "-accel", "tcg", "-smp", "4", "-m", "2G",
                            "-bios", os.environ["OVMF"], "-vga", "none", "-monitor", "none",
                            "-serial", "none", "-net", "none", *devices,
                            "-drive", f"readonly=on,format=raw,if=virtio,file={image}"], check=True)
            return
        if args.action == "create":
            policy = json.loads(args.policy.read_text()) if args.policy else {}
            provision(folder, args.values or ["virtio"], policy)
        state = json.loads((folder / "mounts.json").read_text())
        if args.action == "upgrade":
            upgrade(folder, state, Path(args.values[0]))
        elif args.action == "run":
            image = BUILD / "storage.img"
            devices = prepare(folder, state, image)
            subprocess.run([os.environ["QEMU"], *shlex.split(os.environ["QEMU_FLAGS"]), *devices,
                            "-drive", f"readonly=on,format=raw,if=virtio,file={image}"], check=True)
        elif args.action == "import":
            src, dest = args.values
            key = dest.removeprefix("@")
            check("/" in key, "specify the destination name")
            import_tree(bound_volume(folder, state, key), Path(src), key)
        elif args.action == "export":
            src, dest = args.values
            key = src.removeprefix("@")
            export_tree(bound_volume(folder, state, key), key, Path(dest))
        elif args.action == "migrate":
            name, target = args.values
            migrate(folder, state, name.removeprefix("@"), int(target))
        else:
            print(json.dumps(state, indent=2))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError) as error:
        raise SystemExit(f"storage: {error}") from None
