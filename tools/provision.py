"""Give an unpacked kit its own identity before anything can write to it.

Every copy of a ZIP starts with the same volume ID and drive serial. Whatever is
about to write first replaces both in the unused disk, the sealed boot image and
the inventory. Only the exact files the ZIP shipped qualify. Missing or odd
records never make a workspace count as new.
"""
import errno
from hashlib import sha256
import json
import os
import secrets
import stat
import struct
import zlib

import pairing

AGAIN = "Nothing of yours is in it yet. Start Zosimos there or import again to continue."
FRESH = "If you never saved anything here, extract the ZIP into a new empty folder. Otherwise restore the whole folder from one backup."
ORIGINAL = "Take boot.img from the exact ZIP this workspace came from, put it into this folder and start again. Keep every other file."


def fnv64(data):
    value = 14695981039346656037
    for byte in data:
        value = ((value ^ byte) * 1099511628211) & 0xffffffffffffffff
    return struct.pack("<Q", value)


SUMS = {"crc32": lambda data: struct.pack("<I", zlib.crc32(data)), "sha256": lambda data: sha256(data).digest(), "fnv64": fnv64}


def filled(data, places, old, new):
    """The same file for another identity. The builder named every place. Each must hold what it says before anything changes."""
    data = bytearray(data)
    swaps = [(at, struct.pack("<Q", old[0]), struct.pack("<Q", new[0])) for at in places["id"]]
    swaps += [(at, old[1].encode(), new[1].encode()) for at in places["serial"]]
    sums = [(SUMS[kind], slice(start, start+size), at) for kind, start, size, at in places["sums"]]
    if (any(data[at:at+len(was)] != was or len(was) != len(now) for at, was, now in swaps)
            or any(data[at:at+len(value)] != value for total, part, at in sums for value in [total(data[part])])):
        raise ValueError("the kit does not match its own description")
    for at, was, now in swaps:
        data[at:at+len(was)] = now
    for total, part, at in sums:
        value = total(data[part])
        data[at:at+len(value)] = value
    return bytes(data)


def look(path):
    """Contents and state of an ordinary file. Never follow a link."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK)
    except OSError as error:
        reason = {errno.ENOENT: "is missing", errno.ELOOP: "is a symbolic link"}.get(error.errno, f"cannot be opened ({error.strerror})")
        raise ValueError(f"{path.name} {reason}") from error
    with open(fd, "rb") as f:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise ValueError(f"{path.name} is not an ordinary file")
        return f.read(), facts(os.fstat(fd))


def facts(s):
    return s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns


def digest(data):
    return sha256(data).hexdigest()


def write_image(f, data):
    """Reserve the whole new file, then leave zero ranges unwritten."""
    if not hasattr(os, "posix_fallocate"):
        f.write(data)
        return
    try:
        os.posix_fallocate(f.fileno(), 0, len(data))
    except OSError as error:
        if error.errno not in (errno.EOPNOTSUPP, errno.ENOSYS, errno.EINVAL):
            raise  # In particular, never turn a full disk into a sparse disk.
        f.write(data)
        return
    # Only valid on the exclusively created, empty file in replace().
    zero = bytes(64 * 1024)
    for offset in range(0, len(data), len(zero)):
        block = data[offset:offset+len(zero)]
        if block != zero:
            f.seek(offset)
            f.write(block)


def replace(path, data, before, serial):
    """Put a complete, synced file in place of the one that was checked. The new serial makes its working name ours alone."""
    new = path.with_name(f"{path.name}.{serial}")
    new.unlink(missing_ok=True)  # From an attempt that was stopped.
    try:
        with open(os.open(new, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_CLOEXEC, 0o600), "wb") as f:
            write_image(f, data)
            os.fchmod(f.fileno(), stat.S_IMODE(os.lstat(path).st_mode))
            f.flush()
            os.fsync(f.fileno())
        if facts(os.lstat(path)) != before:
            raise ValueError(f"{path.name} was changed meanwhile")
        os.replace(new, path)
    except BaseException:
        new.unlink(missing_ok=True)
        raise
    sync(path.parent)


def sync(folder):
    fd = os.open(folder, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def settle(folder, state):
    """Return the inventory to work with. The caller holds the workspace lock and calls this before it opens a disk for writing."""
    if "template" not in state["disks"][0]:
        return state
    try:
        return provision(folder, state)
    except KeyboardInterrupt:
        raise ValueError(f"interrupted while setting up this new workspace. {AGAIN}") from None
    except OSError as error:
        reason = "there is not enough free space. It needs about 90 MB for a moment" if error.errno in (errno.ENOSPC, errno.EDQUOT) else str(error)
        raise ValueError(f"this new workspace could not be set up: {reason}. {AGAIN}") from error


def provision(folder, state):
    disk, kit, plan = state["disks"][0], state.get("kit"), state.get("setup")
    image = pairing.Image(folder, disk)
    try:
        if plan is None and not pairing.pristine(image, disk):
            return state  # Somebody's work, a backup or damage. It keeps the identity it has.
        if image.reason or image.in_use():
            raise ValueError(f"{disk['name']} cannot be used: {image.reason or 'another program has it open'}. Nothing was changed")
    finally:
        if image.fd is not None:
            os.close(image.fd)
    recorded = os.path.lexists(folder/pairing.RECORD)
    if kit is None:
        if recorded:
            return state  # Used before kits could do this.
        raise ValueError("this unused kit is from an earlier development build, and all its copies share one identity. "
                         "Nothing was changed. Use a newer kit")
    names, old = (disk["name"], "boot.img"), (kit["id"], kit["serial"])
    if (len(state["disks"]) != 1 or (disk["id"], disk["serial"]) != old or set(state["bindings"].values()) != {old[0]}
            or plan is None and recorded):
        raise ValueError(f"this folder mixes the unused disk of a kit with other records. Nothing was changed. {FRESH}")
    try:
        found = {name: look(folder/name) for name in names}
    except ValueError as error:
        raise ValueError(f"{error}. Nothing was changed. {FRESH}") from error
    held = {name: digest(data) for name, (data, _) in found.items()}
    shipped = {disk["name"]: disk["template"], "boot.img": kit["boot"]["sha256"]}
    places = {disk["name"]: kit["disk"], "boot.img": kit["boot"]}
    if plan is None:
        if held["boot.img"] != shipped["boot.img"]:
            raise ValueError(f"boot.img is not the one this kit shipped with. Nothing was changed. {FRESH}")
        new = secrets.randbits(63) or 1, pairing.new_serial()
        plan = dict(id=new[0], serial=new[1], files={name: digest(filled(found[name][0], places[name], old, new)) for name in names})
        # From here on every attempt uses this identity.
        pairing.publish(folder/"mounts.json", state | dict(setup=plan))
    new, files = (plan["id"], plan["serial"]), plan["files"]
    done = {name: held[name] == files[name] for name in names}
    entries = pairing.load(folder)
    if (any(not done[name] and held[name] != shipped[name] for name in names)
            or entries is None or entries and (not done[disk["name"]] or entries.keys() != {disk["name"]})):
        raise ValueError(f"the files of this unfinished new workspace changed. They were left as they are. {FRESH}")
    for name in names:
        if not done[name]:
            replace(folder/name, filled(found[name][0], places[name], old, new), found[name][1], new[1])
    sync(folder)  # An earlier attempt may have ended before it could confirm this.
    settled = {key: value for key, value in state.items() if key != "setup"} | dict(
        disks=[{key: value for key, value in disk.items() if key != "template"} | dict(id=new[0], serial=new[1])],
        bindings=dict.fromkeys(state["bindings"], new[0]), pin=dict.fromkeys(state["pin"], new[0]),
        kit=dict(id=old[0], serial=old[1], boot=kit["boot"] | dict(made=files["boot.img"])))
    pairing.pair(folder, settled)
    pairing.publish(folder/"mounts.json", settled)
    print("This new workspace is set up. Its identity is its own, separate from every other copy of the ZIP.", flush=True)
    return settled


def restore(folder, state):
    """Call this before a start. Prepare the original boot.img of this workspace's ZIP again. Return why another one cannot work, or None."""
    disk, kit = state["disks"][0], state.get("kit")
    if kit is None or "template" in disk:
        return None
    path, places, mine = folder/"boot.img", kit["boot"], (disk["id"], disk["serial"].encode())
    try:
        with path.open("rb") as f:
            held = struct.unpack("<Q", os.pread(f.fileno(), 8, places["id"][0]).ljust(8, b"\0"))[0], os.pread(f.fileno(), 20, places["serial"][0])
        if held == mine:
            return None  # The usual case. The loader checks everything else.
        data, before = look(path)
    except FileNotFoundError:
        raise ValueError(f"boot.img is missing. {ORIGINAL}") from None
    if digest(data) != places["sha256"]:
        # Building from source puts the identity elsewhere.
        return None if mine[1] in data else f"boot.img does not belong to this workspace. Its disk was not changed. {ORIGINAL} "
    data = filled(data, places, (kit["id"], kit["serial"]), (disk["id"], disk["serial"]))
    if digest(data) != places["made"]:
        raise ValueError("boot.img could not be prepared, because mounts.json was changed. Nothing was changed. Restore mounts.json from a backup")
    try:
        replace(path, data, before, disk["serial"])
    except (OSError, KeyboardInterrupt) as error:
        raise ValueError(f"boot.img could not be prepared for this workspace ({error or 'interrupted'}). Your disk was not touched. "
                         "Free about 70 MB if space is short, then start again") from error
    print("boot.img was the original from the ZIP. It is prepared for this workspace again.", flush=True)
    return None
