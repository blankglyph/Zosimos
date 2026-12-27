"""Convert disks from before v0.1.0 with that release's own tools, as the storage guide describes.

This version only recognizes the old format. v0.1.0-tools.tar.xz holds the one
converter. test_legacy.py checks that archive against the release, and
test_older.py carries on with converted workspaces in the guest.
"""
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stderr
from hashlib import sha256
import importlib.util
from io import StringIO
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import tempfile

from bundle import BUILD
from fixture_io import copy_entry, write_image
import pairing
from test_application import variant
from test_legacy import Suite, at_terminal, contents, disk, record, recorded, refused, state
from volume import BANK, ENTRY, NAMES, PAGE, REGISTRATION, SECOND, Volume, digest

APP = bytes(range(1, 17))
STOP = """
import sys; sys.path.insert(0, sys.argv[1])
import os, runpy, volume
left = int(sys.argv[2])
def before(call):
    def step(*args, **kw):
        global left
        if not left: os._exit(9)
        left -= 1
        return call(*args, **kw)
    return step
os.fsync, os.replace, volume.write_at = before(os.fsync), before(os.replace), before(volume.write_at)
sys.argv = ["storage.py", *sys.argv[3:]]
runpy.run_path(sys.path[0]+"/storage.py", run_name="__main__")
"""


def write_old(path, identity, rows, generation, next_id, blocks=4096):
    """A disk as the versions before v0.1.0 left it. A row is (place, id, parent, revision, data, token, name)."""
    index, raw, first = bytearray(PAGE*BANK), bytearray(blocks*PAGE), SECOND
    for place, oid, parent, revision, data, token, name in rows:
        size = len(data or b"")
        ENTRY.pack_into(index, place*ENTRY.size, oid, parent, revision, size, first if size else 0, digest(data) if size else 0,
                        token, data is None, len(name), name)
        raw[first*PAGE:first*PAGE+size] = data or b""
        first += (size+PAGE-1)//PAGE  # The first document lies where the current format keeps its second roots.
    assert len(raw) == blocks*PAGE
    for gen in (generation-1, generation):
        raw[(2+gen%2*BANK)*PAGE:(2+gen%2*BANK+BANK)*PAGE] = index
        head = struct.pack("<8s5Q", pairing.OLD_MAGIC, identity, gen, next_id, blocks, digest(index))
        raw[gen%2*PAGE:gen%2*PAGE+56] = head+struct.pack("<Q", digest(head))
    write_image(path, raw)


def used(path, package=b"one build", app=APP, write=write_old):
    """A disk after a long life: edits, moves, removals, an app on its third build and an unused build."""
    identity, builds = Volume(path).identity, [variant(package.ljust(400), name) for name in ("greet", "hello", "welcome")]
    loose = variant(package.ljust(400), "unused")
    seals = {20: builds[1], 24: builds[2], 31: loose}  # The first build was pruned.
    installation = bytearray(sha256(b"Zosimos installation v1"+struct.pack("<QQ", identity, 17)).digest()[:16])
    installation[6], installation[8] = installation[6] & 15 | 128, installation[8] & 63 | 128
    app_record = REGISTRATION.pack(b"NREG\1\0\0\0", identity, 17, 3, 26, 24, 20, 1, bytes(installation), sha256(builds[1]).digest(),
                                   1, 1, 0, bytes(5), app, sha256(builds[2]).digest(), 22, 1, 7, b"welcome")
    rows = [(i, i+1, 0, 9+i, None, 0, name.encode()) for i, name in enumerate(NAMES)]
    rows += [(6, 6, 3, 4, b"fourth version", 91 % 40, b"note"), (9, 12, 3, 2, None, 0, b"song"), (7, 13, 12, 7, b"take\n"*3000, 33, b"take one"),
             (11, 14, 5, 1, b"", 0, b"empty"), (12, 15, 1, 1, bytes(builds[0]), 0, b"greet.pkg"), (30, 16, 1, 2, builds[1], 0, "ändern".encode()),
             (8, 17, 0, 3, app_record, 26, b"reg."+app.hex().encode())]
    rows += [(40+n, oid, 0, 1, data, oid, sha256(data).hexdigest().encode()) for n, (oid, data) in enumerate(seals.items())]
    write(path, identity, rows, 57, 40)


def reader(old):
    """v0.1.0's own reader, the only one left for the old format."""
    spec = importlib.util.spec_from_file_location("volume_v010", old/"volume.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def everything(v):
    """All state of a volume except where its blocks lie."""
    v.verify()
    rows = {oid: (*e[:3], *e[4:]) for oid, e in v.entries.items()}
    return (v.identity, v.generation, v.next_id, v.paths, v.seals, {k: tuple(r) for k, r in v.read_registrations().items()}, rows,
            {oid: v._read(oid) for oid, e in v.entries.items() if not e[2]})


def attempt(s, folder, target):
    """v0.1.0's command. Return its message, or None after a success."""
    done = subprocess.run([sys.executable, s.old/"storage.py", "--folder", folder, "upgrade", target], capture_output=True, text=True)
    assert (done.returncode == 0) == (done.stderr == "") and not done.stdout, done
    return done.stderr.strip().removeprefix("storage: ") or None


def unusable(s, target):
    """An unfinished copy never passes for a workspace."""
    if not target.exists():
        return
    assert not (target/"mounts.json").exists()
    held = contents(target)
    # Without any disk it is only an empty folder, where display would provision a new workspace.
    for action in ("record", "run", "status", *(["display"] if disk(target).exists() else [])):
        done = s.now(action, folder=target)
        assert done.returncode == 1 and ("no Zosimos workspace" if action == "record" else "mounts.json") in done.stderr, (action, done.stderr)
    assert contents(target) == held


def preserved(s):
    """Every document, revision, token, app, private build, binding and preference survives on each disk."""
    old, policy = reader(s.old), s.base/"policy.json"
    policy.write_text(json.dumps(dict(work=["hdd", "ssd", "nvme-ssd", "unknown"], pin=dict(bulk=2))))
    for kinds in (("virtio",), ("hdd", "ssd", "nvme-ssd")):
        folder, target = s.base/f"old-{len(kinds)}", s.base/f"new-{len(kinds)}"
        s.before(*(("--policy", policy) if len(kinds) == 3 else ()), "create", *kinds, folder=folder)
        for n in range(len(kinds)):
            used(disk(folder, n), app=bytes([n+1])*16)
        before, sources = contents(folder), [everything(old.Volume(disk(folder, n), legacy=True)) for n in range(len(kinds))]
        assert attempt(s, folder, target) is None and contents(folder) == before and state(target) == state(folder)
        for n, source in enumerate(sources):
            copy = Volume(disk(target, n))
            assert everything(copy) == source and copy.blocks == 4098
            app = copy.read_registrations()[bytes([n+1])*16]
            assert (app.command, app.revision, app.token, app.rollback, app.native_abi) == (b"welcome", 3, 26, 20, 22) and len(copy.seals) == 3
            assert copy.entries[copy.paths["projects/note"]][7:] == (4, 11) and copy.read("projects/song/take one") == b"take\n"*3000
        converted = contents(target)
        out, error = record(target)
        assert not error and out.count("Apps         welcome") == len(kinds) and "4,098 blocks" in out, error
        recorded(target, converted)
        assert contents(folder) == before


def separate(s):
    """Only a name that does not exist yet can be a destination. Each copy is a disk of its own."""
    folder = s.new("virtio")
    used(disk(folder))
    before = contents(folder)
    for name in ("empty", "file", "link", "dangling"):
        target = s.base/name
        dict(empty=target.mkdir, file=target.touch, link=lambda: target.symlink_to(folder), dangling=lambda: target.symlink_to("nowhere"))[name]()
        kept = target.lstat()
        assert "new destination folder" in attempt(s, folder, target) and target.lstat() == kept
    assert "new destination folder" in attempt(s, folder, folder) and contents(folder) == before
    first, second = s.base/"first", s.base/"second"
    assert attempt(s, folder, first) is None and attempt(s, folder, second) is None and contents(folder) == before
    held = contents(first)
    assert "new destination folder" in attempt(s, folder, first) and contents(first) == held
    assert disk(first).read_bytes() == disk(second).read_bytes()
    assert not record(first)[1] and not record(second)[1]
    assert state(first)["disks"][0]["serial"] != state(second)["disks"][0]["serial"]
    # A copy of the finished workspace is not that workspace.
    copy = s.copy(first)
    with pairing.workspace(copy, state(copy)) as w:
        assert "different file" in w.images[0].reason
    # The converter leaves a disk in the current format alone, and that disk needs no conversion.
    ordinary = s.new("virtio")
    held = contents(ordinary)
    assert attempt(s, ordinary, s.base/"needless") == "invalid legacy root" and contents(ordinary) == held
    unusable(s, s.base/"needless")
    assert not record(ordinary)[1]


def damaged(s):
    """One bad disk stops everything. The original stays as it was, and a repaired one converts into a new folder."""
    guide = Path("docs/guides/storage.md").read_text()
    whole = s.new("ssd", "hdd")
    for n in (0, 1):
        used(disk(whole, n), app=bytes([n+1])*16)
    good = disk(whole, 1).read_bytes()

    def root(slot, **change):
        """A root with a valid checksum and another story."""
        raw = bytearray(good)
        fields = dict(zip(("magic", "id", "gen", "next", "blocks", "index"), struct.unpack_from("<8s5Q", raw, slot*PAGE))) | change
        head = struct.pack("<8s5Q", *fields.values())
        raw[slot*PAGE:slot*PAGE+56] = head+struct.pack("<Q", digest(head))
        return raw

    def flip(at):
        raw = bytearray(good)
        raw[at] ^= 1
        return raw

    blank = lambda slot: good[:slot*PAGE]+bytes(PAGE)+good[(slot+1)*PAGE:]
    v = reader(s.old).Volume(disk(whole, 1), legacy=True)
    place = lambda oid: v.entries[oid][3]*PAGE
    bad = {
        "root": (flip(8), "invalid legacy root"), "older root": (flip(PAGE+16), "invalid legacy root"),
        "latest index": (flip((2+BANK)*PAGE), "damaged latest legacy index"), "document": (flip(place(6)), "damaged data"),
        "private build": (flip(place(31)), "damaged data"), "app record": (flip(place(17)), "damaged data"),
        "two identities": (root(0, id=5), "unknown or ambiguous legacy volume"), "lost generation": (root(0, gen=54), "missing legacy generation"),
        "one root": (blank(0), "missing legacy generation"), "latest root": (blank(1), "missing legacy generation"),
        "no roots": (bytes(2*PAGE)+good[2*PAGE:], "unknown or ambiguous legacy volume"),
        "cut": (good[:-PAGE], "invalid legacy root"), "grown": (good+bytes(PAGE), "invalid legacy root"),
        "another disk": (disk(whole, 0).read_bytes(), "volume identity mismatch"),
    }
    folders = {name: s.copy(whole) for name in bad}

    def fail(name):
        folder, target, (raw, reason) = folders[name], s.base/f"failed-{name}", bad[name]
        write_image(disk(folder, 1), raw)
        before = contents(folder)
        said = attempt(s, folder, target)
        assert said and reason in said and f"`{reason}`" in guide, (name, said)
        assert contents(folder) == before, name
        unusable(s, target)

    def repair(name):
        folder = folders[name]
        write_image(disk(folder, 1), good)
        assert "new destination folder" in attempt(s, folder, s.base/f"failed-{name}") and attempt(s, folder, s.base/f"repaired-{name}") is None, name

    with ThreadPoolExecutor(4) as pool:
        list(pool.map(fail, bad))
        for name in bad:  # Whatever is wrong with the other disk, the first one is named.
            refused(folders[name], "volume-0.img has the disk format from before v0.1.0")
        list(pool.map(repair, bad))
    for name in bad:
        assert not record(s.base/f"repaired-{name}")[1], name
    for name, change, reason in (("missing", lambda f: disk(f, 1).unlink(), "No such file or directory"),
                                 ("moving", lambda f: publish(f, migration=dict(collection="home", source=1, generation=1, target=2)),
                                  "finish migration with the original tools first"),
                                 ("inventory", lambda f: publish(f, bindings={}), "'home'")):
        folder, target = s.copy(whole), s.base/f"failed-{name}"
        change(folder)
        before = contents(folder)
        said = attempt(s, folder, target)
        assert reason in said and contents(folder) == before and (name == "inventory" or f"`{reason}`" in guide), (name, said)
        unusable(s, target)


def publish(folder, **change):
    (folder/"mounts.json").write_text(json.dumps(state(folder) | change))


def stopped(s):
    """Lose the converter before each write, flush and rename, and once more on a full host disk."""
    whole = s.new("ssd", "hdd")
    for n in (0, 1):
        used(disk(whole, n), app=bytes([n+1])*16)
    before = contents(whole)

    def stop(n):
        target = s.base/f"stopped-{n}"
        folder = shutil.copytree(whole, s.base/f"source-{n}", copy_function=copy_entry)  # The converter locks its source.
        held = contents(folder)
        done = subprocess.run([sys.executable, "-c", STOP, s.old, str(n), "--folder", folder, "upgrade", target], capture_output=True, text=True)
        assert done.returncode in (0, 9) and contents(folder) == held, (n, done.stderr)
        if not (complete := (target/"mounts.json").exists()):
            unusable(s, target)
            assert "new destination folder" in attempt(s, folder, target)
        return target, done.returncode, complete

    results = []
    with ThreadPoolExecutor(4) as pool:
        while not results or results[-1][1]:
            results += pool.map(stop, range(len(results), len(results)+8))
    points = [r for r in results if r[1]]
    unfinished = [r for r in points if not r[2]]
    # The inventory comes last, so whatever has one is complete.
    assert len(unfinished) >= 30 and len(points)-len(unfinished) <= 1 and results.index(unfinished[-1]) < len(unfinished), (len(points), len(unfinished))
    for target, _, complete in results:
        assert not complete or not record(target)[1], target
    # Ctrl+C and a full disk are ordinary failures of the same kind.
    limit = ["bash", "-c", 'ulimit -f 12000; exec "$@"', "bash", sys.executable, s.old/"storage.py", "--folder", whole, "upgrade", s.base/"full"]
    done = subprocess.run(limit, capture_output=True, text=True)
    assert done.returncode == 1 and "storage: [Errno" in done.stderr and contents(whole) == before, done.stderr
    unusable(s, s.base/"full")
    assert attempt(s, whole, s.base/"finally") is None and not record(s.base/"finally")[1] and contents(whole) == before


def explained(s):
    """Each kind of disk and record gets its own reason and a next step that can work."""
    ordinary, old = s.new("virtio"), s.new("virtio")
    s.put(ordinary, "home/note", "kept")
    used(disk(old))
    kinds = dict(ordinary=ordinary, old=old, **{name: s.copy(ordinary) for name in ("later", "foreign", "damaged", "payload", "recorded", "incomplete")})
    with disk(kinds["later"]).open("r+b") as f:
        f.write(b"DINOSFP2")
    write_image(disk(kinds["foreign"]), b"something else".ljust(4096*PAGE))
    note = Volume(disk(ordinary))
    for name, places in (("damaged", (PAGE+99, (1+SECOND)*PAGE+99)), ("payload", (note.entries[note.paths["home/note"]][3]*PAGE,))):
        with disk(kinds[name]).open("r+b") as f:
            for place in places:
                f.seek(place)
                f.write(b"\xff")
    for name in ("recorded", "incomplete"):
        assert not record(kinds[name])[1]
    (kinds["incomplete"]/pairing.RECORD).write_text("")

    converting = "docs/guides/storage.md#convert-a-workspace-from-before-v010"

    def offered(said):
        """The next steps in a message: commands for this folder and the conversion guide."""
        return set(re.findall(r"storage\.py --folder \S+ (\w+)", said)) | ({"convert"} if converting in said else set())

    for name, reason, step, commands in (
            ("old", "volume-0.img has the disk format from before v0.1.0", "make a converted copy", {"convert"}),
            ("later", "volume-0.img was written by a newer version of Zosimos", "Use that version", set()),
            ("foreign", "volume-0.img holds no Zosimos volume", "Check that this is the right file", set()),
            ("damaged", "volume-0.img is damaged (both roots unavailable", "Restore a backup", set()),
            ("payload", "volume-0.img has a damaged document or app", "To read intact documents", {"export"}),
            ("recorded", "already has its disk records", "To read intact documents", {"export"}),
            ("incomplete", "damaged or incomplete", "Restore mounts.json and pairing.json together", {"export"})):
        assert offered(refused(kinds[name], reason, step)) == commands, name

    # Every other command agrees. Nothing sends an old disk to record or export, and nothing changes one.
    for name, folder in kinds.items():
        before = contents(folder)
        for action in (("import", s.old/"volume.py", "@home/new"), ("migrate", "home", state(folder)["disks"][0]["id"]), ("upgrade", s.base/"never"),
                       ("export", "@home/note", s.base/f"export-{name}"), ("status",)):
            if name in ("recorded", "ordinary") and action[0] in ("status", "export") or name == "recorded" and action[0] == "import":
                continue
            done = s.now(*action, folder=folder)
            said = done.stdout+done.stderr
            if name == "recorded" and action[0] == "migrate":  # A recognized workspace. Asking again for the same disk is harmless.
                assert (done.returncode, said) == (0, "@home already uses this disk (volume-0.img). Nothing was changed.\n"), done
                continue
            assert name == "incomplete" and action[0] in ("status", "export") or action[0] == "status" or done.returncode == 1, (name, action[0], said)
            # A reading command only warns. The others name the one step that can help.
            if name == "old":
                assert ("it has the disk format from before v0.1.0" in said) == (action[0] != "upgrade"), (action[0], said)
                assert offered(said) == (set() if action[0] == "status" else {"convert"}), (action[0], said)
            elif action[0] in ("import", "migrate", "upgrade"):
                assert offered(said) == (set() if name in ("recorded", "incomplete") else {"record"}), (name, action[0], said)
                assert ("no upgrade command" in said) == (action[0] == "upgrade"), said
        assert contents(folder) == before and not (s.base/"never").exists(), name

    # Damaged records are the problem here, not the disk.
    for action in (("import", s.old/"volume.py", "@home/new"), ("upgrade", s.base/"never")):
        assert pairing.RESTORE in s.now(*action, folder=kinds["incomplete"]).stderr

    # Either root is enough to recognize the old format, although conversion needs both.
    for slot in (0, 1):
        torn = s.copy(old)
        with disk(torn).open("r+b") as f:
            f.seek(slot*PAGE)
            f.write(bytes(PAGE))
        assert offered(refused(torn, "volume-0.img has the disk format from before v0.1.0")) == {"convert"}

    # The launcher says it before Zosimos starts. A mixed workspace converts first.
    mixed = s.new("ssd", "hdd")
    used(disk(mixed, 1))
    for folder, count in ((old, 1), (mixed, 1)):
        said = StringIO()
        with redirect_stderr(said), pairing.workspace(folder, state(folder)) as held:
            held.report()
            assert held.command is None and converting in held.advice
        text = said.getvalue()
        assert text.count("it has the disk format from before v0.1.0") == count and offered(text) == {"convert"} and text.count(converting) == 1, text


HEADING = "## Convert a workspace from before v0.1.0\n"


def steps(kind="grid", disks=1):
    """The commands that the guide prints, in order, for either kind of workspace."""
    text = Path("docs/guides/storage.md").read_text().split(HEADING)[1].split("\n### ")[0]
    blocks = re.findall(r"```sh\n(.*?)```", text, re.S)
    assert len(blocks) == 7 and "`make storage-run STORAGE_FOLDER=../zosimos-data-converted`" in text
    if kind == "serial":
        blocks = [block.replace("zosimos-grid", "zosimos-data") for block in blocks]
        blocks[6] = "make storage-run STORAGE_FOLDER=../zosimos-data-converted\n"
        listing, rest = blocks[4].split("\n", 1)
        blocks[4] = "".join(listing.replace("volume-0", f"volume-{n}")+"\n" for n in range(disks))+rest
    return blocks


def follow(s, original, kind="grid"):
    """Type steps 1 to 6 of the guide in a checkout of its own. Return the converted workspace and how to start it."""
    s.count += 1
    checkout = s.base/f"home-{s.count}"/"Zosimos"
    checkout.mkdir(parents=True)
    for name in Path().resolve().iterdir():
        if not name.name.startswith("."):
            (checkout/name.name).symlink_to(name)
    folder = checkout/(".zosimos-grid" if kind == "grid" else ".zosimos-data")
    shutil.copytree(original, folder, copy_function=copy_entry)
    before = contents(folder)
    check, keep, unpack, convert, look, register, start = steps(kind, len(state(folder)["disks"]))

    def shell(block):
        return subprocess.run(["bash", "-euo", "pipefail", "-c", block], cwd=checkout, capture_output=True, text=True, stdin=subprocess.DEVNULL)

    done = shell(check)
    assert done.returncode == 1 and "the disk format from before v0.1.0" in done.stderr and pairing.CONVERT in done.stderr, done.stderr
    assert not (done := shell(keep)).stderr
    done = shell(unpack)
    assert (done.returncode, done.stdout, done.stderr) == (0, "tools/v0.1.0-tools.tar.xz: OK\n", ""), done
    done = shell(convert)
    assert (done.returncode, done.stdout, done.stderr) == (0, "", ""), done
    done = shell(look)
    assert done.returncode == 0 and "@home/" in done.stdout and "diff" not in done.stdout and "Only in" not in done.stdout, done
    target = folder.parent.parent/f"zosimos-{'grid' if kind == 'grid' else 'data'}-converted"
    converted = contents(target)
    code, out = at_terminal(target, b"yes\n", command=[sys.executable, *shlex.split(register)[1:]], cwd=checkout)
    assert code == 0 and "Recorded. No disk was changed." in out, out
    recorded(target, converted)
    assert contents(folder) == before
    return target, folder, ["make", "-C", checkout, *shlex.split(start)[1:]], done.stdout


def guide(s):
    """The published steps work as printed, without Git, a network or the names of this machine."""
    for kind, disks in (("grid", ("virtio",)), ("serial", ("ssd", "hdd"))):
        folder = s.new(*disks)
        for n in range(len(disks)):
            used(disk(folder, n), app=bytes([n+1])*16)
        *_, start, listed = follow(s, folder, kind)
        assert listed.count("@projects/song/take one") == len(disks) and start[3].startswith("run-display" if kind == "grid" else "storage-run")
    text = Path("docs/guides/storage.md").read_text()
    assert not re.search(r"\bgit\b|http", " ".join(steps()))
    for reason in ("no room for protected metadata", "No space left on device"):
        assert f"`{reason}`" in text


CASES = dict(preserved=preserved, separate=separate, damaged=damaged, stopped=stopped, explained=explained, guide=guide)


def main(names):
    signal.signal(signal.SIGINT, signal.default_int_handler)
    os.environ.setdefault("OVMF", "unused")  # No case here starts a VM.
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        suite = Suite(Path(tmp).resolve())
        for name in names or CASES:
            CASES[name](suite)
            print("PASS convert", name, flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the conversion tests with Python assertions enabled")
    main(sys.argv[1:])
