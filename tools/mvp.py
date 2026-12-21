"""Create the persistent graphical workspace or a fresh distributable image pair."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile

from bundle import BUILD
from mvp_vm import GRAPHICAL, PAIRED, add_accel, add_frontend, frontend_for, paired_display, run, select_profile
from storage import GRID_APPS, create_inventory, exclusive, prepare, publish
from volume import Volume, append, check

ARCHIVE = BUILD / "zosimos-mvp.zip"
PRESENTER = BUILD / "presenter-interactive"
PAIRED_BUILD = BUILD / "mvp-paired"


def prepare_workspace(folder, *, paired=False):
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
        # Never expose an unfinished paired workspace as a legacy Bochs kit.
        publish(manifest, state)
    else:
        state = json.loads(manifest.read_text())
        check(paired_display(state) == paired, "wrong MVP display profile, use a separate workspace")
        disks = state["disks"]
        check(len(disks) == 1 and disks[0]["kind"] == "virtio" and disks[0]["name"] == disk.name,
              "expected the single MVP Virtio disk")
        check(disk.is_file() and not disk.is_symlink(), "missing data disk, restore the original workspace")
    # Build on the same filesystem so replacing the boot image is atomic.
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        candidate = Path(tmp) / "boot.img"
        prepare(folder, state, candidate, GRID_APPS, binaries=PAIRED_BUILD if paired else BUILD / "mvp")
        candidate.replace(folder / "boot.img")


def archive():
    # Never package a persistent workspace or any user's files.
    target = ARCHIVE
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        folder = Path(tmp)
        with exclusive(folder):
            prepare_workspace(folder, paired=True)
            candidate = folder / target.name
            with zipfile.ZipFile(candidate, "w", zipfile.ZIP_DEFLATED) as kit:
                for name in ("boot.img", "volume-0.img", "mounts.json"):
                    kit.write(folder / name, name)
                kit.write("tools/mvp_vm.py", "run.py")
                kit.write("tools/interactive.py", "interactive.py")
                kit.write(PRESENTER, PRESENTER.name)
                kit.write("docs/guides/getting-started.md", "README.md")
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
        if args.bochs or args.frontend or args.folder:
            parser.error("the kit always includes both windows for the paired guest")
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
            with exclusive(args.folder):
                prepare_workspace(args.folder, paired=not args.bochs)
                run(args.folder, args.accel, frontend=frontend, binary=PRESENTER, bochs=args.bochs)
        except BlockingIOError:
            parser.error("This workspace is already in use.")
        except (OSError, ValueError, RuntimeError, KeyError, TypeError, IndexError, subprocess.CalledProcessError) as error:
            parser.error(f"Cannot start Zosimos. {error}")
