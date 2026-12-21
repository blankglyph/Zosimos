"""Q35 launcher shared by the source tree and unpacked boot kit."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys


# This file is also the entire kit launcher. Keep profile selection on
# the host and give QEMU exactly one accelerator, with no fallback list.
PROFILES = {"kvm": "host", "tcg": "max"}
GRAPHICAL = "kvm"
FUNCTIONAL = "tcg"
PAIRED = "virtio-gpu-2d"
GPU = "virtio-gpu-pci,disable-legacy=on,addr=08.0,xres=1920,yres=1080"
BOCHS = "bochs-display,addr=04.0,xres=1920,yres=1080,vgamem=67108864"


def paired_display(state):
    # Older Bochs workspaces have no display field. Never interpret an
    # unknown profile as a request for another device.
    if not isinstance(state, dict) or state.get("display", "bochs") not in ("bochs", PAIRED):
        raise ValueError("unknown MVP display profile")
    return state.get("display") == PAIRED


def add_accel(parser, default=None):
    choice = default or "KVM for interactive use and TCG for headless tests"
    parser.add_argument("--accel", choices=PROFILES, default=default,
                        help=f"KVM/host for performance or TCG/max for functional use (default {choice})")


def cpu_flags(accel):
    return ["-cpu", PROFILES[accel], "-accel", accel]


def select_profile(accel):
    # Check device access before provisioning a source workspace. QEMU
    # still makes the final decision about host/CPU compatibility.
    label = f"{accel.upper()}/{PROFILES[accel]}"
    if accel == "kvm":
        try:
            os.close(os.open("/dev/kvm", os.O_RDWR))
        except OSError as error:
            sys.exit(f"KVM requested but /dev/kvm is unavailable ({error.strerror}). "
                     "For functional use choose ACCEL=tcg with Make or --accel tcg with Python.")
        purpose = "performance candidate, visible 60 Hz unverified"
    else:
        purpose = "functional use, no performance guarantee"
    print(f"Zosimos Q35 · {label} · {purpose}", flush=True)


def firmware():
    override = os.environ.get("OVMF")
    candidates = [override] if override else [
        "/usr/share/edk2/x64/OVMF.4m.fd", "/usr/share/edk2/x64/OVMF.fd",
        "/usr/share/OVMF/OVMF.fd", "/usr/share/ovmf/OVMF.fd", "/usr/share/edk2/ovmf/OVMF.fd"]
    for path in candidates:
        if Path(path).is_file():
            return str(Path(path).resolve())
    raise FileNotFoundError("Set OVMF to a combined x64 firmware image")


def graphical_flags(accel):
    # Only the bootstrap CPU runs guest work. Extra TCG threads can
    # remain busy after firmware handoff even at an idle prompt.
    return ["-machine", "q35,pit=off,hpet=off,i8042=off", *cpu_flags(accel),
            "-smp", "1", "-m", "2G", "-bios", firmware(), "-vga", "none", "-monitor", "none",
            "-serial", "none", "-net", "none", "-name", f"Zosimos {accel.upper()}/{PROFILES[accel]}"]


def flags(accel, *, paired=False, headless=False):
    window = []
    if headless:
        window = ["-display", "none"]
    elif paired:
        window = ["-display", "gtk,gl=off,show-menubar=off,zoom-to-fit=off"]
    return [*graphical_flags(accel),
            "-device", GPU if paired else BOCHS,
            "-device", "virtio-keyboard-pci,disable-legacy=on,addr=09.0",
            "-drive", "if=none,format=raw,id=data0,file=volume-0.img",
            "-device", "virtio-blk-pci,disable-legacy=on,drive=data0,addr=05.0",
            "-drive", "readonly=on,format=raw,if=virtio,file=boot.img", *window]


def run(folder, accel):
    paired = paired_display(json.loads((folder / "mounts.json").read_text()))
    if paired:
        print("Paired Virtio-GPU 2D candidate · GTK · physical cadence unverified", flush=True)
    subprocess.run([os.environ.get("QEMU", "qemu-system-x86_64"), *flags(accel, paired=paired)],
                   cwd=folder, check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    add_accel(parser, GRAPHICAL)
    args = parser.parse_args()
    select_profile(args.accel)
    folder = Path(__file__).resolve().parent
    try:
        with (folder / "lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            run(folder, args.accel)
    except BlockingIOError:
        sys.exit("This workspace is already in use.")
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Cannot start Zosimos. {error}")
