"""Unpack one kit many times and see that each copy becomes its own installation, exactly once.

Runs the kit's own run.py, the source launchers and the offline tool on the host.
A stand-in for QEMU exits at once, so no guest starts here. test_installations.py
does the same journeys in the guest. The small kit is built by the same code as
the real one, only with a floppy-sized boot image and a tiny disk.
"""
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import resource
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
from unittest.mock import patch
import zipfile
import zlib

from fixture_io import copy_image, unpack_kit
from bundle import BUILD
import mvp
import pairing
import provision
import storage
from test_legacy import Suite, contents, disk, state
from test_migrate import JUNK, running
from volume import PAGE, Volume, append, create

MODULES = dict(mvp_vm="run", interactive="interactive", pairing="pairing", provision="provision", release="release")
SETUP = "This new workspace is set up."
AGAIN = "boot.img was the original from the ZIP. It is prepared for this workspace again."
LIMIT = 1 << 20  # Smaller than the small boot image.

# Run a real program and stop it before its nth step of setting up or restoring.
STEPS = """
import errno, os, runpy, signal, sys
program, stop, how, count, inside = sys.argv[1], int(sys.argv[2]), sys.argv[3], 0, 0
sys.path.insert(0, os.path.dirname(program))
import provision
def before(call):
    def step(*args, **kw):
        global count
        count += inside
        if inside and count == stop:
            if how == "error": raise OSError(errno.ENOSPC, os.strerror(errno.ENOSPC))
            os.kill(os.getpid(), signal.SIGKILL if how == "kill" else signal.SIGINT)
        return call(*args, **kw)
    return step
def watched(call):
    def run(*args):
        global inside
        inside = 1
        try: return call(*args)
        finally: inside = 0
    return run
for name in "fsync replace unlink fchmod".split(): setattr(os, name, before(getattr(os, name)))
provision.settle, provision.restore = watched(provision.settle), watched(provision.restore)
sys.argv = [program, *sys.argv[4:]]
try: runpy.run_path(program, run_name="__main__")
finally: print("STEPS", count, file=sys.stderr)
"""


def small(base):
    """Everything a kit has, in 1.5 MB. The description of its places comes from the real builder."""
    folder = base/"small"
    folder.mkdir()
    now = storage.create_inventory(folder, ["virtio"])
    disk(folder).unlink()
    d = now["disks"][0]
    create(disk(folder), identity=d["id"], blocks=128)
    append(Volume(disk(folder)), "downloads/greet.pkg", b"package "*700)
    d |= dict(blocks=128, template=sha256(disk(folder).read_bytes()).hexdigest())
    now["display"] = mvp.PAIRED
    boot(folder/"boot.img", now)
    pairing.publish(folder/"mounts.json", now | dict(kit=mvp.places(folder, now)))
    for source, name in MODULES.items():
        shutil.copyfile(f"tools/{source}.py", folder/f"{name}.py")
    return folder


def sealed(now):
    d, none = now["disks"][0], storage.NO_DRIVE
    return storage.encode_mounts([d["id"], 0, 0], [now["bindings"][name] for name in storage.NAMES],
                                 [(d["blocks"], 0, d["blocks"], 3), (0,)*4, (0,)*4], [storage.encode_drive(d["serial"]), none, none])


def boot(path, now):
    """The files of a paired boot image that depend on the identity, on a floppy."""
    archive = b"programs "*20000+sealed(now)+b"more programs "*9000
    kernel = b"kernel"*5000
    loader = b"loader"*900+b"ZOSIMOS-Q35-OFFLINE-V1:"+sha256(kernel).digest()+sha256(archive).digest()+b"code"*500
    path.unlink(missing_ok=True)
    def tool(name, *args, payload=None):
        subprocess.run([name, "-i", path, *args], input=payload, check=True)
    subprocess.run(["mformat", "-C", "-f", "1440", "-N", "20261224", "-i", path, "::"], check=True)
    tool("mmd", "::/EFI", "::/EFI/BOOT")
    crc = struct.pack("<I", zlib.crc32(archive))
    for name, payload in (("EFI/BOOT/BOOTX64.EFI", loader), ("SAFE.ELF", kernel), ("SAFE.TAR", archive), ("SAFE.CRC", crc),
                          ("KERNEL.ELF", kernel), ("BOOT.TAR", archive), ("BOOT.CRC", crc)):
        tool("mcopy", "-", "::/"+name, payload=payload)


def held(image):
    """Every file in a boot image, read by another program."""
    names = ("EFI/BOOT/BOOTX64.EFI", "SAFE.ELF", "SAFE.TAR", "SAFE.CRC", "KERNEL.ELF", "BOOT.TAR", "BOOT.CRC")
    return {name: subprocess.run(["mcopy", "-i", image, "::/"+name, "-"], capture_output=True, check=True).stdout for name in names}


def unpack(s, kit):
    return s.copy(kit)


def environment(**extra):
    hidden = {key: value for key, value in os.environ.items() if key not in ("DISPLAY", "WAYLAND_DISPLAY")}
    return hidden | dict(QEMU=shutil.which("true"), OVMF=str(Path(__file__).resolve()), PYTHONDONTWRITEBYTECODE="1") | extra


def launch(folder, *how, limit=None):
    """Start the kit as its README says. The stand-in for QEMU ends like a normal shutdown."""
    command = [folder/"run.py"] if not how else ["-c", STEPS, folder/"run.py", *map(str, how)]
    return subprocess.run([sys.executable, *command, "--accel", "tcg", "--frontend", "qemu-gtk"], capture_output=True, text=True, env=environment(),
                          preexec_fn=limit and (lambda: resource.setrlimit(resource.RLIMIT_FSIZE, (limit, limit))))


def put(s, folder, key, text, *how):
    s.count += 1
    source = s.base/f"input-{s.count}"
    source.write_text(text)
    command = ["tools/storage.py"] if not how else ["-c", STEPS, "tools/storage.py", *map(str, how)]
    return subprocess.run([sys.executable, *command, "--folder", folder, "import", source, "@"+key], capture_output=True, text=True, env=environment())


def fine(done):
    assert done.returncode == 0 and "Traceback" not in done.stderr, done
    return done


def identity(folder):
    d = state(folder)["disks"][0]
    return d["id"], d["serial"]


def settled(folder, kit, *, documents={}, kills=0):
    """All four files agree on one identity that is not the kit's, and nothing else is left over."""
    now, was = state(folder), state(kit)
    new = identity(folder)
    assert new[0] != was["disks"][0]["id"] and new[1] != was["disks"][0]["serial"] and len(new[1]) == 20
    assert "setup" not in now and now["disks"] == [{key: value for key, value in was["disks"][0].items() if key != "template"} | dict(id=new[0], serial=new[1])]
    assert now["bindings"] == dict.fromkeys(was["bindings"], new[0]) and {k: now[k] for k in ("work", "bulk", "pin", "display")} == {k: was[k] for k in ("work", "bulk", "pin", "display")}
    assert [(folder/name).stat().st_mode for name in ("boot.img", "volume-0.img")] == [(kit/name).stat().st_mode for name in ("boot.img", "volume-0.img")]
    volume = Volume(disk(folder))
    volume.verify()
    assert volume.identity == new[0]
    assert {key: volume.read(key).decode() for key in volume.paths if "/" in key and key != "downloads/greet.pkg"} == documents
    files = held(folder/"boot.img")
    record = sealed(now)
    assert files["BOOT.TAR"] == files["SAFE.TAR"] == held(kit/"boot.img")["BOOT.TAR"].replace(sealed(was), record) and record in files["BOOT.TAR"]
    assert files["BOOT.CRC"] == files["SAFE.CRC"] == struct.pack("<I", zlib.crc32(files["BOOT.TAR"]))
    assert files["EFI/BOOT/BOOTX64.EFI"].count(sha256(files["KERNEL.ELF"]).digest()+sha256(files["BOOT.TAR"]).digest()) == 1
    with pairing.workspace(folder, now) as opened:
        assert [image.reason for image in opened.images] == [None]
    extra = {path.name for path in folder.iterdir()}-{path.name for path in kit.iterdir()}
    junk = {name for name in extra if JUNK.fullmatch(name)}
    assert extra-junk <= {"lock", pairing.RECORD} and len(junk) <= kills, extra
    return new


def each(work, items):
    with ThreadPoolExecutor(12) as pool:
        return list(pool.map(work, items))


def independent(s):
    """Many copies, launcher first and import first. Each keeps what it got. The kit itself never changes."""
    kit = small(s.base)
    before = contents(kit)
    first = [unpack(s, kit) for _ in range(6)]
    for folder in first[:3]:
        done = fine(launch(folder))
        assert done.stdout.count(SETUP) == 1 and "offline" not in done.stderr, done
    for n, folder in enumerate(first[3:]):
        done = fine(put(s, folder, "projects/note", f"note {n}"))
        assert done.stdout.count(SETUP) == 1, done
    given = [settled(folder, kit, documents={"projects/note": f"note {n-3}"} if n > 2 else {}) for n, folder in enumerate(first)]
    assert len({i for i, _ in given}) == len({serial for _, serial in given}) == 6
    # Starting without saving, importing afterwards and starting again change no identity.
    for n, folder in enumerate(first):
        for step in range(2):
            assert SETUP not in fine(launch(folder)).stdout
        assert SETUP not in fine(put(s, folder, "projects/later", "later")).stdout
        assert SETUP not in fine(launch(folder)).stdout
        assert settled(folder, kit, documents={"projects/later": "later"} | ({"projects/note": f"note {n-3}"} if n > 2 else {})) == given[n]
    assert contents(kit) == before


def genuine(s):
    """The shipped kit. A copy equals, file by file, what the builder makes for that identity from the start."""
    folders = [s.base/name for name in ("one", "two")]
    with zipfile.ZipFile(mvp.ARCHIVE) as kit:
        kit.extractall(folders[0])  # Independent reference using the ordinary ZIP reader.
        unpack_kit(kit, folders[1])
        for name in kit.namelist():
            assert (folders[0]/name).read_bytes() == (folders[1]/name).read_bytes(), name
    was = identity(folders[0])
    assert was == identity(folders[1])
    package = Volume(disk(folders[0])).read("downloads/greet.pkg")
    fine(launch(folders[0]))
    now = state(folders[0])
    built = s.base/"built.img"
    storage.prepare(folders[0], now, built, storage.GRID_APPS, binaries=mvp.PAIRED_BUILD)
    assert held(built) == held(folders[0]/"boot.img") and was[1].encode() not in (folders[0]/"boot.img").read_bytes()
    expected = s.base/"expected.img"
    create(expected, identity=now["disks"][0]["id"])
    append(Volume(expected), "downloads/greet.pkg", package)
    assert expected.read_bytes() == disk(folders[0]).read_bytes()
    fine(put(s, folders[1], "projects/note", "second"))
    assert len({was, *map(identity, folders)}) == 3


def entries(s):
    """Every program that can write sets a new workspace up first. Reading, refused and unknown commands change nothing."""
    kit = small(s.base)
    for command in (["status"], ["export", "@downloads/greet.pkg", "OUT"], ["record"], ["migrate", "@home", str(identity(kit)[0])], ["upgrade"]):
        folder, out = unpack(s, kit), s.base/command[0]
        (folder/"lock").touch()
        before = contents(folder)
        done = s.now(*(out if word == "OUT" else word for word in command), folder=folder)
        assert (done.returncode == 0) == (command[0] in ("status", "export")) and contents(folder) == before, done
        assert "not set up yet" in done.stderr or command[0] in ("record", "upgrade"), done
    assert (s.base/"export").read_bytes() == b"package "*700
    # Without QEMU nothing starts, so nothing is set up either.
    folder = unpack(s, kit)
    done = subprocess.run([sys.executable, folder/"run.py", "--accel", "tcg", "--frontend", "qemu-gtk"], capture_output=True, text=True, env=environment(QEMU="no-such-program"))
    assert done.returncode and "QEMU was not found" in done.stderr and state(folder) == state(kit), done
    given = set()
    for program in ([sys.executable, "FOLDER/run.py", "--accel", "tcg", "--frontend", "qemu-gtk"],
                    [sys.executable, "tools/mvp.py", "run", "FOLDER", "--accel", "tcg", "--frontend", "qemu-gtk"],
                    [sys.executable, "-c", FAST, "--folder", "FOLDER", "run"],
                    [sys.executable, "-c", FAST, "--folder", "FOLDER", "display"]):
        folder = unpack(s, kit)
        done = subprocess.run([str(word).replace("FOLDER", str(folder)) for word in program], capture_output=True, text=True, env=environment(QEMU_FLAGS=""))
        fine(done)
        assert SETUP in done.stdout, done
        now = state(folder)
        with pairing.workspace(folder, now) as opened:
            assert [image.reason for image in opened.images] == [None] and Volume(disk(folder)).identity == now["disks"][0]["id"]
        assert now["disks"][0]["serial"].encode() in (folder/"boot.img").read_bytes()
        given.add(identity(folder))
        # The same folder then also works with the kit's own launcher.
        assert SETUP not in fine(launch(folder)).stdout and identity(folder) in given
    assert len(given | {identity(kit)}) == 5


# The serial and grid launchers build a boot image of their own. That is not what this file checks.
FAST = """
import runpy, sys
sys.path.insert(0, "tools")
import bundle
def make_image(path, *args, mounts, **kw):
    path.parent.mkdir(exist_ok=True)
    assert open(sys.argv[2]+"/mounts.json").read().find(str(int.from_bytes(mounts[8:16], "little"))) > 0
bundle.make_image = make_image
sys.argv = ["tools/storage.py", *sys.argv[1:]]
runpy.run_path("tools/storage.py", run_name="__main__")
"""


def interrupted(folder, kit, chosen):
    """After a stop: either nothing was chosen, or one identity is written down and every file is the old or its new one."""
    now = state(folder)
    if "template" not in now["disks"][0]:
        return settled_or_chosen(chosen, identity(folder))
    plan = now.get("setup")
    template = {name: sha256((kit/name).read_bytes()).hexdigest() for name in ("volume-0.img", "boot.img")}
    for name, was in template.items():
        assert sha256((folder/name).read_bytes()).hexdigest() in (was, *([plan["files"][name]] if plan else [])), name
    # Nothing that writes accepts this state as it is.
    with pairing.workspace(folder, now) as opened:
        assert opened.images[0].reason == "this new workspace is not set up yet"
    return settled_or_chosen(chosen, (plan["id"], plan["serial"])) if plan else chosen


def settled_or_chosen(chosen, new):
    assert chosen in (None, new)
    return new


def count(s, kit):
    folder = unpack(s, kit)
    return int(re.search(r"STEPS (\d+)\n", fine(launch(folder, 0, "kill")).stderr)[1])


def stopped(s):
    """Kill the kit's launcher or an import before every step, then again during the recovery, then let it finish."""
    kit = small(s.base)
    steps = count(s, kit)
    assert steps > 12, steps

    def one(case):
        first, second, starter = case
        folder = unpack(s, kit)
        begin = (lambda *how: launch(folder, *how)) if starter else (lambda *how: put(s, folder, "projects/note", "kept", *how))
        assert begin(first, "kill").returncode == -signal.SIGKILL, case
        chosen = interrupted(folder, kit, None)
        complete = False
        if second:
            complete = begin(second, "kill").returncode == 0  # Fewer steps were left.
            chosen = interrupted(folder, kit, chosen)
        # The other program finishes what the first one began.
        fine(put(s, folder, "projects/note", "kept") if starter else launch(folder))
        documents = {"projects/note": "kept"} if starter or complete else {}
        new = settled(folder, kit, documents=documents, kills=2)
        assert chosen in (None, new), case
        assert SETUP not in fine(launch(folder)).stdout and settled(folder, kit, documents=documents, kills=2) == new
        return chosen is not None

    known = each(one, [(first, second, second % 2) for first in range(1, steps+1) for second in range(0, steps+1, 1 if first % 3 == 0 else 4)])
    assert True in known and False in known


def cancelled(s):
    """Ctrl+C or an error from the system before every step. It says so plainly and the next start finishes with the same identity."""
    kit = small(s.base)
    steps = count(s, kit)

    def one(case):
        how, step = case
        folder = unpack(s, kit)
        done = launch(folder, step, how)
        if done.returncode == 0:
            assert step == steps or how == "error", (case, done)  # Some clean-up steps may fail without harm.
        else:
            word = "interrupted while setting up this new workspace" if how == "stop" else "there is not enough free space"
            assert word in done.stderr and provision.AGAIN in done.stderr and "Traceback" not in done.stderr, (case, done)
        chosen = interrupted(folder, kit, None)
        assert not [path for path in folder.iterdir() if ".ZOS-" in path.name], case
        fine(launch(folder))
        assert chosen in (None, settled(folder, kit)), case

    each(one, [(how, step) for how in ("stop", "error") for step in range(1, steps+1)])
    # A write that really fails, by a limit of the system on the size of a file.
    folder = unpack(s, kit)
    done = launch(folder, limit=LIMIT)
    assert done.returncode and "could not be set up" in done.stderr and "Traceback" not in done.stderr, done
    chosen = interrupted(folder, kit, None)
    assert chosen and {path.name for path in folder.iterdir()}-{path.name for path in kit.iterdir()} <= {"lock"}
    fine(launch(folder))
    assert settled(folder, kit) == chosen


def rivals(s):
    """Launchers and imports at the same moment on the same new folder. One sets it up, the others wait their turn or say so."""
    kit = small(s.base)
    for n in range(8):
        folder = unpack(s, kit)
        done = each(lambda k: launch(folder) if k % 2 else put(s, folder, f"projects/note-{k}", str(k)), range(8))
        won = [d for d in done if d.returncode == 0]
        assert won and sum(SETUP in d.stdout for d in done) == 1, done
        assert all("already in use" in d.stderr for d in done if d.returncode), done
        now = Volume(disk(folder))
        assert len([key for key in now.paths if key.startswith("projects/")]) == sum(not d.stdout.startswith("Zosimos Q35") for d in won)
        settled(folder, kit, documents={key: now.read(key).decode() for key in now.paths if key.startswith("projects/")})


def established(s):
    """Whatever may hold somebody's work keeps its identity, whichever record is missing, damaged or from somewhere else."""
    kit = small(s.base)
    shared = identity(kit)

    def used(*, save=True, describe=True):
        """As a kit was left by the version before this one, which kept the shared identity."""
        folder = unpack(s, kit)
        now = state(folder)
        if not describe:
            del now["kit"]
            pairing.publish(folder/"mounts.json", now)
        if save:
            append(Volume(disk(folder)), "projects/note", b"earlier work")
        pairing.pair(folder, now)
        return folder

    # Used before, by an offline import or by a start that saved nothing. Both carry on.
    for describe in (False, True):
        folder = used(describe=describe)
        fine(launch(folder))
        assert SETUP not in fine(put(s, folder, "projects/later", "more")).stdout and identity(folder) == shared
        volume = Volume(disk(folder))
        assert (volume.read("projects/note"), volume.read("projects/later"), volume.identity) == (b"earlier work", b"more", shared[0])
    folder = used(save=False, describe=False)
    assert SETUP not in fine(launch(folder)).stdout and identity(folder) == shared
    fine(put(s, folder, "projects/later", "more"))
    # An unused kit of that version has no description, so nothing can set it up.
    folder = unpack(s, kit)
    pairing.publish(folder/"mounts.json", {key: value for key, value in state(folder).items() if key != "kit"})
    refused(s, folder, "earlier development build", "Use a newer kit")

    # Its record is lost, damaged or another folder's. The disk holds work, so it stays offline and keeps its identity.
    for change in (lambda f: (f/pairing.RECORD).unlink(), lambda f: (f/pairing.RECORD).write_text("{"),
                   lambda f: shutil.copyfile(other/pairing.RECORD, f/pairing.RECORD)):
        for made in (used, lambda: ready(s, kit, "earlier work")):
            other, folder = ready(s, kit, "other"), made()
            change(folder)
            offline(s, folder, "earlier work")

    # An unused disk next to records of earlier use is not proof of a new workspace.
    for change in (lambda f: pairing.pair(f, state(f)), lambda f: (f/pairing.RECORD).write_text(""),
                   lambda f: shutil.copyfile(ready(s, kit, "other")/pairing.RECORD, f/pairing.RECORD),
                   lambda f: pairing.publish(f/"mounts.json", state(f) | dict(bindings=state(f)["bindings"] | dict(home=5)))):
        folder = unpack(s, kit)
        change(folder)
        refused(s, folder, "mixes the unused disk of a kit with other records", "extract the ZIP into a new empty folder")
    # Neither is one with another, damaged, missing or redirected boot image.
    for change, reason in ((lambda f: flip(f/"boot.img", 700_000), "not the one this kit shipped with"), (lambda f: (f/"boot.img").unlink(), "boot.img is missing"),
                           (lambda f: shutil.copyfile(ready(s, kit, "other")/"boot.img", f/"boot.img"), "not the one this kit shipped with"),
                           (lambda f: ((f/"boot.img").rename(f/"real.img"), (f/"boot.img").symlink_to("real.img")), "boot.img is a symbolic link")):
        folder = unpack(s, kit)
        change(folder)
        refused(s, folder, reason)
    # A running VM still has the disk open, although its launcher and the lock are gone.
    folder = unpack(s, kit)
    with disk(folder).open("r+b") as f:
        running(f)
        refused(s, folder, "another program has it open")

    # v0.1.0's own tool can write into any folder. That is work, so the identity it found there stays.
    folder = unpack(s, kit)
    s.put(folder, "projects/note", "earlier work")
    offline(s, folder, "earlier work")
    # The same while a first start is unfinished.
    folder = unpack(s, kit)
    launch(folder, 6, "kill")
    assert "setup" in state(folder)
    s.put(folder, "projects/note", "earlier work")
    refused(s, folder, "the files of this unfinished new workspace changed")
    # Or somebody puts a record there that cannot be its own.
    for change in (lambda f: (f/pairing.RECORD).write_text("{"), lambda f: shutil.copyfile(ready(s, kit, "other")/pairing.RECORD, f/pairing.RECORD)):
        folder = unpack(s, kit)
        launch(folder, 3, "kill")
        assert "setup" in state(folder) and disk(folder).read_bytes() == disk(kit).read_bytes()
        change(folder)
        refused(s, folder, "the files of this unfinished new workspace changed")
    # A file that changes between the check and the switch is left as it is.
    folder = unpack(s, kit)
    _, seen = provision.look(folder/"boot.img")
    flip(folder/"boot.img", 0)
    before = contents(folder)
    try:
        provision.replace(folder/"boot.img", b"new", seen, "ZOS-TEST")
        raise AssertionError("replaced a changed file")
    except ValueError as error:
        assert "was changed meanwhile" in str(error) and contents(folder) == before

    # Someone repairs a used workspace with the unused mounts.json from the ZIP, or drops their disk into a new copy.
    for alone in (False, True):
        folder = ready(s, kit, "earlier work")
        for name in ("mounts.json", "boot.img", pairing.RECORD) if alone else ("mounts.json",):
            (folder/name).unlink() if name == pairing.RECORD else shutil.copyfile(kit/name, folder/name)
        before = {name: value for name, value in contents(folder).items() if name.endswith(".img")}
        assert SETUP not in fine(launch(folder)).stdout and put(s, folder, "projects/later", "more").returncode
        assert {name: value for name, value in contents(folder).items() if name.endswith(".img")} == before and Volume(disk(folder)).read("projects/note") == b"earlier work"


def ready(s, kit, text):
    folder = unpack(s, kit)
    fine(put(s, folder, "projects/note", text))
    return folder


def flip(path, at):
    with path.open("r+b") as f:
        f.seek(at)
        byte = f.read(1)[0]
        f.seek(at)
        f.write(bytes([byte ^ 1]))


def refused(s, folder, *reasons):
    """Neither the launcher nor an import touches it. Both say why."""
    (folder/"lock").touch()
    before = contents(folder)
    for done in (launch(folder), put(s, folder, "projects/new", "new")):
        assert done.returncode and all(reason in done.stderr for reason in reasons) and "Traceback" not in done.stderr, done
        assert contents(folder) == before


def offline(s, folder, text):
    """The desktop would start without this disk. Nothing here gets a new identity."""
    (folder/"lock").touch()
    was, before = identity(folder), {name: value for name, value in contents(folder).items() if name.endswith(".img")}
    done = fine(launch(folder))
    assert "offline" in done.stderr and SETUP not in done.stdout, done
    done = put(s, folder, "projects/new", "new")
    assert done.returncode and "is not recognized" in done.stderr and "Nothing was changed" in done.stderr, done
    assert {name: value for name, value in contents(folder).items() if name.endswith(".img")} == before and identity(folder) == was
    assert Volume(disk(folder)).read("projects/note").decode() == text


def moved(s):
    """A renamed folder stays itself. A complete copy keeps the identity, and its files need a person. An unused copy is new."""
    kit = small(s.base)
    folder = ready(s, kit, "earlier work")
    was, away = identity(folder), s.base/"renamed"
    folder.rename(away)
    fine(put(s, away, "projects/later", "more"))
    assert settled(away, kit, documents={"projects/note": "earlier work", "projects/later": "more"}) == was
    copy = s.copy(away)
    offline(s, copy, "earlier work")
    assert identity(copy) == was
    # A backup taken before the first start is still an unused kit.
    folder = unpack(s, kit)
    spare = s.copy(folder)
    fine(launch(folder))
    fine(launch(spare))
    assert settled(folder, kit) != settled(spare, kit)
    # A copy of an unfinished first start is a copy of that installation.
    folder = unpack(s, kit)
    launch(folder, 6, "kill")
    copy = s.copy(folder)
    fine(launch(copy))
    fine(launch(folder))
    assert settled(folder, kit, kills=1) == settled(copy, kit, kills=1)


def replaced(s):
    """The original boot.img from the ZIP works again in a used workspace. Any other one is left alone and named."""
    kit = small(s.base)
    folder = ready(s, kit, "earlier work")
    was, good, held_disk = identity(folder), (folder/"boot.img").read_bytes(), contents(folder)["volume-0.img"]

    def damage(image=kit/"boot.img"):
        (folder/"boot.img").unlink(missing_ok=True)
        copy_image(image, folder/"boot.img")

    def same():
        assert (folder/"boot.img").read_bytes() == good and contents(folder)["volume-0.img"] == held_disk
        assert settled(folder, kit, documents={"projects/note": "earlier work"}) == was

    for _ in range(3):
        damage()
        assert AGAIN in fine(launch(folder)).stdout
        same()
        assert AGAIN not in fine(launch(folder)).stdout
    # An import needs no boot image and leaves it for the next start.
    damage()
    before = (folder/"boot.img").read_bytes()
    assert put(s, folder, "projects/note", "again").returncode and (folder/"boot.img").read_bytes() == before
    fine(launch(folder))
    same()

    steps = int(re.search(r"STEPS (\d+)\n", (damage(), launch(folder, 0, "kill"))[1].stderr)[1])
    assert steps >= 4
    for how in ("kill", "stop", "error"):
        for first in range(1, steps+1):
            for second in (0, first, steps-first+1):
                damage()
                for step in filter(None, (first, second)):
                    done = launch(folder, step, how)
                    assert (folder/"boot.img").read_bytes() in (before, good)
                    if how != "kill" and done.returncode:
                        assert "could not be prepared for this workspace" in done.stderr and "Your disk was not touched" in done.stderr and "Traceback" not in done.stderr, done
                fine(launch(folder))
                same()
    damage()
    done = launch(folder, limit=LIMIT)
    assert done.returncode and "could not be prepared" in done.stderr and (folder/"boot.img").read_bytes() == before, done
    fine(launch(folder))
    same()

    (folder/"boot.img").unlink()
    done = launch(folder)
    assert done.returncode and "boot.img is missing. Take boot.img from the exact ZIP" in done.stderr, done
    # Another copy's image, another ZIP's and a damaged original are neither used to prepare one nor changed.
    other = s.base/"other"
    other.mkdir()
    broken = s.base/"broken.img"
    copy_image(kit/"boot.img", broken)
    flip(broken, 1_000_000)
    for image in (ready(s, kit, "x")/"boot.img", small(other)/"boot.img", broken):
        damage(image)
        held_image = contents(folder)["boot.img"]
        assert AGAIN not in fine(launch(folder)).stdout and contents(folder)["boot.img"] == held_image
        with patch.object(sys, "stdout"):
            assert "does not belong to this workspace" in provision.restore(folder, state(folder))
    # One built from source for this workspace has the identity in another place.
    (folder/"boot.img").write_bytes(b"\0"*4096+good)
    assert provision.restore(folder, state(folder)) is None
    # A changed inventory cannot lead to a different image.
    damage()
    now = state(folder)
    pairing.publish(folder/"mounts.json", now | dict(disks=[now["disks"][0] | dict(serial=pairing.new_serial())]))
    done = launch(folder)
    assert done.returncode and "mounts.json was changed" in done.stderr and (folder/"boot.img").read_bytes() == before, done
    pairing.publish(folder/"mounts.json", now)
    fine(launch(folder))
    same()


def lone(s):
    """Only the disk file is left. It opens in no other copy of the kit, but its documents can still be copied out."""
    kit = small(s.base)
    folder, backup, out = ready(s, kit, "earlier work"), s.base/"backup.img", s.base/"out"
    copy_image(disk(folder), backup)
    backup.chmod(0o400)
    held = backup.read_bytes(), backup.stat()

    def export(key, dest, path=backup, *more):
        return subprocess.run([sys.executable, "tools/storage.py", "--disk", path, *more, "export", key, dest], capture_output=True, text=True)

    other = unpack(s, kit)
    fine(launch(other))
    own = disk(other).read_bytes()
    disk(other).rename(s.base/"own.img")
    copy_image(backup, disk(other))
    assert "it is a different file from the recorded disk" in fine(launch(other)).stderr and disk(other).read_bytes() == held[0]
    disk(other).unlink()
    (s.base/"own.img").rename(disk(other))
    assert "offline" not in fine(launch(other)).stderr and disk(other).read_bytes() == own

    fine(export("@projects", out))
    assert {path.name: path.read_text() for path in out.iterdir()} == dict(note="earlier work")
    fine(export("projects/note", s.base/"note"))
    assert (s.base/"note").read_text() == "earlier work"
    # Existing files are never replaced. Mistakes, links, a running VM and damage are named.
    (s.base/"note").write_text("newer")
    assert export("@projects/note", s.base/"note").returncode and (s.base/"note").read_text() == "newer"
    link, broken = s.base/"link.img", s.base/"broken.img"
    link.symlink_to(backup)
    copy_image(backup, broken)
    flip(broken, backup.read_bytes().index(b"earlier work"))
    for done, reason in ((export("@projects/none", s.base/"x"), "there is no @projects/none"), (export("@projects", s.base/"x", link), "symbolic links"),
                         (export("@projects", s.base/"x", broken), ""), (export("@projects", s.base/"x", backup, "--volume", "5"), "without --volume"),
                         (export("@projects", s.base/"x", kit/"boot.img"), "")):
        assert done.returncode and reason in done.stderr and "Traceback" not in done.stderr and not (s.base/"x").exists(), done
    fine(export("@downloads", s.base/"undamaged", broken))
    with disk(folder).open("r+b") as f:
        running(f)
        done = export("@projects", s.base/"x", disk(folder))
        assert done.returncode and "is in use" in done.stderr and not (s.base/"x").exists(), done
    assert backup.read_bytes() == held[0] and backup.stat().st_mtime_ns == held[1].st_mtime_ns


def forgetful(s):
    """On a filesystem that gives files no lasting identity the kit still gets its own one. Its disk then needs a person each time."""
    kit = small(s.base)
    folder = unpack(s, kit)
    with patch.object(pairing, "FILESYSTEMS", {}), storage.exclusive(folder):
        now = provision.settle(folder, state(folder))
        with pairing.workspace(folder, now) as opened:
            assert "no record of this disk" in opened.images[0].reason
    assert identity(folder) != identity(kit) and Volume(disk(folder)).identity == now["disks"][0]["id"]
    # Folder permissions that forbid new files refuse before anything changes.
    folder = unpack(s, kit)
    (folder/"lock").touch()
    before = contents(folder)
    folder.chmod(0o500)
    try:
        done = launch(folder)
        assert done.returncode and "could not be set up" in done.stderr and contents(folder) == before, done
    finally:
        folder.chmod(0o700)
    fine(launch(folder))
    settled(folder, kit)


CASES = dict(independent=independent, genuine=genuine, entries=entries, stopped=stopped, cancelled=cancelled, rivals=rivals,
             established=established, moved=moved, replaced=replaced, lone=lone, forgetful=forgetful)


def main(names):
    # A background job may have been told to ignore Ctrl+C, and its children would inherit that.
    signal.signal(signal.SIGINT, signal.default_int_handler)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        for name in names or CASES:
            (Path(tmp)/name).mkdir()
            CASES[name](Suite((Path(tmp)/name).resolve()))
            print("PASS provision", name, flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the provisioning tests with Python assertions enabled")
    main(sys.argv[1:])
