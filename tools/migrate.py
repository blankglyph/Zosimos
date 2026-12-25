"""Move a collection to another disk of the same workspace.

The target disk is built a second time in a new file, with the collection
added, and checked. One replacement of mounts.json then switches to that file
and to the collection on it. Until then the workspace keeps its old files, which
nothing here writes to. An interrupted move therefore leaves a workspace that
works, and nothing has to be resumed.

A file left behind is removed by a later move, and only if it is exactly the
file recorded in one of two places:
  pairing.json  "prepared_for" on the entry of a new file that mounts.json
                does not name. No session ever used it.
  mounts.json   "replaced" on a disk, for the file it had before the switch.
"""
from contextlib import contextmanager
import errno
import json
import os
import stat

import pairing
from volume import PAGE, Volume, check, lay_out, publish, write_at

KEPT = "Nothing was changed."


def command(folder, collection, target):
    return f"{pairing.tool(folder)} migrate @{collection} {target}"


def unfinished(folder, state):
    """v0.1.0 worked on the disks in place and left this note when it was interrupted."""
    job = state["migration"]
    return (f"an older version left its move of @{job['collection']} to another disk unfinished. No document is lost. "
            f"Finish it with {command(folder, job['collection'], job['target'])}")


def plural(n, word):
    return f"{n} {word}{'' if n == 1 else 's'}"


def migrate(folder, state, collection, target, disks):
    """The caller holds the workspace lock. Every refusal comes before the first change."""
    try:
        checked = examined(folder, state, collection, target, disks)
    except KeyboardInterrupt:
        raise ValueError(f"interrupted. {KEPT}") from None
    if checked:
        move(folder, state, collection, target, disks.entries, *checked)


def examined(folder, state, collection, target, disks):
    """Look at both disks and plan the copy. Return nothing if the collection is already there."""
    by_id = {disk["id"]: (disk, image) for disk, image in zip(state["disks"], disks.images)}
    source, job = state["bindings"][collection], state.get("migration")
    if job:
        check((job["collection"], job["source"], job["target"]) == (collection, source, target),
              f"{unfinished(folder, state)}. {KEPT}")
    if source == target:
        return already(folder, state, collection, by_id[target][1], disks)
    (_, original), (disk, old) = by_id[source], by_id[target]
    disks.require(original.name, old.name)
    for image in (original, old):
        check(not image.in_use(), f"{image.name} is in use by another program, perhaps a VM that is still running. {KEPT}")
        image.before = image.snapshot()
    src, dst = opened(original, source), opened(old, target)
    tree, there = contents(src, collection, original.name), contents(dst, collection, old.name)
    sound(dst, old.name)
    if there and not job:
        raise ValueError(f"@{collection} on {old.name} is not empty. It may hold the originals of an earlier move. "
                         f"{KEPT} To look inside, use {pairing.tool(folder)} export @{collection} NEW_FOLDER --volume {target}")
    # The note alone does not prove that these came from that move. Only what the original also has can stay unasked.
    differs = [key for key, entry in there.items() if tree.get(key) != entry]
    if differs:
        shown = ", ".join("@"+key for key in differs[:3])+(f" and {len(differs)-3} more" if len(differs) > 3 else "")
        raise ValueError(f"{old.name} holds something that differs from the original: {pairing.plain(shown, 200)}. It may be newer work, so this move cannot be "
                         f"finished automatically. {KEPT}\nSave both versions, then compare them:\n"
                         f"  {pairing.tool(folder)} export @{collection} NEW_FOLDER --volume {source}\n"
                         f"  {pairing.tool(folder)} export @{collection} OTHER_NEW_FOLDER --volume {target}\n"
                         "To go on working, create a new workspace and import what you want to keep.")
    try:
        plan = lay_out(dst, [(key, *entry) for key, entry in tree.items() if key not in there])
    except ValueError as error:
        raise ValueError(f"{old.name} has no room for @{collection} ({error}). {KEPT}") from error
    return original, disk, old, dst, tree, plan


def move(folder, state, collection, target, entries, original, disk, old, dst, tree, plan):
    documents = plural(sum(data is not None for data, _ in tree.values()), "document")
    print(f"Copying {documents} to {old.name}. The workspace stays as it is until the copy is checked.", flush=True)
    new = None
    try:
        notes = tidy(folder, state, entries)
        with prepared(folder, state, entries, old) as new:
            fill(new, old, dst, plan)
            compare(Volume(new.path, held=new.fd), dst, tree, new, old)
            entries[new.name] = dict(file=new.identity, prepared_for=old.name, **pairing.closing(new.fd))
            pairing.save(folder, entries)
            for image in (original, old):
                check(image.in_place() and image.snapshot() == image.before and not image.in_use(), f"{image.name} was changed or moved meanwhile")
            check(new.in_place() and pairing.matches(new.fd, entries[new.name]), f"{new.name} was changed or moved meanwhile")
            check(json.loads((folder/"mounts.json").read_text()) == state and pairing.read(folder) == (entries, None), "the workspace records changed meanwhile")
            moved = {key: value for key, value in state.items() if key != "migration"} | dict(
                disks=[d if d is not disk else d | dict(name=new.name, replaced=dict(name=old.name, file=old.identity, **pairing.closing(old.fd)))
                       for d in state["disks"]], bindings=state["bindings"] | {collection: target})
            # The one step that moves the collection. Before it the old files count, after it the new one.
            pairing.publish(folder/"mounts.json", moved)
    except (Exception, KeyboardInterrupt) as error:
        reason = str(error) or ("it was interrupted" if isinstance(error, KeyboardInterrupt) else type(error).__name__)
        # Only the inventory knows whether this came before or after that step. Never remove a file it names.
        if new is not None and any(d["name"] == new.name for d in json.loads((folder/"mounts.json").read_text())["disks"]):
            raise ValueError(f"@{collection} was switched to its new disk, but this computer could not confirm that a power cut would not undo it "
                             f"({reason}). Both files are kept. Run the same command again") from error
        left = abandon(folder, entries, new)
        raise ValueError(f"@{collection} was not moved: {reason}. The workspace works as before.{left}") from error

    said = (f"Moved @{collection}, {documents}. Its disk file is now {new.name} instead of {old.name}. "
            f"The original documents stay on {original.name}.")
    try:
        notes += tidy(folder, moved, entries)
    except (OSError, KeyboardInterrupt) as error:
        notes.append(f"{old.name} is no longer used, but could not be removed ({error or 'interrupted'}). The next move removes it, or you can delete it.")
    print(said, *notes, sep="\n")


def opened(image, identity):
    try:
        volume = Volume(image.path, held=image.fd)
    except (ValueError, OSError) as error:
        raise ValueError(f"{image.name} cannot be used ({error}). {KEPT}") from error
    check(volume.identity == identity, f"{image.name} belongs to another workspace. {KEPT}")
    return volume


def contents(volume, collection, name):
    """Read and check everything below a collection, parents first. A directory has no data."""
    found = {}
    for key, oid in sorted(volume.paths.items()):
        if key.startswith(collection+"/"):
            try:
                found[key] = (None, 0) if volume.entries[oid][2] else (volume.read(key), volume.entries[oid][5])
            except (ValueError, OSError) as error:
                raise ValueError(f"@{pairing.plain(key, 200)} on {name} is damaged ({error}). {KEPT}") from error
    return found


def sound(volume, name):
    try:
        volume.verify()
    except (ValueError, OSError) as error:
        raise ValueError(f"{name} has a damaged document or app ({error}). {KEPT}") from error


def already(folder, state, collection, image, disks):
    """A repeated command after a finished move. Look, make sure it lasts, and leave every file alone."""
    disks.require(image.name)
    sound(opened(image, state["bindings"][collection]), image.name)
    for name in (image.name, pairing.RECORD, "mounts.json", "."):
        fd = os.open(folder/name, os.O_RDONLY)
        try:
            os.fsync(fd)  # An earlier attempt may have ended before it could confirm this.
        finally:
            os.close(fd)
    print(f"@{collection} already uses this disk ({image.name}). {KEPT}")
    for name, record in leftovers(state, disks.entries).items():
        with evidence(folder, name, record) as fd:
            if fd is not None:
                print(f"{name} is left from an earlier move and no longer used. The next move removes it, or you can delete it.")


@contextmanager
def prepared(folder, state, entries, old):
    """An empty file with a name that nobody uses. It is recorded before it gets that name, so a leftover is never a riddle."""
    used, n = {disk["name"] for disk in state["disks"]} | entries.keys(), 0
    while (name := f"volume-{n}.img") in used or os.path.lexists(folder/name):
        n += 1
    try:
        fd = os.open(folder, os.O_TMPFILE | os.O_RDWR | os.O_CLOEXEC, 0o600)
    except OSError as error:
        if error.errno not in (errno.EOPNOTSUPP, errno.EISDIR, errno.EINVAL):
            raise
        raise ValueError("this filesystem cannot create a file before naming it, which a safe move needs") from error
    try:
        os.fchmod(fd, stat.S_IMODE(os.fstat(old.fd).st_mode))
        identity = pairing.file_identity(fd)
        check(identity, "this filesystem gives files no lasting identity")
        entries[name] = dict(file=identity, state="preparing", prepared_for=old.name)
        pairing.save(folder, entries)
        os.link(f"/proc/self/fd/{fd}", folder/name, follow_symlinks=True)
        new = pairing.Image(folder, dict(name=name))
        try:
            check(new.fd is not None and pairing.file_identity(new.fd) == identity, f"{name} was replaced meanwhile")
            new.identity = identity
            yield new
        finally:
            if new.fd is not None:
                os.close(new.fd)
    finally:
        os.close(fd)


def fill(new, old, dst, plan):
    """Copy the old file and add the collection as its next revision. Holes stay holes."""
    index, data_at, next_id = plan
    size, step = dst.blocks*PAGE, 64*1024
    os.ftruncate(new.fd, size)
    with open(new.fd, "r+b", buffering=0, closefd=False) as f:
        for at in range(0, size, step):
            data = os.pread(old.fd, step, at)
            check(len(data) == min(step, size-at), f"{old.name} could not be read completely")
            if data.count(0) != len(data):
                f.seek(at)
                check(f.write(data) == len(data), "short write")
        for first, data in data_at:
            write_at(f, first, data)
        publish(f, dst.identity, dst.generation+1, next_id, dst.blocks, index)
    # Read the check below from the disk, not from memory.
    os.posix_fadvise(new.fd, 0, 0, os.POSIX_FADV_DONTNEED)


def compare(built, dst, tree, new, old):
    """The new file holds every object of the checked old one, bit for bit, and the whole collection. Nothing else."""
    check(built.paths.keys() == dst.paths.keys() | tree.keys() and built.seals == dst.seals
          and built.read_registrations() == dst.read_registrations(), "the new disk does not match the old one")
    for oid, row in dst.entries.items():
        now, (_, _, directory, start, size, *_) = built.entries[oid], row
        # Only a directory that gained an entry has a new revision.
        check(now[:7] == row[:7] and now[8] == row[8] and (now[7] == row[7] or directory and now[7] > row[7]), "an entry changed on the new disk")
        check(os.pread(new.fd, size, start*PAGE) == os.pread(old.fd, size, start*PAGE), "a document changed on the new disk")
    for key, (data, checksum) in tree.items():
        _, _, directory, start, size, now, *_ = built.entries[built.paths[key]]
        check(directory == (data is None) and (directory or now == checksum and os.pread(new.fd, size, start*PAGE) == data), f"@{key} was not copied correctly")


def leftovers(state, entries):
    """Files that a move recorded and that the workspace does not use, with what was recorded about each."""
    used = {disk["name"] for disk in state["disks"]}
    found = {name: entry for name, entry in entries.items() if "prepared_for" in entry}
    found |= {disk["replaced"]["name"]: disk["replaced"] for disk in state["disks"] if "replaced" in disk}
    return {name: entry for name, entry in found.items() if name not in used}


@contextmanager
def evidence(folder, name, record):
    """The open file if it is exactly the recorded one, otherwise None."""
    image = pairing.Image(folder, dict(name=name))
    try:
        # An unfinished new file has no final size or time. Nothing ever used it.
        known = image.reason is None and image.in_place() and not image.in_use() and (
            pairing.file_identity(image.fd) == record.get("file") if record.get("state") == "preparing" else pairing.matches(image.fd, record))
        yield image.fd if known else None
    finally:
        if image.fd is not None:
            os.close(image.fd)


def tidy(folder, state, entries):
    """Remove what earlier moves left, then forget it. Every step can be repeated. Return what the person should know."""
    notes, found = [], leftovers(state, entries)
    for name, record in found.items():
        with evidence(folder, name, record) as fd:
            if fd is not None:
                os.unlink(folder/name)
            elif os.path.lexists(folder/name):
                notes.append(f"{name} is no longer part of this workspace. It was left alone, because it changed since the move or another program has it open.")
    marked = [name for name, entry in entries.items() if "prepared_for" in entry]
    if found or marked:
        for name in found:
            entries.pop(name, None)
        for name in marked:
            if name in entries:
                del entries[name]["prepared_for"]
        pairing.save(folder, entries)
    if any("replaced" in disk for disk in state["disks"]):
        for disk in state["disks"]:
            disk.pop("replaced", None)
        pairing.publish(folder/"mounts.json", state)
    return notes


def abandon(folder, entries, new):
    """Take back an unfinished new file as far as possible. Whatever stays is recorded and unused."""
    try:
        for name in [name for name, entry in entries.items() if entry.get("state") == "preparing" or new is not None and name == new.name]:
            with evidence(folder, name, entries[name]) as fd:
                if fd is not None:
                    os.unlink(folder/name)
            if not os.path.lexists(folder/name):
                del entries[name]
        pairing.save(folder, entries)
    except (OSError, KeyboardInterrupt) as error:
        return f" An unused file may remain ({error or 'interrupted'}). The next move removes it."
    return ""
