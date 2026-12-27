"""Recognize a VM workspace's own disk images on the host. Never used for a physical drive.

A workspace keeps pairing.json beside its images. It names the exact host file
behind each image and, while the workspace is closed, the size and modification
time that file had at the last confirmed clean close. The file identity does the
recognizing. Size and time are supplementary. They reveal ordinary outside
changes and prove nothing about the contents.

The record also names the file it is in itself. A restored backup brings back an
older disk together with the record that matches it, and only this shows it.
So the record also moves to a new file before a disk is used for one boot only,
if a copy of the folder could otherwise open that file again. It keeps the same
facts. One that is in doubt keeps every byte and stays in doubt.
"""
from contextlib import contextmanager
import ctypes
import errno
import fcntl
from hashlib import file_digest
import json
import os
from pathlib import Path
import secrets
import shlex
import stat
import struct
import sys
import tempfile

RECORD = "pairing.json"
# Version 1 did not name its own file. It can still be read, but it vouches for no disk.
# A launcher from that time refuses version 2, which it could not check.
VERSION, EARLIER = 2, 1
# Handles must survive a remount and carry a generation, so a recycled inode
# number cannot pass. Only list filesystems whose handles have been checked.
FILESYSTEMS = {0xef53: "ext", 0x58465342: "xfs", 0x9123683e: "btrfs", 0x01021994: "tmpfs"}
UUID_IOCTL = 0x80111500  # FS_IOC_GETFSUUID

libc = ctypes.CDLL(None, use_errno=True)


def new_serial():
    # Twenty characters fit ATA, NVMe and Virtio.
    return "ZOS-"+secrets.token_hex(8).upper()


def file_identity(fd):
    """The filesystem and its persistent handle for this open file, or None."""
    fs = ctypes.create_string_buffer(256)
    if libc.fstatfs(fd, fs):
        return None
    kind = FILESYSTEMS.get(struct.unpack_from("q", fs)[0] & 0xffffffff)
    # struct file_handle: u32 handle_bytes, s32 handle_type, then the bytes.
    handle = ctypes.create_string_buffer(struct.pack("Ii", 128, 0)+bytes(128), 136)
    mount = ctypes.c_int()
    if kind is None or libc.name_to_handle_at(fd, b"", handle, ctypes.byref(mount), 0x1000):  # AT_EMPTY_PATH
        return None
    size, form = struct.unpack_from("Ii", handle.raw)
    uuid = ctypes.create_string_buffer(17)
    if libc.ioctl(fd, ctypes.c_ulong(UUID_IOCTL), uuid) == 0 and uuid.raw[0]:
        volume = uuid.raw[1:1+uuid.raw[0]]
    else:
        volume = fs.raw[56:64]  # f_fsid
    if not any(volume) or not size:
        return None
    return f"{kind}:{volume.hex()}:{form}:{handle.raw[8:8+size].hex()}"


def closing(fd):
    s = os.fstat(fd)
    return dict(state="closed", size=s.st_size, modified=s.st_mtime_ns)


def matches(fd, entry):
    """This is the recorded file, and its size and time are those of its last confirmed close."""
    return {k: entry.get(k) for k in ("file", "state", "size", "modified")} == dict(file=file_identity(fd), **closing(fd))


def publish(path, state, current=lambda: True, *, keeping=False):
    """Replace a small file in one step. A disk record names the new file it is in, whoever writes it.
    Only bytes are stored as they are, so a record in doubt never comes to name its file.
    current() is asked last, so a change that somebody made meanwhile is not lost."""
    replaced = False
    try:
        with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as f:
            try:
                if isinstance(state, bytes):
                    f.buffer.write(state)
                else:
                    if path.name == RECORD:
                        state = state | dict(record=file_identity(f.fileno()))
                    json.dump(state, f, indent=2)
                f.flush()
                os.fsync(f.fileno())
                if not current():
                    raise ValueError(REPLACED)
                os.replace(f.name, path)
                replaced = True
            except BaseException:
                Path(f.name).unlink(missing_ok=True)
                raise
        fd = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)
    except OSError as error:
        # A failed sync can also make a later read fail. Only the replacement
        # itself tells us which outcome to report for storage keep.
        if keeping and replaced:
            raise Uncertain(str(error)) from error
        raise


NO_IDENTITY = "this filesystem gives files no lasting identity"
RESTORED = "the workspace record was restored or copied, so this may be an older state"
OLDER = "the workspace record is from an earlier version, which could not notice a restored backup"
UNCONFIRMED = "nobody has confirmed it since the workspace record was restored or replaced"


def read(folder):
    """The recorded entries, and why they cannot vouch for any disk, or None.

    Every session writes a new file, so an older record that was copied over the
    latest one names a file that is gone. Renaming the file or its folder keeps it.
    An absent record is empty. An unreadable one is None and is never replaced."""
    path = folder/RECORD
    try:
        with path.open() as f:
            record, own = json.loads(f.read()), file_identity(f.fileno())
        entries, version = record["images"], record["version"]
        if version not in (EARLIER, VERSION) or not all(isinstance(e, dict) for e in entries.values()):
            return None, None
        return entries, (OLDER if version == EARLIER else NO_IDENTITY if own is None else
                         None if record.get("record") == own else RESTORED)
    except FileNotFoundError:
        return (None if os.path.lexists(path) else {}), None
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return None, None


def load(folder):
    """What the record says, whether or not it can vouch for it."""
    return read(folder)[0]


def save(folder, entries, **options):
    publish(folder/RECORD, dict(version=VERSION, images=entries), **options)


def carried(entries, doubt):
    """The entries as they may be written again. Saving renews the record's own identity,
    so without this a choice about one disk would also approve every other one in it."""
    return {name: entry | dict(state="unconfirmed") for name, entry in entries.items()} if doubt else entries


# Every version before v0.1.0 began a disk like this. Later ones never wrote it.
OLD_MAGIC = b"DINOSFS1"
OLD_FORMAT = "the disk format from before v0.1.0"
CONVERT = "To open this work, make a converted copy. See docs/guides/storage.md#convert-a-workspace-from-before-v010"
RESTORE = "Restore mounts.json and pairing.json together from one backup"
REPLACED = "the workspace record changed during the session"


def outdated(fd):
    """Recognize the old format by either of its two roots. Nothing in this version opens or converts it."""
    return any(os.pread(fd, len(OLD_MAGIC), i*4096) == OLD_MAGIC for i in range(2))


def elsewhere(fd, identity):
    """A readable disk names its installation in every root. True if none of them names this one."""
    roots = [os.pread(fd, 16, block*4096) for block in (0, 1, 42, 43)]
    named = {struct.unpack("<Q", root[8:])[0] for root in roots if len(root) == 16 and root[:7] == b"DINOSFP"}
    return bool(named) and identity not in named


def age(folder, state):
    """What the two records alone say about a workspace. The files behind them are not checked.
    "legacy" has none, "interrupted" holds exactly what a stopped registration leaves, "recorded"
    is complete, "damaged" once was, and "conflicting" is a record without its inventory."""
    disks = state["disks"]
    if any({"serial", "blocks", "template"} & disk.keys() for disk in disks):
        entries = load(folder)
        return "recorded" if entries is not None and all(
            d.get("serial") and d.get("blocks") and (d["name"] in entries or not entries) for d in disks) else "damaged"
    if not os.path.lexists(folder/RECORD):
        return "legacy"
    entries = load(folder)
    try:
        planned = json.loads((folder/RECORD).read_text())["recording"]
        same = (entries is not None and [{k: v for k, v in d.items() if k not in ("serial", "blocks")} for d in planned] == disks
                and entries.keys() == {d["name"] for d in disks}
                and all(d["serial"] and entries[d["name"]].keys() == {"file", "state", "size", "modified"}
                        and entries[d["name"]]["state"] == "closed" and entries[d["name"]]["size"] == d["blocks"]*4096 for d in planned))
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        same = False
    return "interrupted" if same else "conflicting"


def plain(text, limit=60):
    """Names come from the disk. Never let one control the terminal."""
    text = "".join(c if c.isprintable() else "?" for c in text)
    return text if len(text) <= limit else text[:limit-3]+"..."


def tool(folder):
    """The offline storage tool for this folder, ready to paste into a shell."""
    path = Path(__file__).resolve().with_name("storage.py")
    if not path.exists():  # A kit has only the launcher.
        path = Path("tools/storage.py")
    elif path.is_relative_to(Path.cwd()):
        path = path.relative_to(Path.cwd())
    return f"python3 {shlex.quote(str(path))} --folder {shlex.quote(str(folder))}"


class Uncertain(Exception):
    """The new record replaced the old one, but nobody can say that it would survive a power cut."""


class Image:
    """One open image. `reason` says why it is not recognized, or is None."""
    identity = standing = blocks = None

    def __init__(self, folder, disk):
        self.name, self.path, self.fd, self.reason = disk["name"], folder/disk["name"], None, None
        try:
            fd = os.open(self.path, os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK)
        except FileNotFoundError:
            self.reason = "it is missing"
            return
        except OSError as error:
            self.reason = "it is a symbolic link" if error.errno == errno.ELOOP else f"it cannot be opened ({error.strerror})"
            return
        self.fd = fd
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            self.reason = "it is not an ordinary file"

    def recognize(self, entries, expected, blocks=None, doubt=None):
        """Every condition must hold. There is no weaker fallback. doubt says why the record itself cannot be trusted."""
        if self.reason:
            return
        self.identity = identity = file_identity(self.fd)
        self.standing, self.blocks = self._standing(entries, doubt), blocks
        if entries is None:
            self.reason = "the workspace record is unreadable"
        elif expected is None:
            self.reason = "this workspace was never paired with a disk"
        elif self.name not in entries:
            self.reason = "there is no record of this disk"
        elif identity is None:
            self.reason = NO_IDENTITY
        elif entries[self.name].get("file") != identity:
            self.reason = "it is a different file from the recorded disk"
        elif doubt or entries[self.name].get("state") == "unconfirmed":
            # Such a record cannot say how the last session ended either.
            self.reason = doubt or UNCONFIRMED
        elif entries[self.name].get("state") != "closed":
            self.reason = "the last session did not close normally"
        elif not matches(self.fd, entries[self.name]):
            self.reason = "it changed after the workspace was last closed"
        elif blocks is not None and os.fstat(self.fd).st_size != blocks*4096:
            self.reason = "it is not the size this workspace recorded"

    def _standing(self, entries, doubt):
        """What recording this file now would mean for the workspace, or None if it cannot be recorded."""
        if entries is None or self.identity is None:
            return None
        if self.name not in entries:
            return "first"
        if entries[self.name].get("file") != self.identity:
            return "other"
        return "changed" if doubt or entries[self.name].get("state") in ("closed", "unconfirmed") else "unclosed"

    def same(self):
        """Still the file that was opened, with its name, lasting identity and recorded size. Saves may have changed its contents."""
        return (None not in (self.identity, self.blocks) and self.in_place() and file_identity(self.fd) == self.identity
                and os.fstat(self.fd).st_size == self.blocks*4096)

    def snapshot(self):
        """Change this file in any way and the answer differs."""
        s = os.fstat(self.fd)
        with open(self.fd, "rb", closefd=False) as f:
            f.seek(0)
            return s.st_dev, s.st_ino, s.st_nlink, s.st_size, s.st_mtime_ns, s.st_ctime_ns, file_digest(f, "sha256").digest()

    def in_use(self):
        return in_use(self.fd)

    def in_place(self):
        """The name still leads to the file that was opened."""
        try:
            now, held = os.stat(self.path, follow_symlinks=False), os.fstat(self.fd)
        except OSError:
            return False
        return (now.st_dev, now.st_ino) == (held.st_dev, held.st_ino)


def in_use(fd):
    """QEMU locks the images it has open, even after its launcher and the workspace lock are gone."""
    lock = struct.pack("hhqqi4x", fcntl.F_WRLCK, os.SEEK_SET, 0, 0, 0)
    return struct.unpack("hhqqi4x", fcntl.fcntl(fd, fcntl.F_OFD_GETLK, lock))[0] != fcntl.F_UNLCK


def pristine(image, disk):
    """A new kit names the exact unused disk it shipped with. It holds nobody's work, and nobody
    may write to it before provision.py gave this copy of the kit its own identity."""
    template = disk.get("template")
    if template is None or image.reason:
        return False
    with open(image.fd, "rb", closefd=False) as f:
        f.seek(0)
        return file_digest(f, "sha256").hexdigest() == template


class Workspace:
    """The images of one locked workspace, held open for one session.

    begin() marks every recognized image in use on stable storage. Call it
    before anything may change an image. finish() marks them closed again. Call
    it only after the work completed successfully. Anything else, such as an
    exception, a signal or a crash, leaves them in use and the next session
    does not recognize them. An unrecognized image is never recorded.
    """
    def __init__(self, folder, state):
        self.folder, (self.entries, self.doubt) = folder, read(folder)
        self.images = [Image(folder, disk) for disk in state["disks"]]
        # Without records, the disk's format decides whether recording can help or a converted copy comes first.
        self.command = self.advice = None
        old = []
        standing = age(folder, state)
        if standing in ("damaged", "conflicting"):
            self.advice = f"{RESTORE}."
        elif standing != "recorded":
            old = [image for image in self.images if not image.reason and outdated(image.fd)]
            self.command = None if old else f"{tool(folder)} record"
            self.advice = f"{CONVERT}." if old else f"To record this older workspace first, run {self.command}"
        # Only the paired launcher can ask about a disk. Its inventory names a display.
        self.choosable, self.recover = bool(state.get("display")), None
        if self.doubt and not self.advice:
            self.recover = ("To use this disk, start Zosimos, type storage use, then storage keep, and shut down." if self.choosable else
                            "This kind of workspace cannot confirm a disk. Copy its documents out and import them into a new workspace."
                            )+f" To read them, use {tool(folder)} export."
        for image, disk in zip(self.images, state["disks"]):
            expected = disk.get("serial")
            waiting = "setup" in state or image.name not in (self.entries or {}) and pristine(image, disk)
            image.recognize(self.entries, expected, disk.get("blocks"), self.doubt)
            if waiting:
                image.reason, self.advice = "this new workspace is not set up yet", "Start Zosimos there once, then try again."
            if image in old:
                image.reason = f"it has {OLD_FORMAT}"
            # A new serial each time. The guest cannot match it, and a choice
            # made for one boot cannot carry over to the next.
            image.serial = new_serial() if image.reason else expected
        self.known = [image for image in self.images if not image.reason]

    def _record(self, state):
        for image in self.known:
            self.entries[image.name] = dict(file=self.entries[image.name]["file"], **state(image))
        if self.known:
            save(self.folder, self.entries)

    def begin(self):
        self._record(lambda image: dict(state="in use"))

    def finish(self):
        for image in self.known:
            os.fsync(image.fd)
            if not image.in_place():
                raise ValueError(f"{image.name} was moved or replaced during the session")
        if self.known and read(self.folder) != (self.entries, None):
            raise ValueError(REPLACED)  # A backup restored meanwhile has to be noticed at the next start.
        self._record(lambda image: closing(image.fd))

    def renew(self, image):
        """Call this before an unrecognized image is opened for one boot. That session records
        nothing, so a copy of the present folder would still fit after it and bring the disk back
        as it was, without a question. Move the record to a new file, which no copy can name.

        A verified record that could open this same file names its new one and keeps every other fact.
        One in doubt may lie in the very file that a copy names, so it moves as well. It keeps every
        byte, still names a file that is gone and so never gains any standing. Any other record makes
        the next start ask anyway and stays where it is."""
        path = self.folder/RECORD
        doubtful = self.doubt or self.entries is None and path.is_file()
        entry = (self.entries or {}).get(image.name, {})
        if image.identity is None or not doubtful and (entry.get("file"), entry.get("state")) != (image.identity, "closed"):
            return

        def held():
            s = path.stat()
            return s.st_dev, s.st_ino, path.read_bytes()
        before = held()

        def current():
            return read(self.folder) == (self.entries, self.doubt) and held() == before
        if not current():
            raise ValueError(REPLACED)
        try:
            publish(path, before[-1] if doubtful else json.loads(before[-1]), current)
        except OSError as error:
            if not current():
                raise Uncertain(error.strerror or str(error)) from error
            raise
        if read(self.folder) != (self.entries, self.doubt):
            raise ValueError(REPLACED)

    def keep(self, image):
        """Record a disk that a person chose, used and asked to keep. Call it only after
        Zosimos itself shut down cleanly, its VM is gone and the file is on stable storage.
        The old record stays complete until the new one takes its place, and other disks
        keep theirs."""
        if self.entries is None or read(self.folder) != (self.entries, self.doubt):
            raise ValueError(REPLACED)
        if not image.same():
            raise ValueError("its file was moved, replaced or resized during the session")
        entries = {**carried(self.entries, self.doubt), image.name: dict(file=image.identity, **closing(image.fd))}
        save(self.folder, entries, keeping=True)
        self.entries, self.doubt = entries, None

    def require(self, *names):
        """Offline maintenance never works on a disk it cannot recognize. It
        marks only the disks it needs, or every disk when none are named."""
        wanted = [image for image in self.images if not names or image.name in names]
        self.known = wanted
        for image in wanted:
            if image.reason:
                raise ValueError(f"{image.name} is not recognized: {image.reason}. Nothing was changed. "
                                 + (self.advice or self.recover or "Restore the original disk or keep this copy offline."))

    def report(self):
        for image in self.images:
            if image.reason:
                print(f"Zosimos keeps {image.name} offline: {image.reason}. The file was not changed. "
                      "@temporary still works and is lost at shutdown.", file=sys.stderr, flush=True)
        if self.command:
            print("This workspace is from before Zosimos recorded its disks. To check and record it, close Zosimos and run:\n"
                  f"  {self.command}", file=sys.stderr, flush=True)
        elif self.advice and CONVERT in self.advice:
            print(self.advice, file=sys.stderr, flush=True)
        elif self.recover and not self.choosable:
            print(self.recover, file=sys.stderr, flush=True)


@contextmanager
def workspace(folder, state):
    """The caller holds the workspace lock."""
    held = Workspace(folder, state)
    try:
        yield held
    finally:
        for image in held.images:
            if image.fd is not None:
                os.close(image.fd)


def pair(folder, state):
    """Deliberately record the files now at these names. Only for disks this program
    just created or a person's explicit choice. On a filesystem without lasting
    file identities nothing is recorded, so every later start has to ask."""
    entries, doubt = read(folder)
    if entries is None:
        raise ValueError("the workspace record is unreadable")
    entries = carried(entries, doubt)
    for disk in state["disks"]:
        image = Image(folder, disk)
        try:
            if image.reason:
                raise ValueError(f"cannot pair {image.name}: {image.reason}")
            os.fsync(image.fd)
            identity = file_identity(image.fd)
            if identity:
                entries[image.name] = dict(file=identity, **closing(image.fd))
            else:
                entries.pop(image.name, None)
        finally:
            if image.fd is not None:
                os.close(image.fd)
    save(folder, entries)
