"""Record workspaces made by v0.1.0's own tools and refuse everything that only resembles one.

v0.1.0-tools.tar.xz holds that release's host tools unchanged. Every workspace
here is made by them. The guest journeys are in test_older.py.
"""
from contextlib import redirect_stderr, redirect_stdout
import fcntl
from hashlib import sha1
from io import StringIO
import json
import os
from pathlib import Path
import pty
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import tarfile
import tempfile
import time
from unittest.mock import patch

from fixture_io import copy_entry, restore_image, write_image
from bundle import BUILD
import legacy
import pairing
import storage
from volume import BANK, DATA, ENTRY, PAGE, SECOND, Volume, append, digest

# git ls-tree v0.1.0 tools/ lists the same identifiers.
TOOLS = dict(bundle="14fc41c9d937d56afe7d3478bd9b31a3abc1fdcd", mvp="43d79e99d324101fd66de49c14ebe4f2e41d603a",
             mvp_vm="25fa8b8c53616c9ac54a59f748515f70faa6c568", storage="0c58dc5cab0bd2de7c44fcc5ba7027befad965ab",
             volume="8510257d00be4afc11d080b8921933335745eece")
MAKE = """
import sys; sys.path.insert(0, sys.argv[1])
from pathlib import Path
import mvp, storage
folder, binaries = Path(sys.argv[2]), Path(sys.argv[3])
folder.mkdir()
mvp.BUILD, mvp.PAIRED_BUILD = binaries, binaries/"mvp"
with storage.exclusive(folder): mvp.prepare_workspace(folder, paired=sys.argv[4] == "paired")
"""
CUT = """
import sys; sys.path.insert(0, sys.argv[1])
from pathlib import Path
import json, os, storage
folder = Path(sys.argv[2]); state = json.loads((folder/"mounts.json").read_text())
def stop(stage):
    if stage == sys.argv[4]: os._exit(9)
with storage.exclusive(folder): storage.migrate(folder, state, "projects", int(sys.argv[3]), stop)
"""


def tools(base):
    """v0.1.0's host tools, checked against that release."""
    with tarfile.open(Path(__file__).with_name("v0.1.0-tools.tar.xz")) as archive:
        archive.extractall(base, filter="data")
    for name, blob in TOOLS.items():
        data = (base/"tools"/f"{name}.py").read_bytes()
        assert sha1(b"blob %d\0" % len(data)+data).hexdigest() == blob, name
    return base/"tools"


def graphical(old, folder, kind="paired"):
    """A source workspace as v0.1.0 leaves it before its first start, with its sample app and boot image."""
    binaries = old.parent/"binaries"
    if not binaries.exists():
        binaries.mkdir()
        (binaries/"mvp").symlink_to((BUILD/"mvp-paired").resolve())
        (binaries/"greet.pkg").symlink_to((BUILD/"mvp-paired/greet.pkg").resolve())
    subprocess.run([sys.executable, "-c", MAKE, old, folder, binaries, kind], check=True)
    return folder


def at_terminal(folder, answer, early=b"", command=(), cwd=None):
    """Run the command as a person does. The answer is typed once the question is on screen."""
    command = command or [sys.executable, "tools/storage.py", "--folder", folder, "record"]
    master, slave = pty.openpty()
    try:
        os.write(master, early)
        with subprocess.Popen(command, stdin=slave, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True, cwd=cwd) as p:
            out = b""
            while chunk := os.read(p.stdout.fileno(), 4096):
                out += chunk
                if out.endswith(b"cancels: "):
                    if answer == "interrupt":
                        os.kill(p.pid, signal.SIGINT)
                    else:
                        os.write(master, answer)
        return p.returncode, out.decode()
    finally:
        os.close(master)
        os.close(slave)


class Suite:
    def __init__(self, base):
        self.base, self.old, self.count = base, tools(base/"v0.1.0"), 0

    def before(self, *args, folder, ok=True):
        """Run v0.1.0's storage command."""
        done = subprocess.run([sys.executable, self.old/"storage.py", "--folder", folder, *map(str, args)], capture_output=True, text=True)
        assert (done.returncode == 0) == ok, done.stderr
        return done.stdout

    def now(self, *args, folder):
        return subprocess.run([sys.executable, "tools/storage.py", "--folder", folder, *map(str, args)], capture_output=True, text=True)

    def new(self, *kinds):
        self.count += 1
        folder = self.base/f"workspace-{self.count}"
        if kinds in (("paired",), ("bochs",)):
            return graphical(self.old, folder, *kinds)
        self.before("create", *kinds, folder=folder)
        return folder

    def put(self, folder, key, text):
        source = self.base/"input"
        source.write_text(text)
        self.before("import", source, "@"+key, folder=folder)

    def copy(self, folder):
        self.count += 1
        return Path(shutil.copytree(folder, self.base/f"workspace-{self.count}", copy_function=copy_entry))


def disk(folder, n=0):
    return folder/f"volume-{n}.img"


def state(folder):
    return json.loads((folder/"mounts.json").read_text())


def contents(folder):
    """Every name with its bytes, times and identity. Reading changes none of these."""
    found = {}
    for path in sorted(folder.iterdir()):
        s = path.lstat()
        found[path.name] = (s.st_ino, s.st_mode, s.st_size, s.st_mtime_ns, s.st_ctime_ns,
                            os.readlink(path) if path.is_symlink() else path.read_bytes())
    return found


def record(folder, answer=lambda: True):
    """Register in this process. Return what the person saw and the error, if any."""
    out = StringIO()
    with storage.exclusive(folder), redirect_stdout(out):
        try:
            done = legacy.register(folder, answer)
        except ValueError as error:
            return out.getvalue(), str(error)
    assert done
    return out.getvalue(), None


def never():
    raise AssertionError("asked about a workspace that cannot be recorded")


def refused(folder, *reasons, answer=never):
    before = contents(folder)
    _, error = record(folder, answer)
    assert error and all(r in error for r in reasons) and "Nothing was changed." in error, error
    assert contents(folder) == before
    return error


def recorded(folder, before):
    """Only the two records differ, and this version recognizes each file."""
    after, new = contents(folder), state(folder)
    assert after.keys() - before.keys() <= {pairing.RECORD, "lock"} and before.keys() <= after.keys()
    for name in before.keys() - {"mounts.json", pairing.RECORD}:
        assert after[name] == before[name], name
    old = json.loads(before["mounts.json"][-1])
    for d in new["disks"]:
        assert d.pop("blocks")*PAGE == (folder/d["name"]).stat().st_size and d.pop("serial").startswith("ZOS-")
    assert new == old
    with pairing.workspace(folder, state(folder)) as held:
        assert [i.reason for i in held.images] == [None]*len(old["disks"]) and held.advice is held.command is None


def terminal(s):
    """Only a fresh yes from a person at a terminal records anything."""
    folder = s.new("paired")
    s.put(folder, "projects/song.txt", "from v0.1.0")
    before = contents(folder)
    for answer in (b"no\n", b"\n", b"YES\n", b"yes please\n", b"\x04", "interrupt"):
        code, out = at_terminal(folder, answer)
        assert code == 0 and "Cancelled. Nothing was changed." in out, (answer, code, out)
        assert contents(folder) == before, answer
    # Typed before the question, a yes answers nothing.
    code, out = at_terminal(folder, b"\n", early=b"yes\nyes\n")
    assert code == 0 and "Cancelled" in out and contents(folder) == before, out
    done = subprocess.run([sys.executable, "tools/storage.py", "--folder", folder, "record"], input="yes\n", capture_output=True, text=True)
    assert done.returncode == 1 and "a person has to answer this at a terminal" in done.stderr and contents(folder) == before
    for args in (("--yes",), ("yes",)):
        assert s.now("record", *args, folder=folder).returncode == 2 and contents(folder) == before
    assert "no Zosimos workspace" in s.now("record", folder=s.base/"absent").stderr and not (s.base/"absent").exists()
    code, out = at_terminal(folder, b"yes\n")
    assert code == 0 and "Recorded. No disk was changed." in out, out
    for text in (str(folder), "volume-0.img, 4,096 blocks of 4 KiB (16.00 MiB)", "@home, @documents, @projects, @downloads, @archive",
                 "2: @downloads/greet.pkg, @projects/song.txt", "Apps         none", time.strftime("%Y-%m-%d"),
                 "An older or separately changed copy", "Nothing is converted, merged or repaired.", "storage use", "export @downloads NEW_FOLDER"):
        assert text in out, text
    recorded(folder, before)
    refused(folder, "already has its disk records", "storage use")
    # An extracted kit has its own launcher, which needs its own boot image.
    kit = s.new("paired")
    (kit/"run.py").touch()
    assert "put back boot.img from the original ZIP" in record(kit)[0] and "original ZIP" not in out
    # v0.1.0 ignores the records and still reads everything.
    s.before("export", "@projects/song.txt", s.base/"exported", folder=folder)
    assert (s.base/"exported").read_text() == "from v0.1.0"


def kinds(s):
    """Bochs, grid, serial and several-disk workspaces keep their bindings, pins and preferences."""
    policy = s.base/"policy.json"
    policy.write_text(json.dumps(dict(work=["hdd", "ssd", "nvme-ssd", "unknown"], pin=dict(bulk=2))))
    pinned = s.base/"pinned"
    s.before("--policy", policy, "create", "hdd", "ssd", "nvme-ssd", folder=pinned)
    for folder in (s.new("bochs"), s.new("virtio"), s.new("nvme-ssd", "hdd"), pinned):
        for n, collection in enumerate(("projects", "archive")):
            s.put(folder, f"{collection}/file-{n}", str(folder))
        before = contents(folder)
        out, error = record(folder)
        assert not error and "can then only export its documents" in out, error
        assert out.count("4,096 blocks") == len(state(folder)["disks"]) and "@archive/file-1" in out
        recorded(folder, before)
    assert state(pinned)["pin"] == dict(bulk=state(pinned)["disks"][2]["id"]) and state(pinned)["work"][0] == "hdd"


def old_format(path, blocks):
    """The format before v0.1.0, with one document in the block that later became a root."""
    old, raw = Volume(path), bytearray(blocks*PAGE)
    for gen in (1, 2):
        index = old.index.copy()
        if gen == 2:
            ENTRY.pack_into(index, 5*ENTRY.size, 6, 1, 4, 4, SECOND, digest(b"kept"), 91, 0, 4, b"note")
            raw[SECOND*PAGE:SECOND*PAGE+4] = b"kept"
        start = (2+gen%2*BANK)*PAGE
        raw[start:start+len(index)] = index
        head = struct.pack("<8s5Q", pairing.OLD_MAGIC, old.identity, gen, gen+5, blocks, digest(index))
        raw[gen%2*PAGE:gen%2*PAGE+56] = head+struct.pack("<Q", digest(head))
    write_image(path, raw)


def upgraded(s, blocks, *kinds):
    """v0.1.0's own upgrade of a workspace from before it."""
    folder, target = s.new(*kinds), s.base/f"upgraded-{s.count}"
    for d in state(folder)["disks"]:
        old_format(folder/d["name"], blocks)
    s.before("upgrade", target, folder=folder)
    return folder, target


def upgrades(s):
    """v0.1.0's upgrade adds two blocks. Its result counts, its source has to be converted first."""
    for kinds in (("virtio",), ("ssd", "hdd")):
        folder, target = upgraded(s, 4096, *kinds)
        said = refused(folder, "volume-0.img has the disk format from before v0.1.0", "make a converted copy")
        assert said.count("the disk format from before") == len(kinds) and " export" not in said and pairing.CONVERT in said, said
        before = contents(target)
        out, error = record(target)
        assert not error and out.count("4,098 blocks of 4 KiB (16.01 MiB)") == len(kinds) and "@home/note" in out, error
        recorded(target, before)


def sizes(s):
    """A valid volume of any other size is refused, because nothing but the disk itself says how large it should be."""
    _, small = upgraded(s, 43, "virtio")
    assert Volume(disk(small)).blocks == 45  # The independently reproduced case.
    refused(small, "volume-0.img has 45 blocks", "4,096 blocks, or 4,098")
    done = s.now("export", "@home/note", s.base/"small", folder=small)
    assert done.returncode == 0 and (s.base/"small").read_bytes() == b"kept", done.stderr
    assert s.before("status", folder=small)
    for blocks in (4095, 4098, 5000):  # Cut or grown afterwards. The volume's own root disagrees.
        folder = s.new("virtio")
        os.truncate(disk(folder), blocks*PAGE)
        refused(folder, "volume-0.img is damaged (")
    # upgrade converts every disk, so no old command leaves two sizes.
    mixed, (_, target) = s.new("ssd", "hdd"), upgraded(s, 4096, "virtio")
    changed = state(mixed)
    restore_image(disk(target), disk(mixed, 1))
    keep, other = changed["disks"][1]["id"], state(target)["disks"][0]["id"]
    storage.publish(mixed/"mounts.json", json.loads(json.dumps(changed).replace(str(keep), str(other))))
    refused(mixed, "different sizes")
    # Versions between v0.1.0 and the first disk records also wrote the size into the boot image.
    for blocks, good in ((4096, True), (4098, False)):
        folder = s.new("paired")
        d = state(folder)["disks"][0]
        sealed(folder, struct.pack("<21Q", 2, d["id"], 0, 0, *[d["id"]]*5, blocks, 0, blocks, 3, *[0]*8))
        if good:
            before = contents(folder)
            assert not record(folder)[1]
            recorded(folder, before)
        else:
            refused(folder, "boot.img expects 4,098 blocks, but a disk has 4,096")


def sealed(folder, mounts):
    """Give the folder a boot image with exactly these mounts."""
    storage.make_image(folder/"boot.img", storage.GRID_APPS, mounts=mounts, binaries=BUILD/"mvp-paired", paired=True)


def foreign(s):
    """Another workspace's disk, two swapped disks or one bad disk refuse the whole set."""
    folder, other = s.new("virtio"), s.new("virtio")
    restore_image(disk(other), disk(folder))
    refused(folder, "belongs to another workspace")
    pair = s.new("ssd", "hdd")
    both = s.copy(pair)
    disk(both).rename(both/"aside")
    disk(both, 1).rename(disk(both))
    (both/"aside").rename(disk(both, 1))
    error = refused(both, "volume-0.img belongs", "volume-1.img belongs")
    assert "volume-0.img" in error and not (both/pairing.RECORD).exists()
    restore_image(disk(other), disk(pair, 1))
    assert "volume-0.img" not in refused(pair, "volume-1.img belongs to another")
    disk(pair, 1).unlink()
    refused(pair, "volume-1.img cannot be used: it is missing")
    disk(pair, 1).symlink_to(disk(other))
    refused(pair, "it is a symbolic link")
    folder, other = s.new("paired"), s.new("paired")
    restore_image(other/"boot.img", folder/"boot.img")
    refused(folder, "boot.img belongs to another workspace")


def copies(s):
    """Two diverged copies show their own facts. Recording one leaves the other alone and never lets it in."""
    folder = s.new("paired")
    s.put(folder, "projects/shared", "both")
    older = s.copy(folder)
    os.utime(disk(older), (time.time()-86400*9,)*2)
    s.put(folder, "projects/later", "only here")
    before, others = contents(folder), contents(older)
    out, error = record(folder)
    assert not error and "@projects/later" in out and "4 saves" in out, out
    recorded(folder, before)
    assert contents(older) == others
    out, error = record(older)
    assert not error and "later" not in out and "3 saves" in out and time.strftime("%Y-%m-%d", time.localtime(time.time()-86400*9)) in out, out
    assert state(folder)["disks"][0]["serial"] != state(older)["disks"][0]["serial"]
    # One recorded workspace never accepts the other's file, and this command is no way around that.
    os.replace(disk(older), disk(folder))
    with pairing.workspace(folder, state(folder)) as held:
        assert "different file" in held.images[0].reason and held.advice is None
    refused(folder, "already has its disk records", "storage use")


def damage(s):
    """One damaged document, index or registration is never recorded. Intact documents can still be exported."""
    folder = s.new("virtio")
    s.put(folder, "projects/bad", "damaged soon")
    s.put(folder, "projects/good", "intact")
    good, v = disk(folder).read_bytes(), Volume(disk(folder))
    slot = v.generation % 2
    changes = {"has a damaged document or app": [v.entries[v.paths["projects/bad"]][3]*PAGE],
               "is damaged (": [b*PAGE+64 for b in (slot, SECOND+slot, 2+slot*BANK, 3+slot*BANK)]}
    for reason, places in changes.items():
        raw = bytearray(good)
        for place in places:
            raw[place] ^= 1
        write_image(disk(folder), raw)
        refused(folder, reason)
        if len(places) == 1:
            assert s.now("export", "@projects/good", s.base/"good", folder=folder).returncode == 0
            assert (s.base/"good").read_text() == "intact"
            for key in ("@projects/bad", "@projects"):
                done = s.now("export", key, s.base/"bad", folder=folder)
                assert done.returncode == 1 and "damaged data" in done.stderr and not (s.base/"bad").exists()
    write_image(disk(folder), good)
    text, old = (folder/"mounts.json").read_text(), state(folder)
    first = old["disks"][0]
    for change in (dict(pin=None), dict(extra=1), dict(work=["ssd"]), dict(disks=[]), dict(display="other"), dict(display="bochs"),
                   dict(bindings=old["bindings"] | dict(home=5)), dict(disks=[first | dict(kind="tape")]), dict(disks=[first, first]),
                   dict(disks=[first | dict(name="volume-1.img")]), dict(disks=[first | dict(name="../volume-0.img")]),
                   dict(disks=[first | dict(read_only=True)]), dict(migration=dict(collection="projects"))):
        (folder/"mounts.json").write_text(json.dumps(old | change))
        refused(folder, "not an inventory that an older version wrote")
    for broken in ("{", "[]", "", '{"disks": 1}'):
        (folder/"mounts.json").write_text(broken)
        refused(folder, "mounts.json is damaged")
    (folder/"mounts.json").unlink()
    (folder/"mounts.json").symlink_to(s.base/"policy.json")
    assert "not an ordinary file" in record(folder, never)[1]
    (folder/"mounts.json").unlink()
    (folder/"mounts.json").write_text(text)
    assert not record(folder)[1]


def changed(s):
    """Whatever happens to a file while the question is open, nothing is recorded."""
    def edit(p):
        with p.open("r+b") as f:
            f.seek(-8, os.SEEK_END)
            f.write(b"changed!")

    def hidden(p):  # The old time is put back.
        t = p.stat()
        edit(p)
        os.utime(p, ns=(t.st_atime_ns, t.st_mtime_ns))

    def swapped(p):  # The same bytes and times in another file.
        copy_entry(p, p.with_name("twin"))
        os.replace(p.with_name("twin"), p)

    def away_and_back(p):
        p.rename(p.with_name("aside"))
        p.with_name("aside").rename(p)

    def moved_folder(p):
        p.parent.rename(p.parent.with_name(p.parent.name+"-moved"))
        shutil.copytree(p.parent.with_name(p.parent.name+"-moved"), p.parent, copy_function=copy_entry)

    def inventory(p):
        old = p.with_name("mounts.json").read_text()
        p.with_name("mounts.json").write_text(old+"\n")

    whole = s.new("ssd", "hdd")
    ways = dict(edit=edit, hidden=hidden, touched=os.utime, swapped=swapped, away_and_back=away_and_back, gone=Path.unlink,
                grown=lambda p: os.truncate(p, 4098*PAGE), linked=lambda p: os.link(p, p.with_name("second-name")),
                moved_folder=moved_folder, inventory=inventory, another=lambda p: p.with_name(pairing.RECORD).write_text("{}"))
    for name, change in ways.items():
        folder = s.copy(whole)
        old = (folder/"mounts.json").read_text()
        _, error = record(folder, lambda: (change(disk(folder, 1)), True)[1])
        assert error and "while you were asked. Nothing was changed." in error, (name, error)
        assert (folder/"mounts.json").read_text().strip() == old.strip()
        assert not (folder/pairing.RECORD).exists() or name == "another", name
    # Changed between the two writes, it stays unrecorded and the earlier rule decides about a repeat.
    for name, repeat in (("swapped", "is not the file that an earlier"), ("edit", None)):
        folder, publish = s.copy(whole), pairing.publish

        def then_change(path, data):
            publish(path, data)
            ways[name](disk(folder))

        with patch.object(pairing, "publish", then_change):
            _, error = record(folder)
        assert "recording did not finish: volume-0.img was changed" in error and "Run the same command again" in error, error
        assert "serial" not in state(folder)["disks"][0] and pairing.age(folder, state(folder)) == "interrupted"
        if repeat:
            refused(folder, repeat)
        else:
            out, error = record(folder)
            assert not error and out.count("This file changed after the earlier attempt.") == 1, error


def stopped(s):
    """Die at every step. Each time the workspace is still old and repeatable, or finished."""
    whole = s.new("ssd", "hdd")
    s.put(whole, "projects/note", "kept")
    real = dict(replace=os.replace, fsync=os.fsync)
    # Two fsyncs for the disks, then one for each new file and one for its folder.
    points = [("fsync", n, late) for n in range(1, 7) for late in (False, True)] + [("replace", n, late) for n in (1, 2) for late in (False, True)]
    ages = []
    for call, nth, late in points:
        folder = s.copy(whole)
        before = contents(folder)
        if not (child := os.fork()):
            seen = 0

            def die(*args):
                nonlocal seen
                seen += 1
                if seen == nth and not late:
                    os._exit(9)
                real[call](*args)
                if seen == nth:
                    os._exit(9)

            try:
                with patch.object(os, call, die):
                    record(folder)
            finally:
                os._exit(0)
        assert os.waitstatus_to_exitcode(os.waitpid(child, 0)[1]) == 9, (call, nth, late)
        age = pairing.age(folder, state(folder))
        ages.append(age)
        after = contents(folder)
        assert all(after[name] == before[name] for name in before if name.endswith(".img")), (call, nth, late)
        if age == "recorded":
            for left in folder.glob("tmp*"):
                left.unlink()
            recorded(folder, before)
            refused(folder, "already has its disk records")
            continue
        assert after["mounts.json"] == before["mounts.json"]
        s.before("export", "@projects/note", s.base/f"{folder.name}-note", folder=folder)  # v0.1.0 still opens it.
        with pairing.workspace(folder, state(folder)) as held:
            assert all(i.reason for i in held.images) and held.command.endswith(" record") and held.command in held.advice
        if age == "interrupted":
            twin = s.copy(folder)  # The same names and bytes in other files.
            refused(twin, "volume-0.img is not the file that an earlier", "volume-1.img is not the file")
        out, error = record(folder)
        assert not error and ("An earlier attempt" in out) == (age == "interrupted"), (call, nth, late, error)
        for left in folder.glob("tmp*"):
            left.unlink()
        recorded(folder, before)
    assert set(ages) == {"legacy", "interrupted", "recorded"}, ages
    # An ordinary failure of either write says what to do and leaves the same states.
    for nth, text in ((1, "recording did not finish"), (2, "recording did not finish")):
        folder, calls = s.copy(whole), []

        def full(path, data, publish=pairing.publish):
            calls.append(path)
            if len(calls) == nth:
                raise OSError(28, "No space left on device")
            publish(path, data)

        with patch.object(pairing, "publish", full):
            _, error = record(folder)
        assert text in error and "No space left" in error, error
        assert not record(folder)[1]


def partial(s):
    """A record that is not exactly what an interrupted attempt leaves is never completed."""
    whole = s.new("ssd", "hdd")
    calls = []

    def stop(path, data, publish=pairing.publish):
        calls.append(path)
        if len(calls) == 2:
            raise OSError("stopped")
        publish(path, data)

    with patch.object(pairing, "publish", stop):
        record(whole)
    good = json.loads((whole/pairing.RECORD).read_text())
    names = [d["name"] for d in good["recording"]]
    plain = {k: v for k, v in good.items() if k != "recording"}
    for bad in (plain, plain | dict(images={}), good | dict(images={}), good | dict(recording=[]), good | dict(recording=None),
                good | dict(recording=good["recording"][:1]), good | dict(recording=good["recording"][::-1]),
                good | dict(images={names[0]: good["images"][names[0]]}), good | dict(version=3),
                good | dict(recording=[d | dict(id=5) for d in good["recording"]]),
                good | dict(recording=[d | dict(blocks=4098) for d in good["recording"]]),
                good | dict(recording=[{k: v for k, v in d.items() if k != "serial"} for d in good["recording"]]),
                good | dict(images={n: e | dict(state="in use") for n, e in good["images"].items()}), [], {}):
        (whole/pairing.RECORD).write_text(json.dumps(bad))
        refused(whole, "pairing.json does and is not from an unfinished attempt", "Restore mounts.json and pairing.json together")
        with pairing.workspace(whole, state(whole)) as held:
            assert held.command is None and held.advice == pairing.RESTORE+"." and all(i.reason for i in held.images)
    for text in ("", "{", "\x00"):
        (whole/pairing.RECORD).write_text(text)
        refused(whole, "is not from an unfinished attempt")
    # An attempt by an earlier version, or one whose record came back from a backup, vouches for nothing.
    # It is repeated like any other, for the same files and with a fresh yes.
    earlier, old = {k: v for k, v in good.items() if k != "record"} | dict(version=1), (whole/"mounts.json").read_bytes()
    for text in map(json.dumps, (earlier, good | dict(record="ext:00:1:00"), good)):
        (whole/"mounts.json").write_bytes(old)
        (whole/pairing.RECORD).write_text(text)
        before = contents(whole)
        assert pairing.age(whole, state(whole)) == "interrupted" and at_terminal(whole, b"no\n")[0] == 0 and contents(whole) == before
        out, error = record(whole)
        assert not error and "An earlier attempt" in out, error
        recorded(whole, before)


def modern(s):
    """A workspace from this version stays under its own rules, however little of its records is left."""
    folder = s.base/"modern"
    with storage.exclusive(folder):
        storage.provision(folder, ["ssd", "hdd"])
    refused(folder, "already has its disk records")
    good, text = state(folder), (folder/pairing.RECORD).read_text()
    (folder/pairing.RECORD).unlink()
    refused(folder, "already has its disk records")
    for broken in ("{", "[]"):
        (folder/pairing.RECORD).write_text(broken)
        refused(folder, "damaged or incomplete")
    for keep in ({"serial"}, {"blocks"}, set()):
        for both in (True, False):  # One disk of two without its records is no older either.
            cut = [{k: v for k, v in d.items() if k not in {"serial", "blocks"} - keep} for d in good["disks"]]
            (folder/"mounts.json").write_text(json.dumps(good | dict(disks=cut if both else [good["disks"][0], cut[1]])))
            for present in (True, False):
                (folder/pairing.RECORD).write_text(text) if present else (folder/pairing.RECORD).unlink()
                if keep or not both or present:
                    refused(folder, "disk records")
    # With every record gone, the last boot image of a graphical workspace still tells.
    folder = s.base/"graphical"
    with storage.exclusive(folder):
        state_now = storage.create_inventory(folder, ["virtio"]) | dict(display=legacy.PAIRED)
        pairing.pair(folder, state_now)
    d = state_now["disks"][0]
    region = (d["blocks"], 0, d["blocks"], 3)
    sealed(folder, storage.encode_mounts([d["id"], 0, 0], [d["id"]]*5, [region]+[(0,)*4]*2,
                                         [storage.encode_drive(d["serial"])]+[storage.NO_DRIVE]*2))
    (folder/pairing.RECORD).unlink()
    for key in ("serial", "blocks"):
        del d[key]
    storage.publish(folder/"mounts.json", state_now)
    refused(folder, "boot.img names a recorded drive")


def migration(s):
    """Recording keeps an interrupted move exactly where it stopped. Only the person's own command finishes it."""
    whole = s.new("ssd", "hdd")
    s.put(whole, "projects/dir", "x")
    s.put(whole, "projects/file", "moved")
    target = state(whole)["disks"][1]["id"]
    for stage in ("prepared", "projects/dir", "projects/file", "verified"):
        folder = s.copy(whole)
        done = subprocess.run([sys.executable, "-c", CUT, s.old, folder, str(target), stage])
        assert done.returncode == 9 and "migration" in state(folder)
        before = contents(folder)
        out, error = record(folder)
        assert not error and "An unfinished move of @projects" in out and "Before you start this workspace" in out and "export @" not in out, error
        recorded(folder, before)  # The journal and bindings are compared there.
        with pairing.workspace(folder, state(folder)) as held:
            try:
                storage.prepare(folder, state(folder), s.base/"never.img", images=held.images)
            except ValueError as why:
                assert f"migrate @projects {target}" in str(why)
            else:
                raise AssertionError("started with an unfinished move")
        done = s.now("migrate", "projects", target, folder=folder)
        assert done.returncode == 0 and "migration" not in state(folder), done.stderr
        now = state(folder)
        assert now["bindings"]["projects"] == target and disk(folder).read_bytes() == before["volume-0.img"][-1]
        assert Volume(folder/next(d["name"] for d in now["disks"] if d["id"] == target)).read("projects/file") == b"moved"


def filesystem(s):
    """Without a lasting file identity there is nothing to record, so say so before asking."""
    folder = s.new("virtio")
    with patch.object(pairing, "FILESYSTEMS", {}):
        refused(folder, "gives files no lasting identity", "ext4, XFS or Btrfs")
    asked = []

    def lost():
        asked.append(patch.object(pairing, "FILESYSTEMS", {}))
        asked[0].start()
        return True

    try:
        refused(folder, "while you were asked", answer=lost)
    finally:
        asked[0].stop()


def busy(s):
    """A locked workspace waits. So does a disk that a VM still has open after its launcher and lock are gone."""
    folder = s.new("virtio")
    with storage.exclusive(folder):
        done = s.now("record", folder=folder)
        assert done.returncode == 1 and "this workspace is already in use" in done.stderr
    vm = [os.environ["QEMU"], "-machine", "q35", "-S", "-display", "none", "-monitor", "none", "-serial", "none", "-net", "none"]
    with subprocess.Popen([*vm, "-drive", f"if=virtio,format=raw,file={disk(folder)}"], stdin=subprocess.DEVNULL) as left:
        image = pairing.Image(folder, dict(name=disk(folder).name))
        try:
            until = time.monotonic()+20
            while not image.in_use():
                assert left.poll() is None and time.monotonic() < until
                time.sleep(.02)
            refused(folder, "in use by another program")
        finally:
            left.kill()
            os.close(image.fd)
    assert not record(folder)[1]


def afterwards(s):
    """v0.1.0 may keep using the folder. Its changes are noticed, kept and never accepted without a question."""
    folder = s.new("paired")
    assert not record(folder)[1]
    records = (folder/"mounts.json").read_bytes(), (folder/pairing.RECORD).read_bytes()
    s.put(folder, "projects/later", "by v0.1.0")
    with pairing.workspace(folder, state(folder)) as held:
        assert "changed after the workspace was last closed" in held.images[0].reason and held.advice is None
    refused(folder, "already has its disk records", "storage use")
    assert ((folder/"mounts.json").read_bytes(), (folder/pairing.RECORD).read_bytes()) == records
    assert s.now("export", "@projects/later", s.base/"later", folder=folder).returncode == 0
    assert (s.base/"later").read_text() == "by v0.1.0"
    # A move by v0.1.0 keeps the new fields it does not know.
    pair = s.new("ssd", "hdd")
    s.put(pair, "projects/file", "moved")
    assert not record(pair)[1]
    kept = state(pair)["disks"]
    s.before("migrate", "projects", kept[1]["id"], folder=pair)
    assert state(pair)["disks"] == kept and state(pair)["bindings"]["projects"] == kept[1]["id"]


def guidance(s):
    """Offline messages name a command that works as printed, and only where it can help."""
    folder = (s.base/"it's a workspace").resolve()
    shutil.copytree(s.new("paired"), folder, copy_function=copy_entry)
    said = StringIO()
    with redirect_stderr(said), pairing.workspace(folder, state(folder)) as held:
        held.report()
        for action in (["import", "x", "@home/x"], ["upgrade"], ["migrate", "home", str(state(folder)["disks"][0]["id"])]):
            try:
                storage.maintain(action[0], action[1:], folder, state(folder), held)
            except ValueError as error:
                assert "To record this older workspace first, run python3 " in str(error), error
            else:
                raise AssertionError(action)
    line = said.getvalue().splitlines()[-1].strip()
    assert line.endswith(" record") and "storage use" not in said.getvalue(), said.getvalue()
    parts = shlex.split(line)
    assert parts[-2:] == [str(folder), "record"] and "at a terminal" in subprocess.run(
        [sys.executable, *parts[1:]], input="", capture_output=True, text=True).stderr
    # A name on the disk cannot drive the terminal.
    append(Volume(disk(folder)), "home/\x1b[2Jred\n", b"x")
    out, error = record(folder)
    assert not error and "\x1b" not in out and "@home/?[2Jred?" in out, out


CASES = dict(terminal=terminal, kinds=kinds, upgrades=upgrades, sizes=sizes, foreign=foreign, copies=copies, damage=damage, changed=changed,
             stopped=stopped, partial=partial, modern=modern, migration=migration, filesystem=filesystem, busy=busy,
             afterwards=afterwards, guidance=guidance)


def main(names):
    signal.signal(signal.SIGINT, signal.default_int_handler)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        suite = Suite(Path(tmp).resolve())
        for name in names or CASES:
            CASES[name](suite)
            print("PASS legacy", name, flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the legacy tests with Python assertions enabled")
    main(sys.argv[1:])
