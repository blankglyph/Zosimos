"""Exercise the normal paired kit across two terminals, a reboot and two cold moves."""
from contextlib import contextmanager
from hashlib import sha256
import argparse
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile

import regression_frames as frames
from regression_timeline import phase as report_phase
from bundle import BUILD
from decisions import load, lookup
from desk import CHECKING, Desk
from mvp import ARCHIVE
from mvp_vm import boot_channel
from test import recorded_drive
from test_mvp import extract_kit, report_kit
from test_hardware_move import A, B, profile, verify_machine
from test_display import configure_q35, monitor
from test_grid import Grid, BANNER, PROMPT, check_save_as, editor_rows, picker_rows, slow_data_disk
from volume import Volume, append, create


def edit_with_blocked_sibling(g):
    g.submit("install", "install @downloads/greet.pkg", "Checking package... Ctrl+C to stop.",
             "Installed. Use apps to check the build.")
    g.submit("cd", "cd @projects")
    g.submit("original", "write note.txt base", "saved revision 1 (durable)")
    # Leave space for the optional Save As progress frame.
    g.clear("before-copy")
    g.edit("edit", "edit note.txt", "base")
    g.type("my ")
    left, right = g.lines, [BANNER, PROMPT]
    left[-6:] = editor_rows("my base", column=3)
    g.verify("dirty")
    g.key("ctrl", "ret")
    g.verify_pair("open", 1, left, right)
    g.type("greet --wait\n")
    right[-1] += "greet --wait"
    right.extend(["Waiting. Press Ctrl+C to stop.", ""])
    g.verify_pair("blocked", 1, left, right)
    g.key("ctrl", "bracket_right")
    g.verify_pair("return", 0, left, right)
    observed = {}
    for attempt in ("cancel", "collision", "save"):
        report_phase(attempt+" while sibling blocked")
        g.key("ctrl", "k")
        left[-6:] = picker_rows("note-copy.txt")
        g.verify_pair("picker-"+attempt, 0, left, right)
        if attempt == "cancel":
            g.burst("\x1bwrong\n")
            left[-2:] = editor_rows("my base", column=3, status="Save As cancelled. Draft kept.")
        elif attempt == "collision":
            g.type("note.txt\n")
            left[-2:] = editor_rows("my base", column=3, status="Name taken. Ctrl+K for another.")
        else:
            g.type("copy.txt\n")
            left[-2:] = ["Save As > copy.txt", "saved revision 1 (durable)", PROMPT]
        observed[attempt] = sha256(g.verify_pair(attempt, 0, left, right)).digest()
        print("PASS", attempt, "while sibling blocked", flush=True)
    g.key("ctrl", "bracket_right")
    g.verify_pair("resume", 1, left, right)
    g.key("ctrl", "c")
    right[-1:] = ["Command stopped. Check for changes.", PROMPT]
    g.verify_pair("stop", 1, left, right)
    g.type("reboot\n")
    g.lines = [BANNER, PROMPT]
    g.verify("boot", timeout=25)
    # The saved evidence must still match both panes after the guest restarts.
    for step, expected in observed.items():
        picture = frames.pixels(BUILD/f"display-{g.name}-{step}.ppm")
        assert sha256(picture.split(b"\n", 3)[3]).digest() == expected, step


@contextmanager
def guest(folder, name, machine, events=None, *, data="volume-0.img", slow=False):
    report_phase(name)
    stages = []
    with monitor(events=events) as (qmp, execute), boot_channel(observe=stages.append) as channel, \
            (BUILD/f"system-{name}.log").open("wb") as log:
        args = [arg.replace("file=volume-0.img", f"file={data}") for arg in profile(machine)]
        if slow:
            args = slow_data_disk(args)
        cmd = [os.environ["QEMU"], *recorded_drive(args, folder/"boot.img"), *qmp, *channel]
        with subprocess.Popen(cmd, cwd=folder, stdout=log, stderr=subprocess.STDOUT) as vm:
            try:
                g = Grid(execute, f"system-{name}", stages=stages)
                verify_machine(execute, machine)
                yield g, vm
            finally:
                if vm.poll() is None:
                    vm.kill()


def unrelated_disk(folder, original):
    # Substitute a valid volume of the same size with the same document path.
    # The real data image is never attached during this boot.
    other = folder/"unrelated"
    other.mkdir()
    (other/"boot.img").hardlink_to(folder/"boot.img")
    disk = other/"volume-0.img"
    identity = create(disk, blocks=original.blocks)
    assert identity != original.identity
    append(Volume(disk), "projects/note.txt", b"unrelated")
    before = disk.read_bytes()
    with guest(other, "unrelated", A) as (g, vm):
        g.submit("refuse", "write @projects/note.txt risky", "provider unavailable",
                 "Check available volumes with storage.")
        g.submit("temporary", "write @temporary/note safe", "saved revision 1 (volatile)")
        g.submit("read", "read @temporary/note", "safe")
        # This is the recorded drive with another volume on it. A storage service opened it before
        # refusing it, so nobody may leave it out of the check, not even with a yes.
        desk = Desk(g)
        for word in ("shutdown", "reboot"):
            desk.put(word, CHECKING, "Storage unavailable. Check and retry.")
        desk.put("read @temporary/note", "safe")
        assert vm.poll() is None
    assert disk.read_bytes() == before
    print("PASS unrelated volume unchanged, temporary work available", flush=True)


def session(folder, name, machine, expected, *, slow=False):
    events = []
    with guest(folder, name, machine, events, slow=slow) as (g, vm):
        # One press must repeat on guest deadlines and stop after release.
        # Verify the next command still works before touching the files.
        g.repeat()
        if name == "start":
            edit_with_blocked_sibling(g)
        g.submit("source", "read @projects/note.txt", "base")
        g.submit("copy", "read @projects/copy.txt", expected)
        g.submit("run", "greet", "Hello from a local application!")
        if name == "changed":
            # Verify writes through the replacement controller on the return boot.
            g.edit("reopen", "edit @projects/copy.txt", expected)
            g.key("end")
            g.type(" updated")
            expected += " updated"
            g.lines[-6:] = editor_rows(expected, column=len(expected))
            g.verify("modified")
            g.save("durable", "saved revision 2 (durable)")
        g.type("shutdown\n")
        status = vm.wait(timeout=15)
        assert status == 0, status
    power = [(e["event"], e.get("data", {}).get("reason")) for e in events
             if e["event"] in ("RESET", "SHUTDOWN")]
    assert power and power[-1] == ("SHUTDOWN", "guest-shutdown"), power
    assert power.count(("RESET", "guest-reset")) == (1 if name == "start" else 0), power
    return expected


def run(*, slow=False):
    # Keep this journey discoverable from the rules behind its assertions.
    entries, areas, _ = load()
    direct, _ = lookup(entries, areas, ["tools/test_system.py"])
    expected = {"025", "027", "044", "071", "126", "HW-16"}
    assert expected <= direct, f"Missing system scenario links: {sorted(expected - direct)}"
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp)
        package = extract_kit(kit, folder)
        boot, disk = folder/"boot.img", folder/"volume-0.img"
        digest = sha256(boot.read_bytes()).hexdigest()
        identity = Volume(disk).identity
        print(f"Boot SHA-256 {digest}, volume {identity}", flush=True)
        report_kit(folder)
        expected = "my base"
        initial = None
        for name, machine in (("start", A), ("changed", B), ("back", A)):
            expected = session(folder, name, machine, expected, slow=slow and name == "start")
            assert sha256(boot.read_bytes()).hexdigest() == digest
            saved = Volume(disk)
            saved.verify()
            assert saved.identity == identity
            assert saved.read("projects/note.txt") == b"base"
            assert saved.read("projects/copy.txt") == expected.encode()
            assert "projects/wrong" not in saved.paths
            app, = saved.read_registrations().values()
            assert app.command == b"greet" and app.digest == sha256(package).digest()
            state = app, saved.paths["projects/note.txt"], saved.paths["projects/copy.txt"]
            if initial is None:
                initial = state
            assert state == initial
            if name == "changed":
                unrelated_disk(folder, saved)
            print(f"PASS {name} application, guest power, file identities and contents", flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the system test with Python assertions enabled")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--slow-save", action="store_true", help="run both Save As checks at 30 writes/s")
    args = parser.parse_args()
    if args.slow_save:
        configure_q35(serial="none")
        check_save_as(slow=True)
        print("PASS grid Save As at 30 writes/s", flush=True)
    run(slow=args.slow_save)
