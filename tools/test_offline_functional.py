"""Interrupt a paired save beside an installed, blocked command. Functional checks only."""
from hashlib import sha256
import json
from pathlib import Path
import sys
import tempfile
import time
import zipfile

from bundle import BUILD
from desk import BUSY, CHECKING as POWER_CHECK
from mvp import ARCHIVE
from mvp_vm import FUNCTIONAL, select_profile
from provision import settle
from regression_timeline import phase
from storage import exclusive
from test_application import CHECKING, INSTALLED, inventory
from test_boot import memory, symbols, tasks
from test_grid import BANNER, PROMPT, editor_rows, picker_rows
from test_hardware_move import A, profile
from test_mvp import extract_kit, report_kit
from test_offline import (NOTE, controls, coordinator, grant_check, machine, replacement_plan,
                          stored, wait_coordinator)
from test_recovery import generation, proof, stats
from volume import Volume


def install(folder, *, name="functional-install"):
    with zipfile.ZipFile(ARCHIVE) as kit:
        package = extract_kit(kit, folder)
    # Give this extraction its own installation without importing another package.
    with exclusive(folder):
        settle(folder, json.loads((folder/"mounts.json").read_text()))
    boot, disk = folder/"boot.img", folder/"volume-0.img"
    digest = sha256(boot.read_bytes()).digest()
    identity = Volume(disk).identity
    print("Boot SHA-256", digest.hex(), "volume", identity, flush=True)
    report_kit(folder)
    with machine(folder, name, profile(A)) as (g, vm):
        g.submit("install", "install @downloads/greet.pkg", CHECKING, INSTALLED)
        g.submit("apps", "apps", *inventory(package, 1))
        g.submit("write", f"write @{NOTE} base", "saved revision 1 (durable)")
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    assert sha256(boot.read_bytes()).digest() == digest
    before = stored(disk)
    assert (before["volume"], before["text"], before["revision"]) == (identity, b"base", 1)
    app, = before["registrations"].values()
    assert (app.command, app.revision, app.digest) == (b"greet", 1, sha256(package).digest())
    return before, package, digest


def sibling(read, kernel, *, stopped=False):
    # A painted line alone cannot prove the installed job is still waiting.
    # Allow the write to complete before wait_any, and collection after Ctrl+C.
    deadline = time.monotonic()+2
    while True:
        table = [(name, task[728]) for name, task in tasks(read, kernel)]
        names = [name for name, _ in table]
        assert names.count("terminal") == names.count("shell") == 2, table
        states = [state for name, state in table if name == "greet"]
        if states == ([] if stopped else [7]):  # Watching (tools/boot_layout)
            return
        assert time.monotonic() < deadline, table
        time.sleep(.01)


def blocked_pair(g):
    g.clear("before-copy")
    g.edit("open", f"edit @{NOTE}", "base")
    g.type("my ")
    left, right = g.lines, [BANNER, PROMPT]
    left[-6:] = editor_rows("my base", column=3)
    g.verify("draft")
    g.key("ctrl", "ret")
    g.verify_pair("second", 1, left, right)
    g.type("greet --wait\n")
    right[-1] += "greet --wait"
    right.extend(["Waiting. Press Ctrl+C to stop.", ""])
    g.verify_pair("blocked", 1, left, right)
    g.key("ctrl", "bracket_right")
    g.verify_pair("return", 0, left, right)
    return left, right


def cancel(g, read, kernel, left, right):
    g.key("ctrl", "bracket_right")
    g.verify_pair("other", 1, left, right)
    sibling(read, kernel)
    g.key("ctrl", "c")
    right[-1:] = ["Command stopped. Check for changes.", PROMPT]
    g.verify_pair("stopped", 1, left, right, timeout=2)
    sibling(read, kernel, stopped=True)
    g.type("reboot\n")
    right[-1] += "reboot"
    right.extend([POWER_CHECK, BUSY, PROMPT])
    g.verify_pair("busy", 1, left, right, timeout=2)
    g.key("ctrl", "bracket_right")


def publications(before, after, token):
    # Recovery only confirms the original commit. The one fresh object is
    # allocated at the watermark it published. Its receipt belongs to the
    # replacement provider (attempt 1, four disjoint token sequences).
    flag = 1 << 63
    copy = (token & ~flag)+1
    second = flag | ((copy//4+1)*4+1)
    final = "projects/final"
    assert final not in before["paths"] and copy not in before["paths"].values()
    expected = dict(before, generation=before["generation"]+2, next_id=(second & ~flag)+1,
                    revision=2, token=token, text=b"my base",
                    paths={**before["paths"], final: copy},
                    others={**before["others"], final: (copy, 1, second, sha256(b"my new base").digest())})
    assert after == expected, [key for key in expected if after.get(key) != expected[key]]
    print("Publications", after["generation"], "original", after["object"], token,
          "copy", copy, second, flush=True)


def interrupted(folder, images, before):
    k = images["kernel"]
    with machine(folder, "functional-save", profile(A), debug=True) as (g, vm):
        def read(address, size):
            return memory(g, folder, address, size)

        original = grant_check(g, read, k)
        old = generation(read, k)
        coord, first = coordinator(read, k)
        left, right = blocked_pair(g)
        sibling(read, k)
        print("Two terminal sessions, greet waiting", flush=True)
        with replacement_plan(images, coord).run(folder) as finish:
            g.key("ctrl", "s")
            progress = "Checking save... Keep editing."
            left[-6:] = editor_rows("my base", column=3, status=progress)
            g.verify_pair("checking", 0, left, right, timeout=5)
            finish()  # No QMP stops before the existing fault fixture has detached.
            token = proof(folder, before)
            table = wait_coordinator(g, read, k, first)
            new, current = generation(read, k), coordinator(read, k)[1]
            assert table["persistent"][728] == 6 and new > old and current > first
            assert table["greet"][728] == 7
            assert grant_check(g, read, k) == original
            print("Offline replacement", first, "->", current, "provider", old, "->", new, flush=True)
            g.type("new ")
            left[-6:] = editor_rows("my new base", column=7, status=progress)
            g.verify_pair("fresh", 0, left, right, timeout=2)
            cancel(g, read, k, left, right)
            left[-6:] = editor_rows("my new base", column=7, status="Save unknown. ^S Check  ^K Save As")
            g.verify_pair("unknown", 0, left, right, timeout=6)
            # Observe effects only. No replay and exactly one fresh durability barrier.
            _, writes, flushes = stats(g)
            g.key("ctrl", "s")
            left[-6:] = editor_rows("my new base", column=7, status="Saved r2 durable. Unsaved edits.")
            g.verify_pair("checked", 0, left, right, timeout=6)
            assert stats(g)[1:] == (writes, flushes+1)
            print("Busy reboot refused, receipt confirmed with one flush and no rewrite", flush=True)
        g.key("ctrl", "k")
        left[-6:] = picker_rows("@projects/note-copy.txt")
        g.verify_pair("picker", 0, left, right)
        g.type("@projects/final\n")
        g.quit_copy("final", left, "@projects/final", "my new base", 7, pane=0)
        left[-2:] = ["Save As > @projects/final", "saved revision 1 (durable)", PROMPT]
        g.verify_pair("saved", 0, left, right)
        assert g.stages.count(0xb0) == 1
        assert grant_check(g, read, k) == original
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    disk = folder/"volume-0.img"
    after = stored(disk)
    publications(before, after, token)
    assert Volume(disk).read("projects/final") == b"my new base"
    return after


def main():
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        folder = Path(tmp).resolve()
        phase("functional install")
        before, package, digest = install(folder)
        images = {name: symbols(folder, name) for name in ("kernel", "filesystem", "shell", "block", "hwcoord", "init")}
        phase("interrupted save beside blocked greet")
        state = interrupted(folder, images, before)
        assert sha256((folder/"boot.img").read_bytes()).digest() == digest
        print("PASS interrupted save beside blocked greet", flush=True)
        controls(folder, images, state, package, digest, command="greet")


if __name__ == "__main__":
    if not __debug__ or len(sys.argv) != 1:
        raise SystemExit("Run with assertions enabled and no arguments")
    main()
