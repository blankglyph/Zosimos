"""Go on working in workspaces that v0.1.0's own tools made, through the source launchers.

Each starts without its disk first. The launcher names the record command, a
person runs it, and the old work opens in the same folder. test_legacy.py covers
the command's refusals. The converted cases begin with a disk from before
v0.1.0, which has to be converted with that release's tools as the guide says.
"""
import json
import os
from pathlib import Path
import shlex
import signal
import subprocess
import sys
import tempfile

from fixture_io import restore_image
from bundle import BUILD
import pairing
from test import Serial
from test_application import UPDATED, inventory, update_app, variant
from test_choice import STOPPED, USED, answer, ask, question
from test_convert import everything, follow, reader, used
from test_grid import BANNER, PROMPT
from test_keep import CHANGED, KEEP, MEANING, PENDING, other_terminal
from test_legacy import Suite, at_terminal, contents, disk, recorded, state
from test_release import serial_of
from test_workspace import NOTE, OFFLINE, start
from volume import Volume

INCOMPLETE = ("This system has no complete disk record.", "It cannot check a disk, so none is used.")
HELLO = "Hello from a local application!"
SAY = "This workspace is from before Zosimos recorded its disks."


def advised(text, folder):
    """The command exactly as the launcher printed it."""
    line, = (line.strip() for line in text.splitlines() if line.endswith(" record"))
    words = shlex.split(line)
    assert words == ["python3", "tools/storage.py", "--folder", str(folder), "record"], line
    assert "type storage use" not in text and SAY in text, text
    return [sys.executable, *words[1:]]


def register(folder, command, *expected):
    before = contents(folder)
    code, out = at_terminal(folder, b"yes\n", command=command)
    assert code == 0 and "Recorded. No disk was changed." in out and all(text in out for text in expected), out
    recorded(folder, before)


def opens(s):
    """The launcher recognized the disk and had nothing to say about it."""
    text = s.log.read_text()
    assert "offline" not in text and "record" not in text and "id=release" not in Path(f"/proc/{s.vm}/cmdline").read_text(), text


def paired(suite):
    folder = suite.new("paired")
    launcher = [sys.executable, "tools/mvp.py", "run", folder, "--accel", "tcg", "--frontend", "qemu-gtk"]
    suite.put(folder, "projects/note", "from v0.1.0")
    # Install an app on a separate copy and give the old workspace those bytes, so that it owns an app before it is recorded.
    twin = suite.copy(folder)
    register(twin, None)
    with start(twin, "installed", suite="older", launcher=[*launcher[:3], twin, *launcher[4:]]) as s:
        s.g.submit("install", "install @downloads/greet.pkg", "Checking package... Ctrl+C to stop.", "Installed. Use apps to check the build.")
        s.finish()
    restore_image(disk(twin), disk(folder))
    suite.before("export", "@projects/note", suite.base/"note", folder=folder)
    held = disk(folder).read_bytes()

    with start(folder, "unrecorded", suite="older", launcher=launcher) as s:
        text = s.log.read_text()
        assert "(CF)" in text and "never paired" in text and "The record command above can change that." in text, text
        command = advised(text, folder)
        s.g.submit("read", f"read {NOTE}", *OFFLINE)
        s.g.submit("use", "storage use", *INCOMPLETE)
        s.g.submit("app", "greet", "App storage unavailable. Check storage.")
        s.g.submit("temporary", "write @temporary/note safe", "saved revision 1 (volatile)")
        # Not while this VM has the workspace.
        busy = subprocess.run(command, capture_output=True, text=True)
        assert busy.returncode == 1 and "already in use" in busy.stderr, busy.stderr
        s.g.submit("still", "read @temporary/note", "safe")
        # The launcher said to close Zosimos first. That works from inside.
        s.finish(lost=True)
    assert disk(folder).read_bytes() == held and "serial" not in state(folder)["disks"][0]
    register(folder, command, "@projects/note", "Apps         greet", "until you confirm it with storage use")

    with start(folder, "recorded", suite="older", launcher=launcher) as s:
        g = s.g
        opens(s)
        g.submit("read", f"read {NOTE}", "from v0.1.0")
        left, right = other_terminal(g)
        g.type("greet --wait\n")
        right = [BANNER, PROMPT+"greet --wait", "Waiting. Press Ctrl+C to stop.", ""]
        g.verify_pair("running", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("back", 0, left, right)
        # The old app keeps running while the first new save goes to the old disk.
        g.type(f"write {NOTE} now\n")
        left = (left[:-1]+[PROMPT+f"write {NOTE} now", "saved revision 2 (durable)", PROMPT])[-8:]
        g.verify_pair("saved", 0, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("stopping", 1, left, right)
        g.key("ctrl", "c")
        g.verify_pair("stopped", 1, left, right[:-1]+[STOPPED, PROMPT])
        s.finish()
    with start(folder, "again", suite="older", launcher=launcher) as s:
        opens(s)
        s.g.submit("read", f"read {NOTE}", "now")
        s.g.submit("app", "greet", HELLO)
        s.finish()

    # The older version still opens the folder. What it changes needs one answer here.
    suite.put(folder, "projects/later", "by v0.1.0")
    with start(folder, "changed", suite="older", launcher=launcher) as s:
        text = s.log.read_text()
        assert CHANGED in text and "type storage use" in text and SAY not in text, text
        s.g.submit("read", "read @projects/later", *OFFLINE)
        shown = f"virtio {disk(folder).stat().st_size >> 20} MiB, serial ...{serial_of(s)[-8:]}"
        ask(s.g, "question", *question(disk(folder), "virtio", serial_of(s)))
        answer(s.g, "chosen", "yes\n", USED)
        s.g.submit("later", "read @projects/later", "by v0.1.0")
        ask(s.g, "keep-question", shown, *MEANING["changed"], "After a shutdown or reboot this disk opens",
            "at every start with its own files and apps.", "Nothing is copied, merged or deleted.",
            "To undo before then: storage keep --cancel", KEEP, command="storage keep")
        answer(s.g, "keep", "yes\n", *PENDING)
        s.finish()
    with start(folder, "kept", suite="older", launcher=launcher) as s:
        opens(s)
        s.g.submit("later", "read @projects/later", "by v0.1.0")
        s.g.submit("note", f"read {NOTE}", "now")
        s.finish()


def graphical(suite, kind, launcher, name):
    """The two graphical launchers without a status channel."""
    folder = suite.new(kind)
    suite.put(folder, "projects/note", "from v0.1.0")
    launcher = [sys.executable, *launcher, folder, *(["--bochs", "--accel", "tcg"] if kind == "bochs" else ["display"])]
    options = dict(suite="older", launcher=launcher, extra=("-display", "none"), env=dict(QEMU_FLAGS=""))
    held = disk(folder).read_bytes()
    with start(folder, f"{name}-unrecorded", **options) as s:
        command = advised(s.log.read_text(), folder)
        s.g.submit("read", f"read {NOTE}", *OFFLINE)
        s.g.submit("temporary", "write @temporary/note safe", "saved revision 1 (volatile)")
        s.finish(lost=True)
    assert disk(folder).read_bytes() == held
    register(folder, command, "@projects/note", "can then only export its documents")
    for step, before, after in (("recorded", "from v0.1.0", "second"), ("again", "second", "third")):
        with start(folder, f"{name}-{step}", **options) as s:
            assert "offline" not in s.log.read_text(), s.log.read_text()
            s.g.submit("read", f"read {NOTE}", before)
            s.g.submit("write", f"write {NOTE} {after}", f"saved revision {2 if step == 'recorded' else 3} (durable)")
            s.finish()
    assert Volume(disk(folder)).read("projects/note") == b"third"


def bochs(suite):
    graphical(suite, "bochs", ["tools/mvp.py", "run"], "bochs")


def grid(suite):
    graphical(suite, "virtio", ["tools/storage.py", "--folder"], "grid")


def serial_flags():
    return os.environ["QEMU_FLAGS"].replace("-machine pc", "-machine q35").replace("-serial stdio", "-serial mon:stdio")


def serial_session(suite, name, launcher, *commands, kind="older"):
    """Type these commands in a serial session and end it normally. Return what the launcher said."""
    path = suite.base/f"{name}.log"
    with path.open("wb") as log, subprocess.Popen(launcher, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                                  env=os.environ | dict(QEMU_FLAGS=serial_flags(), MAKEFLAGS=""), start_new_session=True) as launcher:
        try:
            s = Serial(launcher, log)
            s.prompt()
            for command, out in commands:
                s.command(command, out)
            launcher.stdin.write(b"\x01x")
            launcher.stdin.flush()
            said = launcher.stderr.read().decode()
            assert launcher.wait(timeout=20) == 0, said
        finally:
            if launcher.poll() is None:  # This test's own launcher and VM.
                os.killpg(launcher.pid, signal.SIGKILL)
    print("PASS", kind, name, flush=True)
    return said


def serial(suite):
    """Three drives of different kinds, with an app-free serial shell. Ctrl+A X ends QEMU normally."""
    folder = suite.new("nvme-ssd", "hdd", "ssd")
    suite.put(folder, "projects/note", "from v0.1.0")
    suite.put(folder, "archive/old", "kept on another drive")
    held = [disk(folder, n).read_bytes() for n in range(3)]

    def run(name, *commands):
        return serial_session(suite, f"serial-{name}", [sys.executable, "tools/storage.py", "--folder", folder, "run"], *commands)

    lost = "provider unavailable\r\nCheck available volumes with storage.\r\n"
    said = run("unrecorded", ("read @projects/note", lost), ("read @archive/old", lost),
               ("write @temporary/note safe", "saved revision 1 (volatile)\r\n"), ("read @temporary/note", "safe\r\n"))
    assert said.count("Zosimos keeps volume-") == 3 and [disk(folder, n).read_bytes() for n in range(3)] == held, said
    register(folder, advised(said, folder), "@projects/note", "@archive/old")
    assert run("recorded", ("read @projects/note", "from v0.1.0\r\n"), ("read @archive/old", "kept on another drive\r\n"),
               ("write @projects/note now", "saved revision 2 (durable)\r\n"), ("write @archive/new too", "saved revision 1 (durable)\r\n")) == ""
    assert run("again", ("read @projects/note", "now\r\n"), ("read @archive/new", "too\r\n")) == ""
    entries = json.loads((folder/pairing.RECORD).read_text())
    assert "recording" not in entries and [e["state"] for e in entries["images"].values()] == ["closed"]*3


def unconverted(text, disks=1):
    """The launcher names the format and the one way forward."""
    assert text.count("it has the disk format from before v0.1.0") == disks and text.count(pairing.CONVERT) == 1, text
    assert " record" not in text.replace("recorded", "") and "type storage use" not in text, text


def converted_grid(suite):
    """Documents, an installed app with its history and a private build cross from the oldest format into today's desktop."""
    folder, package = suite.new("virtio"), (BUILD/"greet.pkg").read_bytes()
    used(disk(folder), package, package[16:32])
    held = contents(folder)
    options = dict(suite="older", extra=("-display", "none"), env=dict(MAKEFLAGS=""))
    with start(folder, "converted-before", launcher=[sys.executable, "tools/storage.py", "--folder", folder, "display"], **options) as s:
        unconverted(s.log.read_text())
        s.g.submit("read", f"read {NOTE}", *OFFLINE)
        s.g.submit("use", "storage use", *INCOMPLETE)
        s.g.submit("temporary", "write @temporary/note safe", "saved revision 1 (volatile)")
        s.finish(lost=True)
    after = contents(folder)
    assert after.keys()-held.keys() <= {"lock"} and all(after[name] == held[name] for name in held)

    source = everything(reader(suite.old).Volume(disk(folder), legacy=True))
    target, original, launcher, _ = follow(suite, folder)
    before = contents(original)
    assert everything(Volume(disk(target))) == source
    second, third = (variant(package, name) for name in ("welcome", "again"))
    with start(target, "converted", launcher=launcher, **options) as s:
        g = s.g
        opens(s)
        g.submit("read", f"read {NOTE}", "fourth version")
        g.submit("apps", "apps", *inventory(second, 3, "welcome"))
        left, right = other_terminal(g)
        g.type("welcome --wait\n")
        right = [BANNER, PROMPT+"welcome --wait", "Waiting. Press Ctrl+C to stop.", ""]
        g.verify_pair("running", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("back", 0, left, right)
        # The converted app keeps running while the first new save continues the old count.
        g.type(f"write {NOTE} fifth\n")
        left = (left[:-1]+[PROMPT+f"write {NOTE} fifth", "saved revision 5 (durable)", PROMPT])[-8:]
        g.verify_pair("saved", 0, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("stopping", 1, left, right)
        g.key("ctrl", "c")
        g.verify_pair("stopped", 1, left, right[:-1]+[STOPPED, PROMPT])
        s.finish()
    # An import and an update carry on from the converted app record.
    (suite.base/"again.pkg").write_bytes(third)
    done = suite.now("import", suite.base/"again.pkg", "@home/again.pkg", folder=target)
    assert done.returncode == 0, done.stderr
    with start(target, "converted-again", launcher=launcher, **options) as s:
        opens(s)
        s.g.submit("read", f"read {NOTE}", "fifth")
        update_app(s.g, "update", "install @home/again.pkg --replace", second, third, 3, UPDATED)
        s.g.submit("apps", "apps", *inventory(third, 4, "again"))
        s.g.submit("run", "again", HELLO)
        s.finish()
    v = Volume(disk(target))
    v.verify()
    app, was = v.read_registrations()[package[16:32]], source[5][package[16:32]]
    assert (app.oid, app.installation, app.revision, app.rollback) == (was[0], was[1], 4, was[5]) and app.token >= source[2]
    assert v.read("projects/song/take one") == b"take\n"*3000 and v.identity == source[0] and v.generation > source[1]
    assert contents(original) == before


def converted_serial(suite):
    """Two disks with work on both. Each keeps its own history, and a save on one leaves the other alone."""
    folder = suite.new("ssd", "hdd")
    for n in (0, 1):
        used(disk(folder, n), app=bytes([n+1])*16)
    launch = lambda start: [*start, f"QEMU_FLAGS={serial_flags()}"]
    lost = "provider unavailable\r\nCheck available volumes with storage.\r\n"
    held = contents(folder)
    said = serial_session(suite, "converted-serial-before", ["make", "storage-run", f"STORAGE_FOLDER={folder}", f"QEMU_FLAGS={serial_flags()}"],
                          ("read @projects/note", lost), ("write @temporary/note safe", "saved revision 1 (volatile)\r\n"))
    unconverted(said, 2)
    assert all(contents(folder)[name] == held[name] for name in held)
    target, original, launcher, _ = follow(suite, folder, "serial")
    before, archive = contents(original), {i for i, d in enumerate(state(target)["disks"]) if d["id"] == state(target)["bindings"]["archive"]}
    assert archive == {1} and state(target)["bindings"]["projects"] == state(target)["disks"][0]["id"]
    sibling = everything(Volume(disk(target, 1)))
    said = serial_session(suite, "converted-serial", launch(launcher), ("read @projects/note", "fourth version\r\n"),
                          ("write @projects/note fifth", "saved revision 5 (durable)\r\n"))
    assert "offline" not in said and everything(Volume(disk(target, 1))) == sibling
    said = serial_session(suite, "converted-serial-again", launch(launcher), ("read @projects/note", "fifth\r\n"),
                          ("write @archive/new too", "saved revision 1 (durable)\r\n"), ("read @archive/new", "too\r\n"))
    assert "offline" not in said and contents(original) == before
    for n in (0, 1):
        assert Volume(disk(target, n)).read("projects/song/take one") == b"take\n"*3000


CASES = {"paired": paired, "bochs": bochs, "grid": grid, "serial": serial, "converted-grid": converted_grid, "converted-serial": converted_serial}


def main(names):
    signal.signal(signal.SIGINT, signal.default_int_handler)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        suite = Suite(Path(tmp).resolve())
        for name in names or CASES:
            CASES[name](suite)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run these tests with Python assertions enabled")
    main(sys.argv[1:])
