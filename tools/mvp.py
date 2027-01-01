"""Create the persistent graphical workspace or a fresh distributable image pair."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile

import pairing
from bundle import BUILD
from mvp_vm import (GRAPHICAL, PAIRED, CloseFailed, Stopped, add_accel, add_frontend,
                    frontend_for, paired_display, run, select_profile)
from provision import SUMS, settle
from storage import GRID_APPS, create_inventory, exclusive, prepare, publish
from volume import PAGE, SECOND, Volume, append, check

ARCHIVE = BUILD / "zosimos-mvp.zip"
PRESENTER = BUILD / "presenter-interactive"
GTK = BUILD / "presenter-gtk"
PAIRED_BUILD = BUILD / "mvp-paired"
# Keep the archive allowlist explicit. Never walk a developer's directory.
NOTICES = ("LICENSE", "LICENSING.md", "user/console/font-license.txt",
           "LICENSES/Apache-2.0.txt", "LICENSES/Host.txt", "LICENSES/LGPL-2.1.txt",
           "LICENSES/MIT.txt", "LICENSES/Odin.txt", "LICENSES/Unicode-3.0.txt",
           "LICENSES/compiler-rt.txt")


def prepare_workspace(folder, *, paired=False, template=False):
    # Only provision a new, empty folder. Boot metadata identifies this
    # particular disk. Never seed over an existing user's downloads.
    manifest = folder / "mounts.json"
    disk = folder / "volume-0.img"
    if not os.path.lexists(manifest):
        check(all(p.name == "lock" for p in folder.iterdir()), "expected an empty MVP workspace")
        package = ((PAIRED_BUILD if paired else BUILD) / "greet.pkg").read_bytes()
        state = create_inventory(folder, ["virtio"])
        if paired:
            state["display"] = PAIRED
        volume = append(Volume(disk), "downloads/greet.pkg", package)
        volume.verify()
        check(volume.read("downloads/greet.pkg") == package, "package transfer failed")
        if template:
            # Every extracted copy starts with the same identity. This digest lets
            # the first program that writes tell an unused disk and replace it.
            state["disks"][0]["template"] = sha256(disk.read_bytes()).hexdigest()
        # Never expose an unfinished paired workspace as a legacy Bochs kit.
        pairing.pair(folder, state)
        publish(manifest, state)
    else:
        state = json.loads(manifest.read_text())
        check(paired_display(state) == paired, "wrong MVP display profile, use a separate workspace")
        disks = state["disks"]
        check(len(disks) == 1 and disks[0]["kind"] == "virtio" and disks[0]["name"] == disk.name,
              "expected the single MVP Virtio disk")
        state = settle(folder, state)
        check(disk.is_file() and not disk.is_symlink(), "missing data disk, restore the original workspace")
    # Build on the same filesystem so replacing the boot image is atomic.
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        candidate = Path(tmp) / "boot.img"
        with pairing.workspace(folder, state) as disks:
            prepare(folder, state, candidate, GRID_APPS, binaries=PAIRED_BUILD if paired else BUILD / "mvp",
                    images=disks.images)
        candidate.replace(folder / "boot.img")


def places(folder, state):
    """Name every byte of a new kit that depends on its identity. A copy fills in its own without any build tool."""
    disk, raw = state["disks"][0], (folder/"boot.img").read_bytes()
    bundle = subprocess.run(["mcopy", "-i", folder/"boot.img", "::/BOOT.TAR", "-"], capture_output=True, check=True).stdout

    def every(part, data=raw, step=1):
        at, found = data.find(part), []
        while at >= 0:
            found += [at] if at % step == 0 else []
            at = data.find(part, at+1)
        return found

    starts, size = every(bundle), len(bundle)
    checks = every(SUMS["crc32"](bundle)+bytes(508), step=512)  # Alone in the first sector of its file.
    pins = every(SUMS["sha256"](bundle))
    check((len(starts), len(checks), len(pins)) == (2, 2, 1), "unexpected boot image layout")
    ids, serials = (every(part, bundle) for part in (disk["id"].to_bytes(8, "little"), disk["serial"].encode()))
    roots = [block*PAGE for block in (0, 1, SECOND, SECOND+1)]
    return dict(id=disk["id"], serial=disk["serial"],
                disk=dict(id=[root+8 for root in roots], serial=[], sums=[("fnv64", root, PAGE-8, root+PAGE-8) for root in roots]),
                boot=dict(sha256=sha256(raw).hexdigest(), id=[start+at for start in starts for at in ids],
                          serial=[start+at for start in starts for at in serials],
                          sums=[*(("crc32", start, size, at) for start, at in zip(starts, checks)), ("sha256", starts[0], size, pins[0])]))


def archive():
    # Never package a persistent workspace or any user's files.
    target = ARCHIVE
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        folder = Path(tmp)
        with exclusive(folder):
            prepare_workspace(folder, paired=True, template=True)
            state = json.loads((folder/"mounts.json").read_text())
            publish(folder/"mounts.json", state | dict(kit=places(folder, state)))
            candidate = folder / target.name
            with zipfile.ZipFile(candidate, "w", zipfile.ZIP_DEFLATED) as kit:
                for name in ("boot.img", "volume-0.img", "mounts.json"):
                    kit.write(folder / name, name)
                kit.write("tools/mvp_vm.py", "run.py")
                kit.write("tools/interactive.py", "interactive.py")
                kit.write("tools/pairing.py", "pairing.py")
                kit.write("tools/provision.py", "provision.py")
                kit.write("tools/release.py", "release.py")
                kit.write(PRESENTER, PRESENTER.name)
                kit.write(GTK, GTK.name)
                kit.write("docs/guides/getting-started.md", "README.md")
                for name in NOTICES:
                    kit.write(name, name)
            candidate.replace(target)
    print(f"Created {target}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("image", "run"))
    parser.add_argument("folder", nargs="?", type=Path)
    parser.add_argument("--bochs", action="store_true", help="open a legacy Bochs workspace")
    add_frontend(parser)
    add_accel(parser, GRAPHICAL)
    args = parser.parse_args()
    if args.action == "image":
        if args.bochs or args.frontend or args.folder or args.controller != "virtio":
            parser.error("the kit always includes both windows and both controllers for the paired guest")
        archive()
    elif args.folder is None:
        parser.error("run requires a workspace folder")
    else:
        select_profile(args.accel)
        try:
            if args.bochs and args.frontend:
                parser.error("legacy Bochs uses the QEMU default window")
            frontend = None if args.bochs else frontend_for(args.accel, args.frontend)
            args.folder.mkdir(mode=0o700, exist_ok=True)
            with exclusive(args.folder) as lock:
                prepare_workspace(args.folder, paired=not args.bochs)
                binary = {"vulkan": PRESENTER, "gtk": GTK}.get(frontend)
                run(args.folder, args.accel, frontend=frontend, binary=binary, bochs=args.bochs, lock=lock, controller=args.controller)
        except BlockingIOError:
            parser.error("This workspace is already in use.")
        except CloseFailed as error:
            parser.exit(2, f"{error}\n")
        except Stopped as error:
            parser.exit(1, f"{error}\n")
        except (OSError, ValueError, RuntimeError, KeyError, TypeError, IndexError, subprocess.CalledProcessError) as error:
            parser.error(f"Cannot start Zosimos. {error}")
