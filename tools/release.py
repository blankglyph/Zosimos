"""What Zosimos may ask of its VM launcher about a protected disk image.

Both requests need a person's fresh confirmation inside Zosimos. The first makes
the image writable for this session. The second notes that the person wants to
keep it as the workspace's disk. It only notes that. mvp_vm.py records the disk
after Zosimos itself has shut down.

A VM starts with every unrecognized image protected. QEMU keeps writes in a
temporary layer and the file cannot change. Zosimos can ask to end that for one
exact drive. The answer is positive only after QEMU has switched to the file
itself, with flushes that reach it. Every other outcome is a refusal, and no
answer at all counts as one. Nothing in this file records or pairs an image. It only
has the workspace record renewed first, so that a restored backup is noticed later.

QEMU is told to exit on a guest reboot before protection ends. No later boot can
therefore start with a writable file, even if this launcher has died by then.
"""
import json
import socket
import struct
import time

import pairing

# Private bytes shared with user/init/launcher.odin. A request names the drive by
# its PCI address and its place behind that controller. The token ties the answer to that request.
# Raw v1 messages are incompatible. The answer port keeps its own format.
LEGACY_REQUESTS = (0xd0, 0xd2)
REQUEST, ANSWERED, KEEP_REQUEST = 0xd8, 0xd1, 0xd9
FRAME = struct.Struct("<III")
KEEP_FRAME = struct.Struct("<IIII")  # and a verb
SIZES = {REQUEST: FRAME.size, KEEP_REQUEST: KEEP_FRAME.size}
ANSWER = struct.Struct("<BIB")
RELEASED, CHANGED, REFUSED, UNCERTAIN = 1, 2, 3, 4
ASK, KEEP, UNDO = 1, 2, 3
DONE, PENDING, NO_RECORD = RELEASED, 9, 10
STANDING = dict(unclosed=5, changed=6, other=7, first=8)
LIMIT = 3  # seconds. Zosimos stops waiting after five.
REBOOT = ("guest-reset", "host-qmp-system-reset", "subsystem-reset")
# The kernel sends one of these in the very step that ends the VM, after init has
# checked every storage barrier. QEMU must then give the matching reason. A reset
# or an exit that anything else caused lacks one of the two.
CLEAN = {0xd3: "guest-shutdown", 0xd4: "guest-reset"}


class MonitorError(Exception):
    """QEMU refused a command, or a reply did not make sense."""


def pci_address(slot, function=0, bus=0):
    return 0x80000000 | bus << 16 | slot << 11 | function << 8


def sata_place(port):
    """A drive's place behind its controller: this for SATA, the namespace for NVMe and zero for a controller that
    is the drive. No SATA port has place zero, so a request that lost its port names no disk."""
    return port+1


class Drive:
    """A protected image that QEMU attached under one block device name."""
    def __init__(self, device, image, blocks):
        self.device, self.image, self.blocks = device, image, blocks
        self.start = pairing.closing(image.fd)
        self.state = "protected"
        self.pending = False  # The person wants to keep it after a clean shutdown.

    def unchanged(self):
        """The name still leads to this file, with the recorded capacity and nothing written since the start."""
        now = pairing.closing(self.image.fd)
        return self.blocks is not None and now == self.start and now["size"] == self.blocks*4096 and self.image.in_place()


class Release:
    """One VM's private monitor and answer line. Create it before the VM, only when a drive is protected.

    drives maps (PCI address, place behind the controller) to a Drive. renew(image) is
    Workspace.renew. It runs after every check and before a file becomes writable.
    """
    def __init__(self, drives, renew):
        self.drives, self.renew, self.pending, self.events, self.reason = drives, renew, b"", [], None
        self.problem = None  # Why the last request was refused, if the record was the reason.
        self.ready = self.broken = False
        self.control, control = socket.socketpair()
        self.line, line = socket.socketpair()
        self.guest = (control, line)
        self.fds = (control.fileno(), line.fileno())
        self.flags = ["-chardev", f"socket,id=release,fd={self.fds[0]}", "-qmp", "chardev:release",
                      "-chardev", f"socket,id=answer,fd={self.fds[1]}", "-device", "isa-serial,chardev=answer,iobase=0x2e8,irq=5"]

    def __enter__(self):
        return self

    def __exit__(self, *_):
        for end in (self.control, self.line, *self.guest):
            end.close()

    def _next(self):
        while b"\n" not in self.pending:
            wait = self.deadline-time.monotonic()
            if wait <= 0:
                raise TimeoutError
            self.control.settimeout(wait)
            chunk = self.control.recv(65536)
            if not chunk:
                raise ConnectionError
            self.pending += chunk
        line, _, self.pending = self.pending.partition(b"\n")
        message = json.loads(line)
        if "event" in message:
            self.events.append(message)
            if message["event"] == "SHUTDOWN":
                self.reason = message["data"]["reason"]
        return message

    def _do(self, command, **arguments):
        self.control.settimeout(max(.001, self.deadline-time.monotonic()))
        self.control.sendall(json.dumps(dict(execute=command, arguments=arguments)).encode()+b"\n")
        while True:
            message = self._next()
            if "error" in message:
                raise MonitorError(message["error"].get("desc"))
            if "return" in message:
                return message["return"]

    def _job(self, name, wanted):
        """Wait for one step of our own job. Any other ending of it is an error."""
        while True:
            while self.events:
                event = self.events.pop(0)
                if event.get("data", {}).get("device") != name:
                    continue
                if event["event"] == wanted and "error" not in event["data"]:
                    return
                if event["event"] in ("BLOCK_JOB_COMPLETED", "BLOCK_JOB_CANCELLED", "BLOCK_JOB_ERROR"):
                    raise MonitorError(event["event"])
            self._next()

    def _device(self, command, drive):
        match, = [row for row in self._do(command) if row.get("device") == drive.device]
        return match

    def _layers(self, drive):
        node = self._device("query-block", drive)["inserted"]
        return node["backing_file_depth"], node["ro"], node["cache"]["no-flush"]

    def _release(self, drive):
        if not self.ready:
            if "QMP" not in self._next():
                raise MonitorError("greeting")
            self._do("qmp_capabilities")
            self.ready = True
        if not drive.unchanged():
            return CHANGED
        if drive.state == "released":
            # An earlier answer was lost or came too late. Nothing is repeated.
            return RELEASED if self._layers(drive) == (0, False, False) else UNCERTAIN
        # Anything in the temporary layer would be merged into the file. The first
        # count covers the VM, the second one every write to the layer itself.
        row = self._device("query-blockstats", drive)
        if self._layers(drive)[0] != 1 or row["stats"]["wr_operations"] or row["parent"]["stats"]["wr_highest_offset"]:
            return CHANGED
        if not self._renewed(drive):
            return REFUSED
        if not drive.unchanged():
            return CHANGED  # Storing the record can take a moment.
        self._do("set-action", reboot="shutdown")
        drive.state = "uncertain"
        job = "release-"+drive.device
        self._do("block-commit", **{"job-id": job, "device": drive.device})
        self._job(job, "BLOCK_JOB_READY")
        self._do("block-job-complete", device=job)
        self._job(job, "BLOCK_JOB_COMPLETED")
        if self._layers(drive) != (0, False, False) or not drive.unchanged():
            return UNCERTAIN
        drive.state = "released"
        return RELEASED

    def _renewed(self, drive):
        """The record has to be safely stored first. Otherwise the file stays protected."""
        try:
            self.renew(drive.image)
        except pairing.Uncertain as error:
            self.broken, self.problem = True, f"nobody can confirm that the workspace record is safely stored ({error})"
        except ValueError as error:
            self.broken, self.problem = True, str(error)
        except OSError as error:
            self.problem = f"the workspace record could not be renewed ({error.strerror or error})"
        else:
            if self.deadline-time.monotonic() >= LIMIT/2:
                return True
            self.problem = "storing the workspace record took too long"  # The switch needs the rest of the time.
        return False

    def answer(self, frame):
        """Handle one request on the launcher's status thread. It never raises and never runs a request twice."""
        address, place, token = FRAME.unpack(frame)
        self.deadline = time.monotonic()+LIMIT
        drive = self.drives.get((address, place))
        if not self.broken:
            self.problem = None
        try:
            if drive is None or drive.blocks is None:
                result = REFUSED
            elif self.broken or drive.state == "uncertain":
                result = REFUSED if drive.state == "protected" else UNCERTAIN
            else:
                result = self._release(drive)
        except (OSError, ValueError, KeyError, TypeError, MonitorError):
            # Until the switch began the file is still protected. After that nobody
            # can tell. A late reply could be taken for a new one, so ask no more.
            self.broken = True
            result = REFUSED if drive.state == "protected" else UNCERTAIN
        return drive, self._reply(token, result)

    def _reply(self, token, result):
        try:
            self.line.settimeout(LIMIT)
            self.line.sendall(ANSWER.pack(ANSWERED, token, result))
        except OSError:
            pass  # The VM is gone.
        return result

    def answer_keep(self, frame):
        """Say what keeping a disk would mean, note the wish or drop it. Repeating any of these changes nothing."""
        address, place, token, verb = KEEP_FRAME.unpack(frame)
        drive = self.drives.get((address, place))
        if drive is None or drive.state != "released" or verb not in (ASK, KEEP, UNDO):
            result = REFUSED
        elif verb == UNDO:
            drive.pending, result = False, DONE
        elif drive.image.standing is None:
            result = NO_RECORD
        elif not drive.image.same():
            drive.pending, result = False, CHANGED
        elif verb == KEEP:
            drive.pending, result = True, DONE
        else:
            result = PENDING if drive.pending else STANDING[drive.image.standing]
        return drive, verb, self._reply(token, result)

    def used(self):
        """The drives whose protection has ended, or may have."""
        return [drive for drive in self.drives.values() if drive.state != "protected"]

    def finish(self):
        """After QEMU exited. Why it ended, or None if nobody asked for a release."""
        if not self.ready:
            return None
        for end in self.guest:
            end.close()
        self.deadline = time.monotonic()+LIMIT
        try:
            while True:
                self._next()
        except (OSError, ValueError):
            pass
        return self.reason or "unknown"
