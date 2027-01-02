"""Exercise all sixteen release steps in a single Q35 process per pass."""
import argparse
from hashlib import file_digest, sha256
import json
import os
from pathlib import Path
import subprocess
import tempfile
from unittest.mock import patch
import zipfile

from fixture_io import unpack_kit
from bundle import BUILD
import provision
from mvp import ARCHIVE, GTK, PRESENTER, PAIRED_BUILD, prepare_workspace
from mvp_vm import FUNCTIONAL, add_accel, flags, paired_display, select_profile
from storage import exclusive
from test import recorded_drive
from test_display import monitor, verify_accel
from test_grid import BANNER, PROMPT, Grid, editor_rows
from volume import NAMES, Volume, append, create


def workflow(g):
    # Boot and first focused prompt are checked by Grid.__init__.
    g.submit("hello", "echo hello", "hello")
    g.submit("collections", "ls @", "@home", "@documents", "@projects", "@downloads", "@archive", "@temporary")
    g.submit("directory", "mkdir @projects/demo")
    g.submit("enter", "cd @projects/demo")
    g.submit("write", "write note first", "saved revision 1 (durable)")
    g.edit("open", "edit note", "first")
    g.key("end")
    g.type(" second")
    expected = "first second"
    g.lines[-6:] = editor_rows(expected, column=len(expected))
    g.verify("edited")
    g.save("committed", "saved revision 2 (durable)")

    left, right = g.lines, [BANNER, PROMPT]
    g.key("ctrl", "ret")
    g.verify_pair("two", 1, left, right)

    def command(step, slot, line, *output):
        rows = (left, right)[slot]
        g.type(line+"\n")
        rows[-1] += line
        rows[:] = (rows + [*output, PROMPT])[-8:]
        g.verify_pair(step, slot, left, right)

    command("right", 1, "echo right", "right")
    g.key("ctrl", "bracket_right")
    g.verify_pair("focus-left", 0, left, right)
    command("left", 0, "echo left", "left")
    command("install", 0, "install @downloads/greet.pkg", "Checking package... Ctrl+C to stop.",
            "Installed. Use apps to check the build.")
    greeting = "Hello from a local application!"
    command("run", 0, "greet", greeting)
    g.type("greet --wait\n")
    left[-1] += "greet --wait"
    left[:] = (left + ["Waiting. Press Ctrl+C to stop.", ""])[-8:]
    g.verify_pair("blocked", 0, left, right)
    g.key("ctrl", "c")
    left[:] = (left[:-1] + ["Command stopped. Check for changes.", PROMPT])[-8:]
    g.verify_pair("stopped", 0, left, right)
    command("after-stop", 0, "echo ready", "ready")
    g.key("ctrl", "bracket_right")
    g.verify_pair("focus-right", 1, left, right)
    command("sibling", 1, "echo still here", "still here")
    g.type("reboot\n")
    g.lines = [BANNER, PROMPT]
    g.verify("boot", timeout=25)
    g.submit("readback", "read @projects/demo/note", expected)
    g.submit("installed", "greet", greeting)
    g.type("shutdown\n")
    return expected.encode()


def check_workspace(*, paired=False):
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        with patch("mvp.append", side_effect=OSError("interrupted import")):
            try:
                prepare_workspace(folder, paired=paired)
            except OSError as error:
                assert str(error) == "interrupted import"
            else:
                raise AssertionError("expected an interrupted import")
        assert not (folder / "mounts.json").exists() and not (folder / "boot.img").exists()
        disk = folder / "volume-0.img"
        before = sha256(disk.read_bytes()).digest()
        for profile in (paired, not paired):
            try:
                prepare_workspace(folder, paired=profile)
            except ValueError as error:
                assert "expected an empty MVP workspace" in str(error)
            else:
                raise AssertionError("reused an interrupted workspace")
            assert sha256(disk.read_bytes()).digest() == before

    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        prepare_workspace(folder, paired=paired)
        disk = folder / "volume-0.img"
        before = sha256(disk.read_bytes()).digest()
        prepare_workspace(folder, paired=paired)
        assert sha256(disk.read_bytes()).digest() == before
        boot = folder / "boot.img"
        digest = sha256(boot.read_bytes()).digest()
        try:
            prepare_workspace(folder, paired=not paired)
        except ValueError as error:
            assert "wrong MVP display profile" in str(error)
        else:
            raise AssertionError("accepted a workspace from another profile")
        assert sha256(boot.read_bytes()).digest() == digest
        assert sha256(disk.read_bytes()).digest() == before
        disk.rename(folder / "original.img")
        try:
            prepare_workspace(folder, paired=paired)
        except ValueError as error:
            assert "missing data disk" in str(error)
        else:
            raise AssertionError("accepted a workspace with a missing disk")
        assert not disk.exists()
    print("PASS interrupted setup, workspace reuse, profile isolation and missing disk refusal", flush=True)


TERMS = ("LICENSE", "LICENSING.md", "user/console/font-license.txt",
         "LICENSES/Apache-2.0.txt", "LICENSES/Host.txt", "LICENSES/LGPL-2.1.txt",
         "LICENSES/MIT.txt", "LICENSES/Odin.txt", "LICENSES/Unicode-3.0.txt",
         "LICENSES/compiler-rt.txt")


def check_kit(folder):
    for name in TERMS:
        data = (folder / name).read_bytes()
        assert data and data == Path(name).read_bytes(), name
    guide = (folder / "README.md").read_text()
    assert "LICENSING.md" in guide and "sha256sum zosimos-mvp.zip" in guide
    assert (folder / "interactive.py").read_bytes() == Path("tools/interactive.py").read_bytes()
    for program in (GTK, PRESENTER):
        binary = (folder / program.name).read_bytes()
        assert binary == program.read_bytes()
        assert binary.startswith(b"\x7fELF\x02\x01")
        assert os.fsencode(Path.cwd()) not in binary and os.fsencode(Path.home()) + b"/" not in binary
    for name in ("pairing.py", "provision.py", "release.py"):
        assert (folder / name).read_bytes() == (Path("tools") / name).read_bytes()
    assert (folder / "run.py").read_bytes() == Path("tools/mvp_vm.py").read_bytes()
    assert (folder / "README.md").read_bytes() == Path("docs/guides/getting-started.md").read_bytes()
    # A ZIP allowlist alone cannot detect developer paths inside guest binaries.
    for name in ("boot.img", "volume-0.img"):
        data = (folder / name).read_bytes()
        for marker in (b".debug_info", b".debug_line", b".symtab", os.fsencode(Path.cwd()),
                       os.fsencode(Path.home()) + b"/"):
            assert marker not in data, f"development data in {name}: {marker!r}"
        del data
    disk = folder / "volume-0.img"
    initial = Volume(disk)
    initial.verify()
    manifest = json.loads((folder / "mounts.json").read_text())
    assert paired_display(manifest)
    serial = manifest["disks"][0]["serial"]
    assert len(serial) == 20 and serial.encode() in (folder/"boot.img").read_bytes()
    assert manifest["disks"] == [dict(name=disk.name, kind="virtio", id=initial.identity, serial=serial, blocks=4096,
                                      template=sha256(disk.read_bytes()).hexdigest())]
    assert manifest["bindings"] == dict.fromkeys(NAMES, initial.identity)
    package = initial.read("downloads/greet.pkg")
    assert package == (PAIRED_BUILD / "greet.pkg").read_bytes()
    assert not initial.read_registrations()
    # Compare even unused sectors with a new disk of the same identity.
    fresh = folder / "expected.img"
    create(fresh, identity=initial.identity)
    append(Volume(fresh), "downloads/greet.pkg", package)
    with disk.open("rb") as a, fresh.open("rb") as b:
        assert file_digest(a, "sha256").digest() == file_digest(b, "sha256").digest()
    fresh.unlink()
    return package


def extract_kit(kit, folder):
    assert sorted(kit.namelist()) == sorted([*TERMS,
        "README.md", "boot.img", "interactive.py", "mounts.json", "pairing.py",
        "presenter-gtk", "presenter-interactive", "provision.py", "release.py", "run.py", "volume-0.img"])
    assert not kit.comment and all(not info.comment and not info.extra for info in kit.infolist())
    for program in (GTK, PRESENTER):
        assert (kit.getinfo(program.name).external_attr >> 16) & 0o100
    unpack_kit(kit, folder)
    # Python zipfile drops the executable bit. Compare against the source
    # build before running the extracted presenter in a disposable workspace.
    package = check_kit(folder)
    for program in (GTK, PRESENTER):
        (folder / program.name).chmod(0o700)
    return package


def report_kit(folder):
    """Name the kit under test. Every extraction has its own identity, so fill the ZIP's back in. Any other difference fails."""
    state = json.loads((folder/"mounts.json").read_text())
    disk, kit = state["disks"][0], state["kit"]
    data = provision.filled((folder/"boot.img").read_bytes(), kit["boot"], (disk["id"], disk["serial"]), (kit["id"], kit["serial"]))
    with zipfile.ZipFile(ARCHIVE) as shipped:
        assert data == shipped.read("boot.img"), "this is not the boot image of the kit"
    print(f"Shipped kit {sha256(data).hexdigest()} volume {kit['id']}", flush=True)


def acceptance(number, accel, *, window=False):
    prefix = "mvp"
    if window:
        prefix += "-window"
    name = f"{prefix}-kvm-{number}" if accel == "kvm" else f"{prefix}-{number}"
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp)
        package = extract_kit(kit, folder)
        boot = folder / "boot.img"
        before = sha256(boot.read_bytes()).digest()
        disk = folder / "volume-0.img"
        events = []
        with monitor(events=events) as (qmp, execute), (BUILD/f"{name}.log").open("wb") as log:
            profile = flags(accel, paired=True, headless=not window)
            # Guard the release defaults separately from the four-CPU
            # diagnostic harness. Extra idle CPUs can consume host cores.
            for option, value in (("-smp", "1"), ("-m", "2G"), ("-serial", "none"), ("-net", "none")):
                assert profile.count(option) == 1 and profile[profile.index(option)+1] == value, option
            cmd = [os.environ["QEMU"], *recorded_drive(profile, boot), *qmp]
            with subprocess.Popen(cmd, cwd=folder, stdout=log, stderr=subprocess.STDOUT) as vm:
                try:
                    grid = Grid(execute, name)
                    verify_accel(execute, accel)
                    expected = workflow(grid)
                    status = vm.wait(timeout=15)
                    assert status == 0, status
                finally:
                    if vm.poll() is None:
                        vm.kill()
        power = [(e["event"], e.get("data", {}).get("reason")) for e in events
                 if e["event"] in ("RESET", "SHUTDOWN")]
        assert ("RESET", "guest-reset") in power and power[-1] == ("SHUTDOWN", "guest-shutdown"), power
        assert sha256(boot.read_bytes()).digest() == before
        saved = Volume(disk)
        saved.verify()
        assert saved.read("projects/demo/note") == expected
        registration, = saved.read_registrations().values()
        assert registration.command == b"greet" and registration.digest == sha256(package).digest()
        print(f"PASS {name} (16 steps, guest reboot and shutdown, disk verified)", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--window", action="store_true", help="use the kit window during functional checks")
    add_accel(parser, FUNCTIONAL)
    args = parser.parse_args()
    select_profile(args.accel)
    if not __debug__:
        raise SystemExit("Run test-mvp with Python assertions enabled")
    check_workspace(paired=True)
    for number in (1, 2):
        acceptance(number, args.accel, window=args.window)
