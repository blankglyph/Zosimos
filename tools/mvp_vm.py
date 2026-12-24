"""Q35 launcher shared by the source tree and unpacked boot kit."""
import argparse
from contextlib import contextmanager, nullcontext
import fcntl
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import threading
import time


# Keep accelerator and frontend selection on the host. Never silently
# change the requested execution profile or retry a failed launch.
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
        purpose = "hardware virtualization"
    else:
        purpose = "functional use, no performance guarantee"
    print(f"Zosimos Q35 · {label} · {purpose}", flush=True)
    print("Diagnostic VM · trusted devices and drivers only · no DMA isolation", flush=True)


# Private paired Q35 codes from shared/abi/boot_status.odin. No guest
# strings reach the terminal or the optional host dialog.
ADMITTED = 0xba
PROGRESS = {None: "firmware", 0xb0: "UEFI loader", 0xb3: "kernel startup", 0xb6: "device admission",
            ADMITTED: "first focused prompt"}
INTERACTIVE = 0xbd
FAILURES = {
    0xc2: "Both boot sets failed verification. Restore the complete paired boot image for this workspace.",
    0xb1: "The CPU lacks NX protection. Use a CPU profile with NX enabled.",
    0xb2: "The loader refused this boot. Check available low memory, the boot image and combined x64 OVMF firmware.",
    0xc5: "The complete PCI configuration range is missing. Check the Q35 firmware and ACPI MCFG table.",
    0xc6: "The PCI root disagrees with the firmware configuration range. Check the Q35 machine and firmware.",
    0xc7: "The kernel refused the memory layout or loader version. Check low RAM and the paired boot image.",
    0xc8: "No live approved selection for a required driver. Check the sealed boot kit and coordinator status.",
    0xb4: "Clock calibration failed. Check Q35, ACPI and OVMF. Retry with less host load.",
    0xb5: "The timer wakeup check failed. Check local APIC interrupts and the CPU profile.",
    0xb7: "Display setup failed. Check the Virtio GPU and its interrupt route.",
    0xb8: "The display missed the two-second startup deadline. Check GPU interrupts and host load.",
    0xb9: "Keyboard setup failed. Check the Virtio keyboard and its interrupt route.",
    0xbc: "Incompatible CPU or inherited processor state. Check the QEMU CPU profile and x64 OVMF firmware.",
    0xbb: "An essential guest service stopped. Check that the boot files belong to the same build.",
    0xbe: "The display stopped before the first prompt. Do not type commands into a blank or frozen window.",
    0xbf: "The keyboard stopped before the first prompt. Check the Virtio keyboard.",
    0xce: "There is not enough usable memory for the desktop, its drivers and required services. "
          "Start the VM with 2 GiB of RAM, the standard size.",
    0xc0: "The desktop stopped before the first prompt. Check the guest window for recovery instructions.",
}


STORAGE_NOTICES = {
    0xc3: "Check the boot source, coordinator and data disk.",
    0xc9: "No eligible data controller was found. Connect the paired data disk.",
    0xca: "More than one data controller matched. Connect only the paired data disk.",
    0xcb: "The boot source could not be verified. Start from the original paired boot image.",
    0xcd: "There was not enough free memory to start the disk service. Start the VM with 2 GiB of RAM.",
    0xcc: "The selected storage path did not become ready. Check the data controller and driver.",
}


def show_notice(message):
    print(message, file=sys.stderr, flush=True)
    if os.environ.get("DISPLAY"):
        # Keep the QEMU monitor responsive while the user reads the dialog.
        # Isolated mode excludes the workspace from the helper's import path.
        try:
            return subprocess.Popen([sys.executable, "-I", "-c",
                                     "import sys, tkinter.messagebox as box; "
                                     "box.showerror('Zosimos', sys.argv[1])", message],
                                    stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except OSError:
            pass


def watch_boot(stream, stop, notify, timeout, observe):
    dialog = None

    def replace(message=None):
        nonlocal dialog
        if dialog is not None and dialog.poll() is None:
            dialog.kill()
            dialog.wait()
        dialog = notify(message) if message else None

    try:
        read_stages(stream, stop, replace, timeout, observe)
    finally:
        replace()


def read_stages(stream, stop, notify, timeout, observe):
    stage, deadline = None, time.monotonic() + timeout
    warned = False
    while True:
        wait = None if deadline is None else max(0, deadline - time.monotonic())
        ready, _, _ = select.select([stream, stop], [], [], wait)
        if not ready:
            notify(f"Zosimos is still waiting for startup confirmation ({PROGRESS[stage]}). "
                   "The VM may be slow or paused. Check the window and launcher output. "
                   "Do not assume it is safe to power off.")
            deadline, warned = None, True
        if stream in ready:
            for code in os.read(stream, 256):
                if observe:
                    observe(code)
                if code in PROGRESS:
                    if code == 0xb0:
                        notify()
                    stage = code
                    if code == 0xb0 or not warned:
                        deadline, warned = time.monotonic() + timeout, False
                elif code == INTERACTIVE and stage == ADMITTED:
                    notify()
                    if warned:
                        print("Zosimos confirmed the first focused prompt.", flush=True)
                    stage = None
                    deadline, warned = None, False
                elif code == 0xc1:
                    print("Zosimos used the recovery copy. Restore the paired boot image before the next boot.",
                          file=sys.stderr, flush=True)
                elif code in STORAGE_NOTICES:
                    print(f"Zosimos kept persistent storage offline ({code:02X}). {STORAGE_NOTICES[code]} "
                          "@temporary work is lost at shutdown.", file=sys.stderr, flush=True)
                elif code == 0xc4:
                    print("Zosimos hardware coordinator stopped. New attachments are disabled. "
                          "Save accessible work and check the boot kit.", file=sys.stderr, flush=True)
                elif code in FAILURES:
                    stage = None
                    notify(f"Zosimos Q35 ({code:02X}) · {FAILURES[code]} "
                           "Keep the data disk and report this code. The launcher will not restart the VM. "
                           "Ctrl+C forces an exit and can lose unsaved work.")
                    deadline = None
        if stop in ready:
            return


@contextmanager
def boot_channel(notify=show_notice, timeout=30, observe=None):
    # One private pipe for the lifetime of this VM, including guest resets
    # and presenter reconnects. Block after the startup outcome, with no poll.
    with tempfile.TemporaryDirectory(prefix="zosimos-") as tmp:
        path = Path(tmp).resolve() / "boot"
        for suffix in (".in", ".out"):
            os.mkfifo(path.with_suffix(suffix))
        reader, writer = os.pipe()
        with os.fdopen(reader, "rb") as stop, os.fdopen(writer, "wb", buffering=0) as signal, \
                path.with_suffix(".out").open("r+b", buffering=0) as stream:
            thread = threading.Thread(target=watch_boot, args=(stream.fileno(), stop.fileno(), notify, timeout, observe))
            thread.start()
            try:
                yield ["-chardev", f"pipe,id=bootstatus,path={str(path).replace(',', ',,')}",
                       "-device", "isa-debugcon,chardev=bootstatus,iobase=0xe9"]
            finally:
                signal.write(b"x")
                thread.join()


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


def add_frontend(parser):
    parser.add_argument("--frontend", choices=("vulkan", "gtk"),
                        help="host window (default Vulkan on KVM, GTK on TCG)")


def frontend_for(accel, choice):
    if accel == FUNCTIONAL and choice == "vulkan":
        raise ValueError("TCG uses GTK. Choose KVM for Vulkan.")
    return choice or ("vulkan" if accel == GRAPHICAL else "gtk")


def run(folder, accel, *, frontend=None, binary=None, bochs=False):
    paired = paired_display(json.loads((folder / "mounts.json").read_text()))
    if paired == bochs:
        raise ValueError("wrong MVP display profile, restore the original workspace")
    profile = flags(accel, paired=paired)
    with boot_channel() if paired else nullcontext([]) as channel:
        launch(folder, accel, paired, [*channel, *profile], frontend, binary)


def launch(folder, accel, paired, profile, frontend, binary):
    if paired:
        if frontend_for(accel, frontend) == "vulkan":
            # Always use the presenter beside the kit launcher or the one
            # supplied by the source build. Never search the workspace or PATH.
            if binary is None:
                binary = Path(__file__).resolve().with_name("presenter-interactive")
            try:
                if not binary.is_file() or binary.is_symlink():
                    raise ValueError(f"Missing or invalid presenter at {binary}")
                if not os.access(binary, os.X_OK):
                    raise ValueError(f"Enable execution with chmod u+x '{binary}'")
                import interactive
                interactive.run(folder, profile, binary)
            except (ImportError, OSError, RuntimeError, ValueError, AssertionError,
                    EOFError, subprocess.CalledProcessError) as exc:
                raise RuntimeError(f"Vulkan session failed. {exc}. "
                                   "For GTK use --frontend gtk or make run-mvp FRONTEND=gtk.") from exc
            return
        print("Paired Virtio-GPU 2D · GTK compatibility · no performance guarantee", flush=True)
    subprocess.run([os.environ.get("QEMU", "qemu-system-x86_64"), *profile], cwd=folder, check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    add_accel(parser, GRAPHICAL)
    add_frontend(parser)
    args = parser.parse_args()
    select_profile(args.accel)
    folder = Path(__file__).resolve().parent
    try:
        with (folder / "lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            run(folder, args.accel, frontend=args.frontend)
    except BlockingIOError:
        sys.exit("This workspace is already in use.")
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as error:
        sys.exit(f"Cannot start Zosimos. {error}")
