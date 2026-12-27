"""Move a collection to another disk with the public command, and stop it everywhere.

Each case runs tools/storage.py as a person would. A stopped move is always
followed by a real second and third run. The workspaces hold documents with a
history, an installed app and private builds on both disks. The older moves are
made and interrupted by v0.1.0's own tools.
"""
from concurrent.futures import ThreadPoolExecutor
import fcntl
import os
from pathlib import Path
import re
import shlex
import signal
import struct
import subprocess
import sys
import tempfile

from fixture_io import copy_entry
from bundle import BUILD
import pairing
import storage
from test_convert import everything, used
from test_legacy import CUT, Suite, contents, disk, record, state
from test_older import serial_flags, serial_session
from volume import BANK, DATA, ENTRY, NAMES, PAGE, Volume, append, create, digest, publish, write_at

# Run the real command and stop it before its nth step: by a kill, by Ctrl+C or with an error from the system.
STEPS = """
import errno, os, runpy, signal, sys
sys.path.insert(0, "tools")
import volume
stop, how, count = int(sys.argv[1]), sys.argv[2], 0
def before(call, when=lambda *a: True):
    def step(*args, **kw):
        global count
        count += when(*args)
        if count == stop and when(*args):
            if how == "error": raise OSError(errno.ENOSPC, os.strerror(errno.ENOSPC))
            os.kill(os.getpid(), signal.SIGKILL if how == "kill" else signal.SIGINT)
        return call(*args, **kw)
    return step
for name in "fsync replace link unlink ftruncate fchmod".split(): setattr(os, name, before(getattr(os, name)))
os.pread = before(os.pread, lambda fd, size, at: size == 65536 and at % (4 << 20) == 0)
volume.write_at = before(volume.write_at)
sys.argv = ["tools/storage.py", *sys.argv[3:]]
try: runpy.run_path("tools/storage.py", run_name="__main__")
finally: print("STEPS", count, file=sys.stderr)
"""
TAKES = {"projects/note": b"fourth version", "projects/song": None, "projects/song/take one": b"take\n"*3000}
JUNK = re.compile(r"tmp\w{8}")  # What a kill inside the atomic replacement of a small record can leave.


def write_new(path, identity, rows, generation, next_id, blocks=4096):
    """The same rows as test_convert.write_old in the current format."""
    index, first = bytearray(PAGE*BANK), DATA
    with path.open("wb", buffering=0) as f:
        f.truncate(blocks*PAGE)
        for place, oid, parent, revision, data, token, name in rows:
            size = len(data or b"")
            ENTRY.pack_into(index, place*ENTRY.size, oid, parent, revision, size, first if size else 0, digest(data) if size else 0,
                            token, data is None, len(name), name)
            if size:
                write_at(f, first, data)
            first += (size+PAGE-1)//PAGE
        publish(f, identity, generation, next_id, blocks, index, fresh=True)


def target_rows(*args, **kw):
    """The target disk has its own history, but nothing in @projects."""
    path, identity, rows, *rest = args
    write_new(path, identity, [row for row in rows if row[1] not in (6, 12, 13)], *rest, **kw)


def template(s, *kinds):
    """A workspace that v0.1.0 made and used. Each copy is recorded before the test, as its owner would."""
    folder = s.new(*(kinds or ("ssd", "hdd")))
    used(disk(folder), app=b"source app 16byt", write=write_new)
    used(disk(folder, 1), app=b"target app 16byt", write=target_rows)
    if len(kinds) > 2:
        used(disk(folder, 2), app=b"third  app 16byt", write=write_new)
    assert len({d["name"] for d in state(folder)["disks"]}) == len(kinds or "ab")
    return folder


def ready(folder):
    """Record the disks, as the owner of an older workspace does once."""
    _, error = record(folder)
    assert not error, error
    return folder


def fresh(s, whole):
    return ready(s.copy(whole))


def current(s, fill):
    """A workspace of this version, whose disks may have any size. fill gets the empty disks and may replace them."""
    s.count += 1
    folder = s.base/f"workspace-{s.count}"
    folder.mkdir()
    (folder/"lock").touch()
    now = storage.create_inventory(folder, ["ssd", "hdd"])
    fill(folder, now)
    for d in now["disks"]:
        d["blocks"] = (folder/d["name"]).stat().st_size//PAGE
    pairing.pair(folder, now)
    pairing.publish(folder/"mounts.json", now)
    return folder


def running(file):
    """Hold a disk the way QEMU does."""
    fcntl.fcntl(file, fcntl.F_OFD_SETLK, struct.pack("hhqqi4x", fcntl.F_WRLCK, os.SEEK_SET, 0, 0, 0))


def target(folder):
    return next(d["id"] for d in state(folder)["disks"] if d["kind"] == "hdd")


def bound(folder, collection="projects"):
    """The file that this workspace uses for a collection now."""
    now = state(folder)
    return folder/next(d["name"] for d in now["disks"] if d["id"] == now["bindings"][collection])


def tree(folder, collection="projects"):
    v = Volume(bound(folder, collection))
    v.verify()
    return {key: None if v.entries[oid][2] else v.read(key) for key, oid in v.paths.items() if key.startswith(collection+"/")}


def move(s, folder, collection="projects", to=None):
    return s.now("migrate", "@"+collection, to or target(folder), folder=folder)


def stopped_move(folder, stop, how="kill"):
    """Return what the command said, and how many steps it took if it was not killed."""
    done = subprocess.run([sys.executable, "-c", STEPS, str(stop), how, "--folder", folder, "migrate", "@projects", str(target(folder))],
                          capture_output=True, text=True)
    count = re.search(r"STEPS (\d+)\n", done.stderr)
    return done.returncode, done.stdout, done.stderr.replace(count[0], "") if count else done.stderr, int(count[1]) if count else 0


def recognized(folder):
    """The launcher would attach every disk of this workspace and start it."""
    with pairing.workspace(folder, state(folder)) as held:
        return "migration" not in state(folder) and [i.reason for i in held.images] == [None]*len(held.images)


def exports(s, folder, *, more=()):
    """A person can get at the collection and at the other one on the target disk."""
    s.count += 1
    out = s.base/f"export-{s.count}-{folder.name}"
    out.mkdir()
    for collection in ("projects", "archive", *more):
        done = s.now("export", "@"+collection, out/collection, folder=folder)
        assert (done.returncode, done.stderr) == (0, ""), done.stderr
    assert (out/"projects/note").read_bytes() == b"fourth version" and (out/"projects/song/take one").read_bytes() == b"take\n"*3000
    assert (out/"archive/empty").read_bytes() == b""


def complete(folder, held, name="volume-2.img"):
    """The collection is on the target disk with everything that was there before. The original is as it was."""
    before = Volume(held/"volume-1.img")
    now, target_id = state(folder), target(folder)
    assert now["bindings"] == state(held)["bindings"] | dict(projects=target_id)
    assert {k: v for k, v in now.items() if k not in ("bindings", "disks")} == {k: v for k, v in state(held).items() if k not in ("bindings", "disks")}
    assert disk(folder).read_bytes() == disk(held).read_bytes() and bound(folder).name == name
    after = Volume(bound(folder))
    old, new = everything(before), everything(after)
    assert tree(folder) == TAKES and new[0] == old[0] == target_id and new[1] == old[1]+1 and new[2] == old[2]+len(TAKES) and new[4:6] == old[4:6]
    assert {k: v for k, v in new[3].items() if not k.startswith("projects/")} == old[3]
    # Same IDs, names, revisions, sizes, places and save marks. Only @projects itself gained entries.
    assert all(new[6][oid] == row or oid == 3 and new[6][oid] == (*row[:6], row[6]+2, row[7]) for oid, row in old[6].items())
    assert all(new[7][oid] == data for oid, data in old[7].items())
    assert recognized(folder)


def moved(s):
    """An uninterrupted move, repeated. Three disks, a disk's file mode and holes, and an earlier move's originals."""
    whole = template(s, "ssd", "hdd", "nvme-ssd")
    folder = fresh(s, whole)
    disk(folder, 1).chmod(0o640)
    ssd, third = [next(d for d in state(folder)["disks"] if d["kind"] == kind) for kind in ("ssd", "nvme-ssd")]
    # Work goes to the NVMe disk by default. Bring @projects to the first disk's place in this test.
    assert state(folder)["bindings"]["projects"] == third["id"]
    held = contents(folder)
    done = move(s, folder)
    assert done.returncode == 0 and not done.stderr, done
    assert re.fullmatch(r"Copying 2 documents to volume-1\.img\. The workspace stays as it is until the copy is checked\.\n"
                        r"Moved @projects, 2 documents\. Its disk file is now volume-3\.img instead of volume-1\.img\. "
                        r"The original documents stay on volume-2\.img\.\n", done.stdout), done.stdout
    after = contents(folder)
    assert after.keys() == held.keys()-{"volume-1.img"} | {"volume-3.img"} and tree(folder) == TAKES and recognized(folder)
    assert all(after[name] == held[name] for name in ("volume-0.img", "volume-2.img", "lock"))
    assert (disk(folder, 3).stat().st_mode & 0o777, disk(folder, 3).stat().st_nlink) == (0o640, 1)
    assert disk(folder, 3).stat().st_blocks*512 < 1 << 20, "the holes of the image were filled"
    assert all("replaced" not in d for d in state(folder)["disks"]) and "prepared_for" not in (folder/pairing.RECORD).read_text()
    for _ in range(2):
        done = move(s, folder)
        assert (done.returncode, done.stderr, done.stdout) == (0, "", "@projects already uses this disk (volume-3.img). Nothing was changed.\n"), done
        assert contents(folder) == after
    # The originals can still be read, and are why the collection cannot simply go back there.
    done = move(s, folder, to=third["id"])
    assert done.returncode == 1 and "is not empty" in done.stderr and "Nothing was changed." in done.stderr and contents(folder) == after
    command = shlex.split(re.search(r"use python3 (.*)", done.stderr)[1].replace("NEW_FOLDER", str(s.base/"originals")))
    assert subprocess.run([sys.executable, *command]).returncode == 0
    assert (s.base/"originals/song/take one").read_bytes() == TAKES["projects/song/take one"]
    # The next move of the same disk takes the free name again.
    done = move(s, folder, "downloads")
    assert done.returncode == 0 and "Moved @downloads, 0 documents" in done.stdout and bound(folder).name == "volume-1.img", done
    assert tree(folder) == TAKES and recognized(folder) and not disk(folder, 3).exists()


def after_stop(s, whole, folder, stop, *, again=0):
    """The workspace works, the same command finishes, and once more it changes nothing."""
    held = contents(folder)
    switched = state(folder)["bindings"]["projects"] == target(folder)
    assert recognized(folder) and tree(folder) == TAKES, stop
    exports(s, folder)
    assert contents(folder) == held, "reading changed the workspace"
    if again:  # Stop the second run as well.
        assert stopped_move(folder, again)[0] in (-signal.SIGKILL, 0)
        assert recognized(folder) and tree(folder) == TAKES, (stop, again)
        held, switched = contents(folder), state(folder)["bindings"]["projects"] == target(folder)
    done = move(s, folder)
    assert (done.returncode, done.stderr) == (0, ""), (stop, again, done.stderr)
    if switched:
        assert "already uses this disk" in done.stdout and "Nothing was changed." in done.stdout and contents(folder) == held, (stop, done.stdout)
        old = held.keys() & {"volume-1.img"}
        assert ("volume-1.img is left from an earlier move" in done.stdout) == bool(old), done.stdout
    else:
        assert "Moved @projects" in done.stdout, done.stdout
        assert not {name for name in contents(folder) if name.startswith("volume-")}-{"volume-0.img", bound(folder).name}, stop
    complete(folder, whole, bound(folder).name)
    held = contents(folder)
    done = move(s, folder)
    assert done.returncode == 0 and "Nothing was changed." in done.stdout and contents(folder) == held, (stop, done)
    # Nothing else is left but the small file of a killed record, and the replaced disk until the next move.
    extra = held.keys()-{"lock", "mounts.json", pairing.RECORD, "volume-0.img", bound(folder).name}
    assert all(JUNK.fullmatch(name) or switched and name == "volume-1.img" for name in extra), (stop, extra)
    done = move(s, folder, "downloads")
    assert done.returncode == 0 and tree(folder) == TAKES and recognized(folder), (stop, done.stderr)
    assert not any(JUNK.fullmatch(name) is None for name in contents(folder).keys()-{"lock", "mounts.json", pairing.RECORD, "volume-0.img", bound(folder).name}), stop
    return switched


def everywhere(s, how, check):
    """Stop the command before every step, four workspaces at a time."""
    whole = template(s)
    probe = fresh(s, whole)
    code, _, error, total = stopped_move(probe, 0, how)
    assert code == 0 and not error and 25 < total < 60, (code, error, total)
    folders = {stop: fresh(s, whole) for stop in range(1, total+1)}
    with ThreadPoolExecutor(4) as pool:
        results = list(pool.map(lambda stop: check(whole, folders[stop], stop, total), folders))
    # Some stops come before the switch and some after it. Once switched, it stays switched.
    assert not results[0] and results[-1] and results == sorted(results), results


def stopped(s):
    """Killed before each step."""
    def check(whole, folder, stop, total):
        assert stopped_move(folder, stop)[0] == -signal.SIGKILL, stop
        return after_stop(s, whole, folder, stop)
    everywhere(s, "kill", check)


def twice(s):
    """Killed, and the second run killed as well, early, late or in between."""
    def check(whole, folder, stop, total):
        assert stopped_move(folder, stop)[0] == -signal.SIGKILL, stop
        return after_stop(s, whole, folder, stop, again=1+stop*7 % (total+3))
    whole = template(s)
    total = stopped_move(fresh(s, whole), 0)[3]
    folders = {stop: fresh(s, whole) for stop in range(1, total+1)}
    with ThreadPoolExecutor(4) as pool:
        list(pool.map(lambda stop: check(whole, folders[stop], stop, total), folders))


def told(s, how, reason):
    """The command says which of the two states it left."""
    def check(whole, folder, stop, total):
        before = contents(folder)
        code, out, error, _ = stopped_move(folder, stop, how)
        switched = state(folder)["bindings"]["projects"] == target(folder)
        if code == 0:  # The move was done. Only the cleanup did not finish.
            assert switched and "Moved @projects" in out and not error, (how, stop, out, error)
            assert "could not be removed" in out or not disk(folder, 1).exists(), (how, stop, out)
        elif switched:  # Written, but this computer could not confirm it.
            assert code == 1 and "could not confirm" in error and "Run the same command again" in error and disk(folder, 1).exists(), (how, stop, error)
        else:
            assert code == 1 and "@projects was not moved" in error and "The workspace works as before." in error, (how, stop, error)
            assert reason in error, (how, stop, error)
            after = contents(folder)
            assert all(after[name] == before[name] for name in ("volume-0.img", "volume-1.img"))
            assert "An unused file may remain" in error or after.keys() == before.keys(), (how, stop, after.keys())
        assert "Traceback" not in error
        return after_stop(s, whole, folder, stop)
    everywhere(s, how, check)


def cancelled(s):
    """Ctrl+C at each step."""
    told(s, "interrupt", "it was interrupted")


def failed(s):
    """A full host disk or a failed sync at each step."""
    told(s, "error", "No space left on device")


def between(s):
    """Work saved after an interruption and before the next try is kept, wherever the move had got to."""
    whole, new = template(s), s.base/"new"
    new.write_text("saved in between")
    total = stopped_move(fresh(s, whole), 0)[3]
    seen = set()
    for stop in (2, total//3, total//2, total-10, total-8, total-6, total-3, total):
        folder = fresh(s, whole)
        assert stopped_move(folder, stop)[0] == -signal.SIGKILL
        switched = state(folder)["bindings"]["projects"] == target(folder)
        seen.add(switched)
        for key in ("@projects/later", "@archive/later", "@home/later"):
            done = s.now("import", new, key, folder=folder)
            assert done.returncode == 0, (stop, key, done.stderr)
        held = contents(folder)
        done = move(s, folder)
        assert done.returncode == 0 and (contents(folder) == held) == switched, (stop, done)
        assert tree(folder) == TAKES | {"projects/later": b"saved in between"}, stop
        assert tree(folder, "archive") == {"archive/empty": b"", "archive/later": b"saved in between"}, stop
        assert Volume(bound(folder, "home")).read("home/later") == b"saved in between" and recognized(folder)
        # A later move removes the outdated file and not the one with the new work.
        assert move(s, folder, "downloads").returncode == 0 and tree(folder)["projects/later"] == b"saved in between", stop
        assert len([name for name in contents(folder) if name.startswith("volume-")]) == 2, stop
    assert seen == {False, True}


def finishing(message):
    """The command that a refusal tells the person to run, as they would paste it."""
    return [sys.executable, *shlex.split(re.search(r"Finish it with python3 ([^\n]*?)(?:\. Nothing|\.?\n|\.?$)", message)[1])]


def meanwhile(s):
    """Something else changes a file while the move prepares its copy, or the copy goes wrong. Nothing is switched."""
    whole = template(s)
    meddle = """
import json, os, runpy, sys
sys.path.insert(0, "tools")
import migrate, volume
from fixture_io import copy_image
from pathlib import Path
what, place, folder = sys.argv[1], int(sys.argv[2]), Path(sys.argv[3])
def flip(path, at=-1):
    with path.open("r+b") as f:
        f.seek(at, 2 if at < 0 else 0); old = f.read(1); f.seek(at, 2 if at < 0 else 0); f.write(bytes([old[0] ^ 1]))
def swap(path):
    new = path.with_suffix(".new")
    copy_image(path, new)
    new.replace(path)
def after(call, act):
    def step(*args, **kw):
        result = call(*args, **kw); act(); return result
    return step
acts = dict(source=lambda: flip(folder/"volume-0.img"), target=lambda: flip(folder/"volume-1.img"), renamed=lambda: swap(folder/"volume-0.img"),
            mounts=lambda: (folder/"mounts.json").write_text(json.dumps(json.loads((folder/"mounts.json").read_text()) | dict(pin={}, note="other"))))
if what in acts: migrate.compare = after(migrate.compare, acts[what])
if what == "copy": migrate.fill = after(migrate.fill, lambda: flip(folder/"volume-2.img", place))
if what == "recorded":  # After the new file's own record was closed.
    save, calls = migrate.pairing.save, []
    migrate.pairing.save = after(save, lambda: (calls.append(1), len(calls) == 2 and flip(folder/"volume-2.img")))
sys.argv = ["tools/storage.py", "--folder", *sys.argv[3:]]
runpy.run_path("tools/storage.py", run_name="__main__")
"""
    folder = fresh(s, whole)
    assert move(s, folder).returncode == 0
    new = Volume(disk(folder, 2))
    first = {key: new.entries[new.paths[key]][3]*PAGE for key in ("projects/song/take one", "home/greet.pkg")}
    for what, at, reason in (("source", 0, "volume-0.img was changed or moved meanwhile"), ("target", 0, "volume-1.img was changed or moved meanwhile"),
                             ("renamed", 0, "volume-0.img was changed or moved meanwhile"), ("mounts", 0, "records changed meanwhile"),
                             ("recorded", 0, "volume-2.img was changed or moved meanwhile"),
                             ("copy", first["projects/song/take one"], "was not copied correctly"), ("copy", first["home/greet.pkg"], "a document changed on the new disk")):
        folder = fresh(s, whole)
        held = contents(folder)
        done = subprocess.run([sys.executable, "-c", meddle, what, str(at), folder, "migrate", "@projects", str(target(folder))], capture_output=True, text=True)
        assert done.returncode == 1 and reason in done.stderr and "@projects was not moved" in done.stderr, (what, at, done.returncode, done.stderr)
        assert state(folder)["bindings"] == state(whole)["bindings"], what
        now = contents(folder)
        touched = {"source": "volume-0.img", "renamed": "volume-0.img", "target": "volume-1.img"}.get(what)
        assert all(now[name] == held[name] for name in ("volume-0.img", "volume-1.img") if name != touched), what
        if what in ("copy", "mounts"):
            assert not disk(folder, 2).exists(), what


def instant(s):
    """Ctrl+C between two system calls, above all in the moment after the switch. A file that the workspace uses is never removed."""
    whole = template(s)
    press = """
import json, os, runpy, sys
sys.path.insert(0, "tools")
import migrate, pairing
what, switched, pressed = sys.argv[1], False, 0
def press(times=1):
    global pressed
    if pressed < times:
        pressed += 1
        raise KeyboardInterrupt
publish, close, loads, snapshot = pairing.publish, os.close, json.loads, pairing.Image.snapshot
def published(path, state):
    global switched
    publish(path, state)
    if path.name == "mounts.json":
        switched = True
        if what in ("published", "twice"): press()
def closed(fd):
    close(fd)
    if switched and what == "leaving": press()
def loaded(text):
    if switched and what == "twice": press(2)
    return loads(text)
def looked(image):
    if what == "checking": press()
    return snapshot(image)
pairing.publish, os.close, json.loads, pairing.Image.snapshot = published, closed, loaded, looked
sys.argv = ["tools/storage.py", *sys.argv[2:]]
runpy.run_path("tools/storage.py", run_name="__main__")
"""
    for what in ("checking", "published", "leaving", "twice"):
        folder = fresh(s, whole)
        held = contents(folder)
        done = subprocess.run([sys.executable, "-c", press, what, "--folder", folder, "migrate", "@projects", str(target(folder))], capture_output=True, text=True)
        assert done.returncode, (what, done)
        if what == "checking":
            assert done.stderr == "storage: interrupted. Nothing was changed.\n" and contents(folder) == held, done
            continue
        assert "was not moved" not in done.stderr and disk(folder, 1).exists() and disk(folder, 2).exists(), (what, done.stderr, contents(folder).keys())
        if what != "twice":  # Even a second Ctrl+C may only cost the explanation.
            assert "could not confirm" in done.stderr and "Run the same command again" in done.stderr and "Traceback" not in done.stderr, (what, done.stderr)
        assert bound(folder).name == "volume-2.img" and after_stop(s, whole, folder, what)


def older(s):
    """Moves that v0.1.0's own command left unfinished. What it copied stays, and whatever differs is never dropped."""
    whole = template(s)
    kept = fresh(s, whole)  # The same workspace without that move, to compare with.

    def unfinished(stage):
        folder = s.copy(whole)
        done = subprocess.run([sys.executable, "-c", CUT, s.old, folder, str(target(folder)), stage])
        assert done.returncode == 9 and state(folder)["migration"]["collection"] == "projects"
        return folder

    def locked(folder):
        """Reading works, nothing else does, and each refusal names the way out."""
        held = contents(folder)
        exports(s, folder)
        for action in (("run",), ("import", "README.md", "@home/readme"), ("import", "README.md", "@projects/readme"), ("migrate", "@downloads", target(folder))):
            done = s.now(*action, folder=folder)
            assert done.returncode == 1 and "unfinished" in done.stderr, (action, done.stderr)
            assert finishing(done.stderr)[2:] == ["--folder", str(folder), "migrate", "@projects", str(target(folder))], done.stderr
        assert contents(folder) == held
        return finishing(done.stderr)

    stages = "prepared", "projects/note", "projects/song", "projects/song/take one", "verified"
    for n, stage in enumerate(stages):
        folder = unfinished(stage)
        ready(folder)
        copied = tree_on(folder, 1)
        assert len(copied) == min(n, 3)
        before = Volume(disk(folder, 1))
        done = subprocess.run(locked(folder), capture_output=True, text=True)
        assert done.returncode == 0 and "migration" not in state(folder) and tree(folder) == TAKES and recognized(folder), done.stderr
        after = Volume(bound(folder))
        assert all(after.entries[oid][:6] == row[:6] for oid, row in before.entries.items()), "an earlier copy was replaced"
        assert disk(folder).read_bytes() == disk(kept).read_bytes()

    # The original gained a document meanwhile. Nothing differs, so the move can finish with it.
    folder = unfinished("projects/note")
    append(Volume(disk(folder)), "projects/late", b"added later")
    ready(folder)
    assert move(s, folder).returncode == 0 and tree(folder) == TAKES | {"projects/late": b"added later"}

    def rewrite(path, key, data):
        """A newer save of the same document, as a guest makes it."""
        v = Volume(path)
        index, oid = v.index.copy(), v.paths[key]
        slot = v.entries[oid][6]*ENTRY.size
        row = list(ENTRY.unpack_from(index, slot))
        first = max(v.used)+1
        with path.open("r+b", buffering=0) as f:
            write_at(f, first, data)
            row[2:6] = row[2]+1, len(data), first, digest(data)
            ENTRY.pack_into(index, slot, *row)
            publish(f, v.identity, v.generation+1, v.next_id, v.blocks, index)
        assert Volume(path).read(key) == data

    conflicts = {
        "newer on the target": lambda f: rewrite(disk(f, 1), "projects/note", b"edited on the target"),
        "newer original": lambda f: rewrite(disk(f), "projects/note", b"edited original"),
        "more on the target": lambda f: append(Volume(disk(f, 1)), "projects/own", b"independent work"),
    }
    for name, change in conflicts.items():
        folder = unfinished("projects/note")
        change(folder)
        ready(folder)
        locked(folder) if name != "newer original" else None
        held, sides = contents(folder), (tree_on(folder, 0), tree_on(folder, 1))
        done = move(s, folder)
        assert done.returncode == 1 and contents(folder) == held, (name, done)
        assert "Nothing was changed." in done.stderr and ("@projects/own" if "more" in name else "@projects/note") in done.stderr, (name, done.stderr)
        # Both versions come out with exactly the commands it printed.
        lines = re.findall(r"^  python3 (.*)$", done.stderr, re.M)
        assert len(lines) == 2, done.stderr
        for n, (line, side) in enumerate(zip(lines, sides)):
            out = s.base/f"{name}-{n}".replace(" ", "-")
            subprocess.run([sys.executable, *shlex.split(re.sub(r"(OTHER_)?NEW_FOLDER", str(out), line))], check=True)
            assert {"projects/"+str(f.relative_to(out)): f.read_bytes() for f in out.rglob("*") if f.is_file()} == {k: v for k, v in side.items() if v is not None}, name
        assert contents(folder) == held


def tree_on(folder, n):
    v = Volume(disk(folder, n))
    return {key: None if v.entries[oid][2] else v.read(key) for key, oid in v.paths.items() if key.startswith("projects/")}


def interrupted_older(s):
    """The command that finishes v0.1.0's move is stopped as well."""
    whole = template(s)
    done = subprocess.run([sys.executable, "-c", CUT, s.old, whole, str(target(whole)), "projects/note"])
    assert done.returncode == 9
    code, _, error, total = stopped_move(fresh(s, whole), 0)
    assert code == 0, error
    folders = {stop: fresh(s, whole) for stop in range(1, total+1)}

    def check(stop):
        folder = folders[stop]
        partial = Volume(disk(folder, 1)).entries
        assert stopped_move(folder, stop)[0] == -signal.SIGKILL
        switched = state(folder)["bindings"]["projects"] == target(folder)
        assert ("migration" in state(folder)) != switched and tree(folder) == TAKES, stop
        exports(s, folder)
        held = contents(folder)
        done = move(s, folder)
        assert done.returncode == 0 and (contents(folder) == held) == switched and tree(folder) == TAKES and recognized(folder), (stop, done)
        assert all(Volume(bound(folder)).entries[oid][:6] == row[:6] for oid, row in partial.items()), stop
        return switched
    with ThreadPoolExecutor(4) as pool:
        results = list(pool.map(check, folders))
    assert not results[0] and results[-1] and results == sorted(results)


def refused(s, folder, *reasons, collection="projects"):
    held = contents(folder)
    done = move(s, folder, collection)
    assert done.returncode == 1 and contents(folder) == held and not done.stdout, (reasons, done)
    assert all(reason in done.stderr for reason in reasons) and "Traceback" not in done.stderr, (reasons, done.stderr)


def unrecognized(s):
    """Another file, a changed one, an unfinished session or a running VM. Before a move and after a finished one."""
    whole = template(s)

    def replaced(path):
        copy_entry(path, path.with_suffix(".new"))
        os.replace(path.with_suffix(".new"), path)

    def changed(path):
        with path.open("r+b") as f:
            f.seek(-1, 2)
            f.write(b"!")

    def linked(path):
        os.link(path, s.base/f"link-{path.parent.name}-{path.name}")

    def pointed(path):
        path.rename(path.with_suffix(".other"))
        path.symlink_to(path.with_suffix(".other"))

    def missing(path):
        path.rename(path.with_suffix(".other"))

    for n, damage in enumerate((replaced, changed, linked, pointed, missing)):
        for finished in (False, True):
            for side in (0, 1):
                folder = fresh(s, whole)
                if finished:
                    assert move(s, folder).returncode == 0
                path = bound(folder) if side else disk(folder)
                damage(path)
                if finished and not side:  # The original no longer matters.
                    held = contents(folder)
                    done = move(s, folder)
                    assert done.returncode == 0 and "Nothing was changed." in done.stdout and contents(folder) == held, (damage, done)
                else:
                    refused(s, folder, path.name)
    # A session that did not close, or a VM that still has the disk.
    for side in (0, 1):
        folder = fresh(s, whole)
        with pairing.workspace(folder, state(folder)) as held:
            held.begin()
        refused(s, folder, "did not close normally")
        folder = fresh(s, whole)
        with disk(folder, side).open("r+b") as f:
            running(f)
            refused(s, folder, disk(folder, side).name, "in use by another program", "Nothing was changed.")
        assert move(s, folder).returncode == 0
    # Damaged documents, on either disk, are found before anything is written.
    for side, key in ((0, "projects/song/take one"), (1, "home/greet.pkg")):
        def damaged(folder, now):
            used(disk(folder), write=write_new)
            used(disk(folder, 1), write=target_rows)
            volume = Volume(disk(folder, side))
            with disk(folder, side).open("r+b") as f:
                f.seek(volume.entries[volume.paths[key]][3]*PAGE)
                f.write(b"?")
        folder = current(s, damaged)
        refused(s, folder, disk(folder, side).name, "damaged", "Nothing was changed.")
    # Not empty, unknown or without a move: refused before anything is written.
    folder = fresh(s, whole)
    refused(s, folder, "is not empty", "Nothing was changed.", collection="home")
    for args in (("@projects", 12345), ("@nothing", target(folder)), ("@projects", "disk")):
        held = contents(folder)
        done = s.now("migrate", *args, folder=folder)
        assert done.returncode == 1 and "from status" in done.stderr and contents(folder) == held, done


def leftovers(s):
    """Only a file that a move recorded and that nobody touched is removed. Everything else stays and is named."""
    whole = template(s)
    total = stopped_move(fresh(s, whole), 0)[3]
    names = lambda folder: {name for name in contents(folder) if name.startswith("volume-")}

    def stopped_with(name, switched):
        for stop in range(total, 0, -1) if switched else range(total//2, 0, -1):
            folder = fresh(s, whole)
            stopped_move(folder, stop)
            if disk(folder, name).exists() and (state(folder)["bindings"]["projects"] == target(folder)) == switched:
                return folder
        raise AssertionError("no such interruption")

    # Names that already belong to someone else are never taken or removed.
    folder = fresh(s, whole)
    (folder/"volume-2.img").write_text("mine")
    (folder/"volume-3.img").symlink_to("nowhere")
    (folder/"volume-4.img").mkdir()
    assert move(s, folder).returncode == 0 and bound(folder).name == "volume-5.img" and tree(folder) == TAKES
    assert (folder/"volume-2.img").read_text() == "mine" and (folder/"volume-3.img").is_symlink() and (folder/"volume-4.img").is_dir()

    def replaced(path):
        path.unlink()
        path.write_text("someone else's file")

    def edited(path):
        with path.open("r+b") as f:
            f.seek(PAGE*600)
            f.write(b"later work")

    for name, switched, change in ((2, False, replaced), (1, True, replaced), (1, True, edited)):
        folder = stopped_with(name, switched)
        change(disk(folder, name))
        foreign = contents(folder)[f"volume-{name}.img"]
        done = move(s, folder)
        assert done.returncode == 0 and tree(folder) == TAKES, (name, switched, done.stderr)
        done = move(s, folder, "downloads") if switched else done
        assert done.returncode == 0 and f"volume-{name}.img is no longer part of this workspace. It was left alone" in done.stdout, done
        assert contents(folder)[f"volume-{name}.img"] == foreign and recognized(folder) and tree(folder) == TAKES
        done = move(s, folder, "archive" if switched else "projects")
        assert contents(folder)[f"volume-{name}.img"] == foreign, "a later command removed it"
    # Its owner may simply delete the outdated file.
    folder = stopped_with(1, True)
    assert "volume-1.img is left from an earlier move and no longer used. The next move removes it, or you can delete it." in move(s, folder).stdout
    disk(folder, 1).unlink()
    held = contents(folder)
    done = move(s, folder)
    assert done.returncode == 0 and "is left" not in done.stdout and contents(folder) == held and recognized(folder)
    assert move(s, folder, "downloads").returncode == 0 and tree(folder) == TAKES and recognized(folder)
    # A leftover that a program has open stays for now.
    folder = stopped_with(1, True)
    with disk(folder, 1).open("r+b") as f:
        running(f)
        held = disk(folder, 1).stat().st_ino
        done = move(s, folder, "downloads")
        assert done.returncode == 0 and "volume-1.img is no longer part of this workspace. It was left alone" in done.stdout, done
        assert disk(folder, 1).stat().st_ino == held and bound(folder).name != "volume-1.img" and recognized(folder)


def room(s):
    """A target without room is refused before anything is written. Full-sized disks work."""
    def note(folder, size):
        append(Volume(disk(folder)), "projects/note", b"n"*size)

    def replace(folder, now, n, blocks):
        disk(folder, n).unlink()
        create(disk(folder, n), blocks=blocks, identity=now["disks"][n]["id"])
        return Volume(disk(folder, n))

    def small(folder, now):
        """Four free blocks for a document that needs five."""
        note(folder, PAGE*4+1)
        append(replace(folder, now, 1, DATA+8), "archive/big", b"x"*PAGE*4)
    refused(s, current(s, small), "volume-1.img has no room for @projects", "contiguous", "Nothing was changed.")

    def full(folder, now):
        """All 256 places in the table are taken but one, and the move needs two."""
        note(folder, 1)
        append(Volume(disk(folder)), "projects/other", b"")
        rows = [(n, n+1, 0, 1, None, 0, name.encode()) for n, name in enumerate(NAMES)]
        rows += [(n, n+1, 1, 1, b"", 0, b"%d" % n) for n in range(len(NAMES), 255)]
        write_new(disk(folder, 1), now["disks"][1]["id"], rows, 5, 256)
    refused(s, current(s, full), "volume-1.img has no room for @projects", "entry table full")

    parts = [os.urandom(1 << 20)*7 for _ in range(4)]

    def large(folder, now):
        """Two disks of 64 MiB, the largest there are, each with 28 MiB of documents."""
        for n, collection in enumerate(("projects", "archive")):
            volume = replace(folder, now, n, 16384)
            for i, data in enumerate(parts):
                volume = append(volume, f"{collection}/{i}", data[i:])
    folder = current(s, large)
    assert recognized(folder)
    done = move(s, folder)
    assert done.returncode == 0 and "4 documents" in done.stdout, done.stderr
    after = Volume(bound(folder))
    assert after.blocks == 16384 and bound(folder).stat().st_size == 64 << 20
    assert all(after.read(f"{c}/{i}") == data[i:] for c in ("projects", "archive") for i, data in enumerate(parts))
    held = contents(folder)
    done = move(s, folder)
    assert done.returncode == 0 and "Nothing was changed." in done.stdout and contents(folder) == held


def unsupported(s):
    """A filesystem without one of the needed operations gets a plain refusal, not a weaker move."""
    whole = template(s)
    denied = """
import errno, os, runpy, sys
sys.path.insert(0, "tools")
import pairing
what, real = sys.argv[1], os.open
def no(*args, **kw): raise OSError(errno.EPERM, os.strerror(errno.EPERM))
def unnamed(path, flags, *args, **kw):
    if flags & os.O_TMPFILE == os.O_TMPFILE: raise OSError(errno.EOPNOTSUPP, os.strerror(errno.EOPNOTSUPP))
    return real(path, flags, *args, **kw)
if what == "unnamed": os.open = unnamed
if what == "link": os.link = no
if what == "identity":
    known = pairing.file_identity  # The new disk has no name yet when it is asked about.
    pairing.file_identity = lambda fd: known(fd) if os.fstat(fd).st_nlink else None
sys.argv = ["tools/storage.py", *sys.argv[2:]]
runpy.run_path("tools/storage.py", run_name="__main__")
"""
    for what, reason in (("unnamed", "cannot create a file before naming it"), ("link", "Operation not permitted"), ("identity", "no lasting identity")):
        folder = fresh(s, whole)
        held = contents(folder)
        done = subprocess.run([sys.executable, "-c", denied, what, "--folder", folder, "migrate", "@projects", str(target(folder))], capture_output=True, text=True)
        assert done.returncode == 1 and reason in done.stderr and "The workspace works as before." in done.stderr, (what, done.stderr)
        now = contents(folder)
        assert now.keys() == held.keys() and all(now[name] == held[name] for name in held if name.startswith("volume-")), what
        assert recognized(folder) and "preparing" not in (folder/pairing.RECORD).read_text()
        assert move(s, folder).returncode == 0 and tree(folder) == TAKES


def journey(s):
    """Start the ordinary serial system on both sides of the switch, work in it, and only then repeat the command."""
    new, launch = s.base/"new", lambda folder: ["make", "storage-run", f"STORAGE_FOLDER={folder}", f"QEMU_FLAGS={serial_flags()}"]
    new.write_text("from this computer")

    def session(folder, name, *commands):
        said = serial_session(s, name, launch(folder), *commands, kind="migrate")
        assert "offline" not in said and "Zosimos keeps" not in said, said

    def workspace(name):
        folder = s.base/name
        folder.mkdir()
        subprocess.run(["make", "storage-init", f"STORAGE_FOLDER={folder}", "DRIVES=ssd hdd"], check=True, stdout=subprocess.DEVNULL)
        for key in ("@projects/imported", "@archive/imported"):
            assert s.now("import", new, key, folder=folder).returncode == 0
        return folder

    def read(name, revision, text):
        return (f"read {name}", text+"\r\n") if revision is None else (f"write {name} {text}", f"saved revision {revision} (durable)\r\n")

    def stop_until(folder, wanted):
        """Kill the real command at later and later steps until the workspace is in the wanted state."""
        for stop in range(1, 60):
            stopped_move(folder, stop)
            if wanted(folder):
                return
        raise AssertionError("never reached")

    def unswitched():
        folder = workspace("unswitched")
        session(folder, "journey-start", read("@projects/note", 1, "first"), read("@archive/note", 1, "sibling"))
        original = disk(folder).read_bytes()
        stop_until(folder, lambda f: disk(f, 2).exists() and disk(f, 2).stat().st_size)
        assert state(folder)["bindings"]["projects"] != target(folder) and disk(folder).read_bytes() == original
        # Work goes on instead of a repeated command.
        session(folder, "journey-interrupted", read("@projects/note", None, "first"), read("@projects/note", 2, "second"),
                read("@archive/note", 2, "too"), ("copy @projects/imported @archive/copied", ""))
        original = disk(folder).read_bytes()
        done = move(s, folder)
        assert done.returncode == 0 and "Moved @projects, 2 documents" in done.stdout and disk(folder).read_bytes() == original, done
        session(folder, "journey-moved", read("@projects/note", None, "second"), read("@projects/note", 2, "third"), read("@projects/new", 1, "later"),
                read("@archive/note", None, "too"), read("@archive/copied", None, "from this computer"), read("@home/note", 1, "other"))
        # The original on the first disk is what it was, although that disk went on being used.
        assert Volume(disk(folder)).read("projects/note") == b"second" and Volume(disk(folder)).read("home/note") == b"other"
        finish(folder, {"imported": b"from this computer", "note": b"third", "new": b"later"})

    def switched():
        folder = workspace("switched")
        assert s.now("import", new, "@projects/note", folder=folder).returncode == 0
        stop_until(folder, lambda f: state(f)["bindings"]["projects"] == target(f))
        assert "replaced" in (folder/"mounts.json").read_text() and disk(folder, 1).exists()
        session(folder, "journey-switched", read("@projects/note", None, "from this computer"), read("@projects/note", 2, "edited"),
                read("@archive/imported", None, "from this computer"), read("@archive/note", 1, "sibling"))
        finish(folder, {"imported": b"from this computer", "note": b"edited"})
        assert Volume(bound(folder, "archive")).read("archive/note") == b"sibling"

    def finish(folder, expected):
        """Repeat the finished move, start once more, export, and clean up with a later move."""
        held = contents(folder)
        done = move(s, folder)
        assert done.returncode == 0 and "already uses this disk" in done.stdout and contents(folder) == held, done
        session(folder, f"journey-{folder.name}-again", *(read("@projects/"+key, None, data.decode()) for key, data in expected.items()))
        out = s.base/f"{folder.name}-out"
        assert s.now("export", "@projects", out, folder=folder).returncode == 0
        assert {f.name: f.read_bytes() for f in out.iterdir()} == expected
        assert move(s, folder, "downloads").returncode == 0 and len([n for n in contents(folder) if n.startswith("volume-")]) == 2
        session(folder, f"journey-{folder.name}-later", *(read("@projects/"+key, None, data.decode()) for key, data in expected.items()))

    unswitched()
    switched()


CASES = dict(older=older, meanwhile=meanwhile, instant=instant, interrupted_older=interrupted_older, unrecognized=unrecognized, leftovers=leftovers, room=room, unsupported=unsupported,
             moved=moved, stopped=stopped, twice=twice, cancelled=cancelled, failed=failed, between=between, journey=journey)


def main(names):
    signal.signal(signal.SIGINT, signal.default_int_handler)
    emulator = dict(os.environ)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        for name in names or CASES:
            os.environ |= emulator if name == "journey" else dict(QEMU="false", QEMU_FLAGS="")  # Only that one starts a VM.
            (Path(tmp)/name).mkdir()
            CASES[name](Suite((Path(tmp)/name).resolve()))
            print("PASS migrate", name, flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the move tests with Python assertions enabled")
    main(sys.argv[1:])
