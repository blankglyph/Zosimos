"""Q35 launcher shared by the source tree and unpacked boot kit."""
import argparse
from contextlib import contextmanager, nullcontext
import fcntl
import json
import os
from pathlib import Path
import select
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time

import pairing
import provision
import release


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
    say(f"Zosimos Q35 · {label} · {purpose}", stdout=True)
    say("Diagnostic VM · trusted devices and drivers only · no DMA isolation", stdout=True)


# Private paired Q35 codes from shared/abi/boot_status.odin. No guest
# strings reach the terminal or the optional host dialog.
ADMITTED = 0xba
PROGRESS = {None: "firmware", 0xb0: "UEFI loader", 0xb3: "kernel startup", 0xb6: "device admission",
            ADMITTED: "first focused prompt"}
INTERACTIVE = 0xbd
OUTPUT_STOPPED = 0xd5
LOADER, RESTART, ESSENTIAL = 0xb0, 0xd4, 0xbb
PANIC, EXCEPTION = 0xd6, 0xd7
UNEXPECTED_BOOT = 256  # Host observation only. No guest byte has this value.
STOP_CAUSES = {
    PANIC: "Zosimos stopped after a kernel panic.",
    EXCEPTION: "Zosimos stopped after a fatal kernel exception.",
    ESSENTIAL: "Zosimos stopped because an essential service failed.",
    UNEXPECTED_BOOT: "Zosimos restarted unexpectedly. The previous session ended without a confirmed restart.",
}
RECOVERY = ("The last picture is stale. A pending save may not have completed. "
            "Close the window to end this session. Start Zosimos manually and check your files. "
            "If the disk is offline, check storage and confirm the correct disk with storage use.")
OUTPUT_WARNING = ("The Zosimos display stopped. The last picture is stale and input is disabled. "
                  "Work can continue without a picture. A save may still be in progress. "
                  "Forcing an exit can lose unsaved work.")
# The kernel reports these specific boot diagnoses before halting.
STARTUP_HALTS = (0xb4, 0xb5, 0xc5, 0xc6, 0xc7)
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
    0xca: "More than one attached disk could be this workspace's, or one could not be checked. Connect only the paired data disk.",
    0xcb: "The boot source could not be verified. Start from the original paired boot image.",
    0xcd: "There was not enough free memory to start the disk service. Start the VM with 2 GiB of RAM.",
    0xcf: "The attached disk is not confirmed as the latest one of this workspace. It was not changed. "
          "To look at it and decide, type storage use in the Zosimos terminal.",
    0xcc: "The selected storage path did not become ready. Check the data controller and driver.",
}


# Without a recorded size and serial the guest has nothing to check a disk against, so storage use cannot offer it.
UNRECORDED = "This workspace has no complete record of its disk, so Zosimos does not use it. It was not changed. "


ELSEWHERE = ("{} belongs to another Zosimos installation, so this one does not use it. It was not changed. "
             "Put this workspace's own disk back, or restore its whole folder from one backup.")


RELEASE_NOTICES = {
    release.RELEASED: "You confirmed {} in Zosimos. Saves now change that file until this Zosimos session ends.",
    release.CHANGED: "{} changed outside this VM, so it stays offline and protected. Shut down and start again to look at it.",
    release.REFUSED: "Zosimos asked to use a disk that this launcher cannot unlock. It stays offline and protected.",
    release.UNCERTAIN: "Unlocking {} did not finish. Zosimos keeps it offline and was not told to use it. "
                       "Shut down and start again before you retry.",
}


def say(message, *, stdout=False):
    # Losing the terminal must not skip a dialog, later status bytes or disk cleanup.
    stream = sys.stdout if stdout else sys.stderr
    if stream is None:
        return
    try:
        print(message, file=stream, flush=True)
    except (OSError, ValueError):  # Closed text streams raise ValueError.
        pass


def show_notice(message):
    say(message)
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


def watch_boot(stream, stop, notify, timeout, observe, unlock, unrecorded):
    dialog = None

    def replace(message=None):
        nonlocal dialog
        if dialog is not None and dialog.poll() is None:
            dialog.kill()
            dialog.wait()
        dialog = notify(message) if message else None

    try:
        read_stages(stream, stop, replace, timeout, observe, unlock, unrecorded)
    finally:
        replace()


KEEP_NOTICES = {
    (release.KEEP, release.DONE): "You asked to keep {}. It becomes this workspace's disk after Zosimos shuts down or restarts by itself.",
    (release.UNDO, release.DONE): "{} will not be kept. The next start asks about it again.",
}


class OutputWatch:
    """Two persistent notifications. A stopped session overrides display loss."""
    def __init__(self, output, terminal):
        self.output = output
        self.terminal = terminal
        self.reason = None
        self.pause_keyboard_vm = None

    def fileno(self):
        return self.output.fileno()


@contextmanager
def output_watch(stages):
    # The first pipe wakes a blocked presenter or reconnect listener. A
    # presenter already showing display loss waits on the second channel.
    # Neither consumes the signals. Reattachments see the same state.
    reader, writer = os.pipe()
    with os.fdopen(reader, "rb") as output, os.fdopen(writer, "wb", buffering=0) as signal:
        seen, send = socket.socketpair()
        with seen, send:
            watch = OutputWatch(output, seen)

            def observe(code):
                stopped = code in STOP_CAUSES or code in release.LEGACY_REQUESTS or code in STARTUP_HALTS
                if stopped and watch.reason is None:
                    watch.reason = code
                    # A reset, unlike a halted CPU, leaves a new guest running.
                    # Contain it before showing the notice to the user.
                    if watch.pause_keyboard_vm and (code == UNEXPECTED_BOOT or code in release.LEGACY_REQUESTS):
                        watch.pause_keyboard_vm()
                    send.sendall(bytes([LOADER if code == UNEXPECTED_BOOT else code]))
                if (stopped or code == OUTPUT_STOPPED) and OUTPUT_STOPPED not in stages:
                    signal.write(b"x")
                stages.append(LOADER if code == UNEXPECTED_BOOT else code)

            yield watch, observe


def answer_request(unlock, kind, frame):
    if kind == release.REQUEST:
        drive, result = unlock.answer(frame)
        if drive and unlock.problem:
            say(f"{drive.image.name} was not unlocked, because {unlock.problem}. It stays offline and protected. "
                + ("Shut down and start again before you retry." if unlock.broken else "Once that is solved, type storage use again."))
        else:
            say(RELEASE_NOTICES[result].format(drive.image.name if drive else "a disk"))
        return
    drive, verb, result = unlock.answer_keep(frame)
    if result == release.NO_RECORD:
        say(f"{drive.image.name} cannot become this workspace's disk, because "
            + ("the workspace record is unreadable." if drive.image.identity else "this filesystem gives files no lasting identity."))
    elif result == release.CHANGED:
        say(f"{drive.image.name} was moved, replaced or resized outside this VM, so it cannot become this workspace's disk.")
    elif notice := KEEP_NOTICES.get((verb, result)):
        say(notice.format(drive.image.name))


def read_stages(stream, stop, notify, timeout, observe, unlock=None, unrecorded=None):
    stage, deadline = None, time.monotonic() + timeout
    warned = False
    kind, request = None, None
    live = restarting = terminal = False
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
                if terminal:
                    continue  # Drain the VM without clearing a warning or authorizing more work.
                if request is not None:
                    if code < 16:
                        request.append(code)
                        if len(request) == 2 * release.SIZES[kind]:
                            frame = bytes(lo | hi << 4 for lo, hi in zip(request[::2], request[1::2]))
                            answer_request(unlock, kind, frame)
                            request = None
                        continue
                    # Interrupted or malformed. Never let a control byte
                    # finish a request, even at the final half-byte.
                    request = None
                if code == LOADER:
                    if live and not restarting:
                        code = UNEXPECTED_BOOT
                    live = False
                restarting = code == RESTART
                if observe:
                    observe(code)
                if code in release.LEGACY_REQUESTS:
                    notify("Incompatible disk request. Close this session and use the launcher supplied with the boot kit.")
                    terminal = True
                    deadline = None
                    continue
                if code in STOP_CAUSES or code in STARTUP_HALTS:
                    terminal = True
                    deadline = None
                    if code in STARTUP_HALTS or (code == ESSENTIAL and not live):
                        notify(f"Zosimos Q35 ({code:02X}) · {FAILURES[code]} Close the window and keep the data disk.")
                    else:
                        notify(f"{STOP_CAUSES[code]} {RECOVERY}")
                    continue
                if code in release.SIZES and unlock:
                    kind, request = code, bytearray()
                    continue
                if code in PROGRESS:
                    if code == 0xb0:
                        notify()
                    stage = code
                    if code == 0xb0 or not warned:
                        deadline, warned = time.monotonic() + timeout, False
                elif code == INTERACTIVE and stage == ADMITTED:
                    live = True
                    notify()
                    if warned:
                        say("Zosimos confirmed the first focused prompt.", stdout=True)
                    stage = None
                    deadline, warned = None, False
                elif code == OUTPUT_STOPPED:
                    notify(OUTPUT_WARNING)
                elif code == 0xc1:
                    say("Zosimos used the recovery copy. Restore the paired boot image before the next boot.")
                elif code in STORAGE_NOTICES:
                    text = unrecorded if code == 0xcf and unrecorded else STORAGE_NOTICES[code]
                    say(f"Zosimos kept persistent storage offline ({code:02X}). {text} "
                        "@temporary work is lost at shutdown.")
                elif code == 0xc4:
                    say("Zosimos hardware coordinator stopped. New attachments are disabled. "
                        "Save accessible work and check the boot kit.")
                elif code in FAILURES:
                    stage = None
                    notify(f"Zosimos Q35 ({code:02X}) · {FAILURES[code]} "
                           "Keep the data disk and report this code. The launcher will not restart the VM. "
                           "Ctrl+C forces an exit and can lose unsaved work.")
                    deadline = None
        elif stop in ready:
            return  # The VM is gone and its last words are read.


@contextmanager
def boot_channel(notify=show_notice, timeout=30, observe=None, unlock=None, unrecorded=None):
    # One private pipe for the lifetime of this VM, including guest resets
    # and presenter reconnects. Block after the startup outcome, with no poll.
    with tempfile.TemporaryDirectory(prefix="zosimos-") as tmp:
        path = Path(tmp).resolve() / "boot"
        for suffix in (".in", ".out"):
            os.mkfifo(path.with_suffix(suffix))
        reader, writer = os.pipe()
        with os.fdopen(reader, "rb") as stop, os.fdopen(writer, "wb", buffering=0) as signal, \
                path.with_suffix(".out").open("r+b", buffering=0) as stream:
            thread = threading.Thread(target=watch_boot, args=(stream.fileno(), stop.fileno(), notify, timeout, observe, unlock, unrecorded))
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


def attachment(image):
    # The guest refuses an unrecognized disk before reading it. QEMU also opens
    # that file read-only and would discard any write, so it cannot change until
    # a person confirms it. See release.py.
    return f"/proc/self/fd/{image.fd}"+(",snapshot=on" if image.reason else "")


# The data disk's controller, always at slot 5. Everyone gets Virtio unless they ask for the other one.
# Port 1 and not 0 lets a disk that someone adds sit on either side.
CONTROLLERS = ("virtio", "sata")
SATA_PORT = 1


def data_place(controller):
    """How Zosimos names this disk when it asks the launcher about it."""
    return release.pci_address(5), release.sata_place(SATA_PORT) if controller == "sata" else 0


def data_disk(image=None, controller="virtio"):
    """Without a recognized or refused image the disk carries no serial, so the guest keeps it offline."""
    if image is None:
        file, serial = "volume-0.img", ""
    else:
        # Attach the file that was checked, whatever its name leads to by now.
        file = attachment(image)
        serial = f",serial={image.serial}"
    drive = ["-drive", f"if=none,format=raw,id=data0,file={file}"]
    if controller == "sata":
        return [*drive, "-device", "ich9-ahci,id=sata,addr=05.0", "-device", f"ide-hd,bus=sata.{SATA_PORT},drive=data0{serial}"]
    return [*drive, "-device", f"virtio-blk-pci,disable-legacy=on,drive=data0{serial},addr=05.0"]


def paired_inputs(*, pointing=True):
    # The two reserve roles are designated by the port and slot labels,
    # independent of bus numbering and the addresses used for this layout.
    pointers = [
        "-device", "virtio-tablet-pci,disable-legacy=on,addr=15.0",
        "-device", "pcie-root-port,id=pointing,port=70,slot=70,chassis=70,hotplug=off,addr=16.0",
        "-device", "virtio-tablet-pci,disable-legacy=on,bus=pointing,addr=00.0",
    ] if pointing else []
    return [*pointers,
        "-device", "pcie-root-port,id=keys,port=71,slot=71,chassis=71,hotplug=off,addr=17.0",
        "-device", "virtio-keyboard-pci,disable-legacy=on,bus=keys,addr=00.0",
    ]


def flags(accel, *, paired=False, headless=False, image=None, controller="virtio", pointing=True):
    window = []
    if headless:
        window = ["-display", "none"]
    elif paired:
        window = ["-display", "gtk,gl=off,show-menubar=off,zoom-to-fit=off"]
    return [*graphical_flags(accel),
            "-device", GPU if paired else BOCHS,
            "-device", "virtio-keyboard-pci,disable-legacy=on,addr=09.0",
            *(paired_inputs(pointing=pointing) if paired else []),
            *(data_disk(image, controller) if image is None or image.fd is not None else []),
            "-drive", "readonly=on,format=raw,if=virtio,file=boot.img", *window]


def add_frontend(parser):
    parser.add_argument("--frontend", choices=("vulkan", "gtk", "qemu-gtk"),
                        help="host window (default Vulkan on KVM, GTK on TCG, qemu-gtk for keyboard only)")
    parser.add_argument("--controller", choices=CONTROLLERS, default=CONTROLLERS[0],
                        help="controller that Zosimos sees for the data disk (default virtio). The disk itself is the same")


def frontend_for(accel, choice):
    if accel == FUNCTIONAL and choice == "vulkan":
        raise ValueError("TCG uses GTK. Choose KVM for Vulkan.")
    return choice or ("vulkan" if accel == GRAPHICAL else "gtk")


def run(folder, accel, *, frontend=None, binary=None, bochs=False, lock=None, controller="virtio"):
    """The caller holds the workspace lock. QEMU inherits it, so a VM that outlives
    this launcher still keeps every other launcher and offline tool out."""
    state = json.loads((folder / "mounts.json").read_text())
    paired = paired_display(state)
    if paired == bochs:
        raise ValueError("wrong MVP display profile, restore the original workspace")
    if bochs and controller != "virtio":
        raise ValueError("the Bochs display works only with a Virtio data disk")
    if len(state["disks"]) != 1 or state["disks"][0]["name"] != "volume-0.img":
        raise ValueError("expected the single data disk volume-0.img")
    selected = frontend_for(accel, frontend) if paired else None
    if selected in ("vulkan", "gtk"):
        # Always use the presenter beside the kit launcher or the one
        # supplied by the source build. Never search the workspace or PATH.
        name = "presenter-gtk" if selected == "gtk" else "presenter-interactive"
        binary = binary or Path(__file__).resolve().with_name(name)
        title, advice = window_help(binary)
        if not binary.is_file() or binary.is_symlink():
            raise RuntimeError(f"{title} session failed. Missing or invalid presenter at {binary}. {advice}")
        if not os.access(binary, os.X_OK):
            raise RuntimeError(f"{title} session failed. Enable execution with chmod u+x '{binary}'. {advice}")
    else:
        binary = None
    # Find every ordinary setup fault first. From begin() on, only a VM that
    # exits successfully leaves its disk recognized for the next start.
    qemu = os.environ.get("QEMU", "qemu-system-x86_64")
    if shutil.which(qemu) is None:
        raise FileNotFoundError(f"QEMU was not found at {qemu}")
    firmware()
    state = provision.settle(folder, state)
    foreign = provision.restore(folder, state)
    # A choice lasts for one boot. Look at the workspace again from the start.
    while again := session(folder, state, accel, qemu, paired, binary, lock, foreign, controller):
        say(again, stdout=True)


def session(folder, state, accel, qemu, paired, binary, lock, foreign=None, controller="virtio"):
    """Run one VM. If Zosimos rebooted and needs a new one, return what to tell the person."""
    with pairing.workspace(folder, state) as disks:
        disks.report()
        image, = disks.images
        unrecorded = None if all(state["disks"][0].get(k) for k in ("serial", "blocks")) else UNRECORDED+(
            "The record command above can change that." if disks.command else disks.advice or f"{pairing.RESTORE}.")
        if not (unrecorded or foreign) and image.fd is not None and pairing.elsewhere(image.fd, state["disks"][0]["id"]):
            foreign = ELSEWHERE.format(image.name)
        # QEMU's own GTK widget cannot certify loss of pointer ownership.
        profile = flags(accel, paired=paired, image=image, controller=controller, pointing=binary is not None)
        keep = tuple(fd for fd in (image.fd, lock and lock.fileno()) if fd is not None)
        # Only a protected disk gets the release monitor and answer port.
        locked = paired and image.reason and image.fd is not None
        drives = {data_place(controller): release.Drive("data0", image, state["disks"][0].get("blocks"))} if locked else {}
        with release.Release(drives, disks.renew) if locked else nullcontext() as unlock:
            extra, private = (unlock.flags, unlock.fds) if unlock else ([], ())
            finished = clean = kept = False
            stages, reason = [], None
            try:
                with output_watch(stages) as (watch, observe), \
                        (boot_channel(observe=observe, unlock=unlock, unrecorded=unrecorded or foreign)
                         if paired else nullcontext([])) as channel:
                    disks.begin()
                    finished = launch(folder, qemu, paired, [*channel, *extra, *profile], binary,
                                      (*keep, *private), watch=watch)
                # Drain the last status before trusting even a zero exit.
                reason = unlock and unlock.finish()
                clean = finished and bool(stages) and release.CLEAN.get(stages[-1], "") == reason
                if watch.reason is not None or (reason in release.REBOOT and not clean):
                    finished = clean = False
                    raise Stopped("Session interrupted. No automatic restart. Check the disk and saved files on the next start.")
                if finished:
                    try:
                        disks.finish()
                    except OSError as error:
                        raise CloseFailed(
                            f"Zosimos ended, but the launcher could not confirm that the workspace closed safely ({error}). "
                            "Check the drive that holds the workspace before starting again."
                        ) from error
                    except ValueError as error:
                        raise Stopped(f"Zosimos ended, but {error}. The next start asks about its disk.") from error
            except (subprocess.CalledProcessError, RuntimeError) as exc:
                # The Vulkan session wraps the same error in its own.
                ended = exc if isinstance(exc, subprocess.CalledProcessError) else exc.__cause__
                if stages and isinstance(ended, subprocess.CalledProcessError):
                    raise Stopped(f"{STOPPED} QEMU ended with status {ended.returncode}.") from exc
                raise
            finally:
                # Also after a failed or killed VM. Its last words say what happened.
                if unlock:
                    kept = report_end(disks, unlock, finished, clean, reason)
        if not finished or reason not in release.REBOOT:
            return None
        if kept is None:
            return "Zosimos requested a restart. The next start will check which disk is recorded."
        return RESTARTED if kept else RESTARTED_PROTECTED


class CloseFailed(OSError):
    """The VM exited successfully, but the host could not confirm the workspace close."""


class Stopped(Exception):
    """Zosimos was running and has ended, but not as it should."""


STOPPED = "The VM stopped without a Zosimos shutdown. Unsaved work is lost."
CLOSED = "The VM window was closed without a Zosimos shutdown. Unsaved work is lost."
# GTK reports a closed window as a quit command. The launcher itself never sends one.
ENDINGS = {"guest-shutdown": "Zosimos shut down.", "host-ui": CLOSED, "host-qmp-quit": CLOSED}


RESTARTED = "Zosimos restarted with the disk you kept."
RESTARTED_PROTECTED = ("Zosimos restarted, so the disk is protected again. "
                       "Type storage use to choose it again.")


def record(disks, image):
    """Try once. Return a refusal or None on success. Let an uncertain close reach report_end."""
    replaces = image.standing == "other"
    try:
        disks.keep(image)
    except ValueError as error:
        return str(error)
    except OSError as error:
        return f"its record could not be written ({error.strerror or str(error)})"
    else:
        say(f"{image.name} is now this workspace's permanent disk and opens by itself from the next start."
            + (" The disk recorded before was not changed." if replaces else ""))
    return None


def report_end(disks, unlock, finished, clean, reason):
    """Say what became of a disk that was unlocked for this session and record it if the person asked for that.
    Return True for a confirmed keep, None for an uncertain one and False otherwise.
    A VM that failed is reported once, by whoever handles the error."""
    kept = False
    for drive in unlock.used():
        image, name = drive.image, drive.image.name
        if finished and reason not in release.REBOOT:
            say(ENDINGS.get(reason, STOPPED))
        problem = None if clean else "Zosimos did not shut down or restart by itself"
        synced = True
        try:
            os.fsync(image.fd)  # The host reports a failed write only once.
        except OSError as error:
            synced = False
            detail = error.strerror or str(error)
            problem = f"its last writes may not be stored ({detail})"
            say(f"The computer could not confirm the last saves in {name} ({detail}). Check the drive that holds this file.")
        if drive.pending:
            try:
                problem = problem or record(disks, image)
            except pairing.Uncertain as error:
                say(f"Zosimos replaced the record for {name} but could not confirm that the record is safely stored ({error}). "
                    "Check whether this disk opens by itself at the next start.")
                return None
            if problem:
                say(f"{name} was not made permanent, because {problem}. The earlier record is unchanged. You can choose and keep it again.")
            else:
                kept = True
                continue
        if drive.state == "released" and synced:
            where = f"are in {name}" if image.in_place() else "are in the file you chose, which was moved or replaced meanwhile"
            say(f"Durable saves {where}. Zosimos asks about this disk again at the next start.")
    return kept


def window_help(binary):
    if binary.name == "presenter-gtk":
        return "GTK", "For keyboard only use --frontend qemu-gtk or make run-mvp FRONTEND=qemu-gtk."
    return "Vulkan", "For GTK use --frontend gtk or make run-mvp FRONTEND=gtk."


def launch(folder, qemu, paired, profile, binary, keep, *, watch=None):
    """Return true only when QEMU itself exited successfully."""
    if binary:
        title, advice = window_help(binary)
        try:
            import interactive
            say(f"Zosimos · paired {title} · type shutdown in the guest to exit safely", stdout=True)
            return interactive.run(folder, profile, binary, keep, watch=watch)
        except (ImportError, OSError, RuntimeError, ValueError, AssertionError,
                EOFError, subprocess.CalledProcessError) as exc:
            raise RuntimeError(f"{title} session failed. {exc}. {advice}") from exc
    if paired:
        say("Paired Virtio-GPU 2D · QEMU GTK · keyboard only · no performance guarantee", stdout=True)
    if paired and watch is not None:
        import interactive
        interactive.keyboard([qemu, *profile], cwd=folder, pass_fds=keep, watch=watch)
    else:
        subprocess.run([qemu, *profile], cwd=folder, check=True, pass_fds=keep)
    return True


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
            run(folder, args.accel, frontend=args.frontend, lock=lock, controller=args.controller)
    except BlockingIOError:
        sys.exit("This workspace is already in use.")
    except (Stopped, CloseFailed) as error:
        sys.exit(str(error))
    except (OSError, ValueError, RuntimeError, KeyError, TypeError, IndexError, subprocess.CalledProcessError) as error:
        sys.exit(f"Cannot start Zosimos. {error}")
