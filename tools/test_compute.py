"""Save, repeat a key and cancel beside an installed worker that never yields.

Run both checks with make test-compute. The frames and guest replies show
visible progress. They cannot identify the interrupt that scheduled a task.
"""
import argparse
from contextlib import contextmanager
from hashlib import sha256
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import zipfile

from regression_timeline import phase as report_phase
from fixture_io import copy_image
from bundle import BUILD
from mvp import ARCHIVE
from mvp_vm import FUNCTIONAL, boot_channel, flags, select_profile
from test import recorded_drive
from test_application import CHECKING, INSTALLED, inventory
from test_display import capture, monitor, terminal_grid, verify_accel
from test_grid import BANNER, PROMPT, Grid, editor_rows, move_pointer, pointer_tip
from test_mvp import extract_kit
from volume import Volume

PACKAGE = BUILD/"compute.pkg"
NOTE = "projects/note.txt"
SAVED = "saved revision 2 (durable)"
STOPPED = "Command stopped. Check for changes."


class Finished(AssertionError):
    """The worker completed before the step that needed it running."""


def result(run):
    # Final unsigned 64-bit values after 2,200,000,000 rounds in
    # examples/compute/main.odin, independently checked with a scalar loop.
    return {1: "fbc18e82678631ad", 2: "80f16cc773b65f0a"}[run]


def settle(g, step, active, left, right, done, timeout=30):
    # Both panes come from one frame. Finished output stays on screen, so
    # give up as soon as it appears instead of waiting for the timeout.
    deadline = time.monotonic() + timeout
    while True:
        try:
            return g.verify_pair(step, active, left, right, timeout=0)
        except AssertionError as error:
            missing = error
        try:
            g.verify_pair(step + "-late", active, left, done, timeout=0)
        except AssertionError:
            pass
        else:
            raise Finished(f"{g.name} {step}: the worker finished before this step could complete")
        if time.monotonic() > deadline:
            raise missing
        time.sleep(0.02)


def launch(g, left, right, run):
    """Start the worker on the right. Return its running and finished panes."""
    command = f"compute {run}"
    g.type(command + "\n")
    rows = right[:-1] + [PROMPT + command, f"Compute {run} started."]
    running = (rows + [""])[-8:]
    done = (rows + [f"Compute {run} finished {result(run)}", PROMPT])[-8:]
    settle(g, f"started-{run}", 1, left, running, done)
    return running, done


def open_pair(g):
    g.edit("open", f"edit @{NOTE}", "base")
    g.type("my ")
    left, right = g.lines, [BANNER, PROMPT]
    left[-6:] = editor_rows("my base", column=3)
    g.verify("draft")
    g.key("ctrl", "ret")
    g.verify_pair("second", 1, left, right)
    return left, *launch(g, left, right, 1)


def save_beside_worker(g, left, running, done):
    g.key("ctrl", "s")
    left = left[:-6] + [SAVED, PROMPT]
    settle(g, "overlap", 0, left, running, done)
    return left


def repeat_beside_worker(g, left, running, done):
    g.type("echo ")
    prefix = left[:-1] + [PROMPT + "echo "]
    settle(g, "prefix", 0, prefix, running, done)
    # Cross the two panes repeatedly without selecting the worker. Keep
    # the duration fixed even on a busy host. Do not make up missed moves.
    g.edge(True, "a")
    end = time.monotonic()+0.82
    moves = 0
    while time.monotonic()+0.016 < end:
        move_pointer(g, 300+40*abs(moves%36-18), 505)
        moves += 1
        time.sleep(0.008)
    move_pointer(g, 1020, 505)
    time.sleep(max(0, end-time.monotonic()))
    g.edge(False, "a")
    assert moves >= 19, moves

    # Allow the last paint to arrive. Host timing varies, so match a range
    # of repeat counts, then require the exact same line through cancellation.
    time.sleep(0.15)
    frame = capture(g.execute, g.name + "-released", 1920, 1080, first=False)
    for count in range(2, 31):
        letters = "a" * count
        held = left[:-1] + [prefix[-1] + letters]
        expected = terminal_grid(held, True, area=(270, 368, 660, 344))
        if all(frame[at:at+len(row)] == row for at, row in expected):
            break
    else:
        raise AssertionError("expected repeated text in the focused terminal")
    time.sleep(0.6)
    released = settle(g, "repeat-stopped", 0, held, running, done, timeout=0)
    for at, pixels in pointer_tip(1020, 505):
        assert released[at:at+len(pixels)] == pixels, "missing final pointer position beside compute"
    print(f"One press produced {count} letters during {moves+1} moves beside compute", flush=True)
    return held, letters


def overlap(g, identity, oid, package, observe=None):
    left, running, done = open_pair(g)
    g.key("ctrl", "bracket_right")
    settle(g, "return", 0, left, running, done)
    if observe:
        observe()
    left = save_beside_worker(g, left, running, done)
    left, letters = repeat_beside_worker(g, left, running, done)
    if observe:
        observe()
    g.key("ctrl", "bracket_right")
    settle(g, "refocus", 1, left, running, done)
    # Require a cancellation reply for this launch before reusing the pane.
    g.key("ctrl", "c")
    right = running[:-1] + [STOPPED, PROMPT]
    settle(g, "cancel", 1, left, right, done)

    def command(step, slot, line, *output):
        rows = (left, right)[slot]
        g.type(line + "\n")
        rows[-1] += line
        rows[:] = (rows + [*output, PROMPT])[-8:]
        g.verify_pair(step, slot, left, right)

    command("right", 1, "echo right", "right")
    g.key("ctrl", "bracket_right")
    g.verify_pair("left-focus", 0, left, right)
    command("held-line", 0, "", letters)
    command("left", 0, "echo left", "left")
    g.key("ctrl", "bracket_right")
    g.verify_pair("right-focus", 1, left, right)
    _, done = launch(g, left, right, 2)
    g.verify_pair("completed", 1, left, done, timeout=30)
    g.type("reboot\n")
    g.lines = [BANNER, PROMPT]
    g.verify("boot", timeout=25)
    g.submit("read", f"read @{NOTE}", "my base")
    info = f"volume {identity} object {oid} revision 2 bytes 7"
    g.submit("info", f"info @{NOTE}", *(info[i:i+44] for i in range(0, len(info), 44)))
    g.submit("apps", "apps", *inventory(package, 1, "compute"))


def late_save(g, identity, oid, package):
    left, running, done = open_pair(g)
    g.verify_pair("finished", 1, left, done, timeout=30)
    g.key("ctrl", "bracket_right")
    g.verify_pair("return", 0, left, done)
    # The save still succeeds. The same check must refuse it as overlap.
    try:
        save_beside_worker(g, left, running, done)
    except Finished as error:
        print("Expected refusal:", error, flush=True)
    else:
        raise AssertionError("accepted a save that began after the worker finished")


CHECKS = {"overlap": overlap, "late-save": late_save}


@contextmanager
def guest(folder, name, reboots=0):
    events, stages = [], []
    with monitor(events=events) as (qmp, execute), boot_channel(observe=stages.append) as channel, \
            (BUILD/f"{name}.log").open("wb") as log:
        cmd = [os.environ["QEMU"], *recorded_drive(flags(FUNCTIONAL, paired=True, headless=True), folder/"boot.img"), *qmp, *channel]
        with subprocess.Popen(cmd, cwd=folder, stdout=log, stderr=subprocess.STDOUT) as vm:
            try:
                g = Grid(execute, name, stages=stages)
                verify_accel(execute, FUNCTIONAL)
                yield g
                g.type("shutdown\n")
                status = vm.wait(timeout=15)
                assert status == 0, status
            finally:
                if vm.poll() is None:
                    vm.kill()
    power = [(e["event"], e.get("data", {}).get("reason")) for e in events if e["event"] in ("RESET", "SHUTDOWN")]
    assert power == [("RESET", "guest-reset")]*reboots + [("SHUTDOWN", "guest-shutdown")], power


def stored(disk):
    v = Volume(disk)
    v.verify()
    oid = v.paths[NOTE]
    others = {name: (key, v.entries[key][7], v.entries[key][8], sha256(v.read(name)).digest())
              for name, key in v.paths.items() if key != oid and not v.entries[key][2]}
    return dict(volume=v.identity, paths=v.paths, others=others, object=oid, revision=v.entries[oid][7],
                token=v.entries[oid][8], next_id=v.next_id, generation=v.generation,
                text=v.read(NOTE), registrations=v.read_registrations())


def prepare(folder):
    """Import into the stopped workspace, then install from the ordinary shell."""
    with zipfile.ZipFile(ARCHIVE) as kit:
        extract_kit(kit, folder)
    subprocess.run([sys.executable, "tools/storage.py", "--folder", folder, "import", PACKAGE,
                    "@downloads/compute.pkg"], check=True)
    digest = sha256((folder/"boot.img").read_bytes()).digest()  # The import set the kit up. No guest may change it.
    package = PACKAGE.read_bytes()
    with guest(folder, "compute-prepare") as g:
        g.submit("install", "install @downloads/compute.pkg", CHECKING, INSTALLED)
        g.submit("apps", "apps", *inventory(package, 1, "compute"))
        g.submit("write", f"write @{NOTE} base", "saved revision 1 (durable)")
    assert sha256((folder/"boot.img").read_bytes()).digest() == digest
    before = stored(folder/"volume-0.img")
    assert (before["text"], before["revision"]) == (b"base", 1), before
    app, = before["registrations"].values()
    assert (app.command, app.revision, app.digest) == (b"compute", 1, sha256(package).digest()), app
    return before, package, digest


def check_saved(before, after, text=b"my base"):
    # Only the editor publishes a change. Its save token and the allocation
    # watermark must reach disk together, even across the guest reboot.
    assert after["next_id"] > before["next_id"], (before, after)
    token = (1 << 63) | (after["next_id"] - 1)
    expected = {**before, "text": text, "revision": 2, "token": token,
                "next_id": after["next_id"], "generation": before["generation"] + 1}
    assert after == expected, (expected, after)
    print(f"Editor save token {token}, volume generation {after['generation']}", flush=True)


def main(names):
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        base = Path(tmp)/"base"
        base.mkdir()
        before, package, digest = prepare(base)
        for name in names:
            report_phase("compute "+name)
            folder = Path(tmp)/name
            folder.mkdir()
            for file in ("boot.img", "volume-0.img"):
                copy_image(base/file, folder/file)
            with guest(folder, f"compute-{name}", reboots=int(name == "overlap")) as g:
                CHECKS[name](g, before["volume"], before["object"], package)
            check_saved(before, stored(folder/"volume-0.img"))
            assert sha256((folder/"boot.img").read_bytes()).digest() == digest
            print(f"PASS compute {name}", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("check", nargs="?", choices=CHECKS, help="run one check (default both)")
    args = parser.parse_args()
    if not __debug__:
        raise SystemExit("Run the compute test with Python assertions enabled")
    select_profile(FUNCTIONAL)
    main([args.check] if args.check else CHECKS)
