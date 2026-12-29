"""Keep installed applications alive through desktop and registry changes on paired Q35."""
from hashlib import sha256
from pathlib import Path
import tempfile

from desk import BUSY, CHECKING as POWER_CHECK
from mvp_vm import FUNCTIONAL, select_profile
from test_application import (CHECKING, EMPTY_APPS, INSTALLED, REMOVED, UNKNOWN_COMMAND, UPDATED,
                              inventory, probe_builds, sealed, update_app, variant, verify_seals)
from test_boot import memory, symbols
from test_grid import BANNER, PROMPT, editor_rows
from test_hardware_move import A, profile
from test_input_recovery import exit_on_reply
from test_offline import machine
from test_offline_functional import NOTE, install, sibling
from test_recovery import generation
from test_system import guest
from volume import Volume, append


WAITING = "Waiting. Press Ctrl+C to stop."
STOPPED = "Command stopped. Check for changes."
HELLO = "Hello from a local application!"
NO_JOBS = "No running commands."
KEPT = "Unused builds removed 0"
FREED = "Unused builds removed 1"


def registration(v, revision, name, package, previous=None):
    records = v.read_registrations()
    assert list(records) == [package[16:32]]
    r = records[package[16:32]]
    assert (r.revision, r.command, r.digest) == (revision, name.encode(), sha256(package).digest())
    assert v.seals[r.digest.hex()] == r.active
    if previous:
        assert r.previous == sha256(previous).digest() and v.seals[r.previous.hex()] == r.rollback
    else:
        assert not r.rollback and not any(r.previous)
    print("Registration", r.installation.hex(), r.oid, revision, r.token, name, r.active,
          r.digest.hex(), r.rollback, r.previous.hex(), flush=True)
    return r


def pause_application(g, name):
    """Use the installed program as the first job of this boot, then detach its view."""
    command = name+" --wait"
    g.type(command+"\n")
    left, right = [BANNER, PROMPT+command, WAITING, ""], [BANNER, PROMPT]
    g.lines = left
    g.verify("first")
    g.key("ctrl", "ret")
    g.verify_pair("second", 1, left, right)
    # Two independent invocations can share a seal. Stop only the second.
    g.type(command+"\n")
    right[:] = left
    g.verify_pair("both", 1, left, right)
    g.key("ctrl", "c")
    right[-1:] = [STOPPED, PROMPT]
    g.verify_pair("cancel-second", 1, left, right)
    g.key("alt", "tab")
    g.verify_pair("switch", 0, left, right)
    g.key("ctrl", "w")
    g.centered("detached", right, True)
    g.submit("still-running", "ps", "ID  State    Program", "1   blocked  "+name)
    g.submit("refuse-shutdown", "shutdown", POWER_CHECK, BUSY)


def release(g):
    g.submit("stop-old", "stop 1", STOPPED)
    g.submit("gone", "ps", NO_JOBS)
    g.submit("release", "apps --prune", FREED)
    g.submit("again", "apps --prune", KEPT)


def cancel_load(folder, disk):
    # Delay reads only during the first launch. An unrelated terminal
    # can observe the pending job and must still be able to type.
    before = sha256(disk.read_bytes()).digest()
    with guest(folder, "running-prepare", A) as (g, vm):
        def reads(rate):
            g.execute("block_set_io_throttle", device="data0", bps=0, bps_rd=0, bps_wr=0,
                      iops=0, iops_rd=rate, iops_wr=0)
        reads(1)
        g.type("greet\n")
        left, right = [BANNER, PROMPT+"greet", ""], [BANNER, PROMPT]
        g.lines = left
        g.verify("loading")
        g.key("ctrl", "ret")
        g.verify_pair("other", 1, left, right)
        g.type("ps\n")
        right[-1] += "ps"
        right += ["ID  State    Program", "1   preparing  greet", PROMPT]
        g.verify_pair("preparing", 1, left, right)
        g.key("alt", "tab")
        g.verify_pair("return", 0, left, right)
        g.key("ctrl", "c")
        left[-1:] = ["Command cancelled before launch.", PROMPT]
        g.verify_pair("cancelled", 0, left, right)
        reads(0)
        g.key("ctrl", "w")
        g.centered("survivor", right, True)
        g.submit("empty", "ps", NO_JOBS)
        g.submit("collect", "apps --prune", KEPT)
        g.submit("retry", "greet", HELLO)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    assert sha256(disk.read_bytes()).digest() == before
    print("PASS cancelled during preparation, sibling status, same-boot cleanup and retry")


def reboot(g):
    starts = g.stages.count(0xb0)
    g.type("reboot\n")
    g.lines = [BANNER, PROMPT]
    # Use the boot check through firmware mode changes and wait for this
    # boot's first input read. Preserve both initial and return captures.
    g.name += "-restarted"
    g.verify("boot", timeout=25)
    assert g.stages.count(0xb0) == starts+1


def updates(folder, disk, first, builds):
    original, two, three, spare = builds
    images = {name: symbols(folder, name) for name in ("kernel", "filesystem")}
    with machine(folder, "running-updates", profile(A), debug=True) as (g, vm):
        def read(address, size):
            return memory(g, folder, address, size)

        pause_application(g, "greet")
        sibling(read, images["kernel"])
        g.submit("stage", "stage @home/spare", *sealed(spare))
        update_app(g, "two", "install @home/two", original, two, 1, UPDATED)
        g.submit("launch-two", "two", HELLO)
        v = verify_seals(disk, original, two, spare)
        second = registration(v, 2, "two", two, original)
        assert (second.oid, second.installation, second.rollback) == (first.oid, first.installation, first.active)
        update_app(g, "three", "install @home/three", two, three, 2, UPDATED)
        g.submit("launch-three", "three", HELLO)
        # The first build now has no registration reference. The only program
        # using it has no window, and the provider is about to be replaced.
        v = verify_seals(disk, *builds)
        third = registration(v, 3, "three", three, two)
        assert (third.oid, third.installation, third.rollback) == (first.oid, first.installation, second.active)
        assert len({first.token, second.token, third.token}) == 3
        record = v._read(third.oid)
        prior = generation(read, images["kernel"])
        command = "read @"+NOTE
        exit_on_reply(folder, images, "filesystem", lambda: g.type(command+"\n"), label="persistent")
        g.lines[-1] += command
        g.lines = (g.lines + ["Directory or provider unavailable.", "Use collections, then cd @name.", PROMPT])[-8:]
        g.verify("lost")
        g.submit("reopened", command, "base")
        current = generation(read, images["kernel"])
        assert current > prior
        print("Persistent provider replaced", prior, "->", current, flush=True)
        g.submit("prune-spare", "apps --prune", FREED)
        g.submit("keep", "apps --prune", KEPT)
        g.submit("write", "write @projects/peer kept", "saved revision 1 (durable)")
        g.submit("refuse-reboot", "reboot", POWER_CHECK, BUSY)
        sibling(read, images["kernel"])
        v = verify_seals(disk, original, two, three)
        assert v._read(third.oid) == record and v.seals[first.digest.hex()] == first.active
        assert v.read("projects/peer") == b"kept"
        release(g)
        sibling(read, images["kernel"], stopped=True)
        v = verify_seals(disk, two, three)
        assert v._read(third.oid) == record
        # Approve the exact previous package as an ordinary replacement.
        update_app(g, "rollback", "install @home/two", three, two, 3, UPDATED)
        g.submit("rollback-apps", "apps", *inventory(two, 4, "two"))
        g.submit("rollback-launch", "two", HELLO)
        g.submit("superseded", "three", UNKNOWN_COMMAND)
        reboot(g)
        g.submit("persistent", "two", HELLO)
        g.submit("saved", "read @projects/peer", "kept")
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    restored = registration(verify_seals(disk, two, three), 4, "two", two, three)
    assert (restored.oid, restored.installation, restored.active, restored.rollback) == (
        first.oid, first.installation, second.active, third.active)
    assert restored.token not in (first.token, second.token, third.token)
    print("PASS detached build across duplicate exit, two updates, provider loss, pruning and rollback")


def removal(folder, disk, two):
    with guest(folder, "running-removal", A) as (g, vm):
        pause_application(g, "two")
        g.submit("remove", "apps --remove two", REMOVED)
        g.submit("unavailable", "two", UNKNOWN_COMMAND)
        g.submit("empty", "apps", EMPTY_APPS)
        g.submit("live", "ps", "ID  State    Program", "1   blocked  two")
        g.submit("protected", "apps --prune", KEPT)
        assert not verify_seals(disk, two).read_registrations()
        release(g)
        assert not verify_seals(disk).read_registrations()
        g.submit("working", "read @projects/peer", "kept")
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    assert not verify_seals(disk).read_registrations()
    print("PASS removal retires only the unused rollback, live build retained until last exit")


def fault(folder, disk, probe):
    events = []
    with guest(folder, "running-crash", A, events) as (g, vm):
        g.submit("removed", "two", UNKNOWN_COMMAND)
        g.submit("install-probe", "install @home/probe", CHECKING, INSTALLED)
        g.edit("edit", "edit @"+NOTE, "base")
        g.type("new ")
        left, right = g.lines, [BANNER, PROMPT]
        left[-6:] = editor_rows("new base", column=4)
        g.verify("unsaved")
        g.key("ctrl", "ret")
        g.verify_pair("second", 1, left, right)

        def run(step, command, *response):
            g.type(command+"\n")
            right[-1] += command
            right[:] = (right + [*response, PROMPT])[-8:]
            g.verify_pair(step, 1, left, right)

        run("normal", 'probe "two words" "" last', "checked one")
        run("fault", "probe crash", "running one", "Command faulted. Check for changes.")
        # The editor is still running. Only the faulted command may disappear.
        run("collected", "ps", "ID  State    Program", "3   blocked  files")
        registration(verify_seals(disk, probe), 1, "probe", probe)
        run("remove-probe", "apps --remove probe", REMOVED)
        assert not verify_seals(disk).read_registrations()
        g.key("ctrl", "w")
        g.centered("survived", left, True)
        g.save("published", "saved revision 2 (durable)")
        g.submit("finished", "ps", NO_JOBS)
        reboot(g)
        g.submit("still-removed", "probe", UNKNOWN_COMMAND)
        g.submit("read", "read @"+NOTE, "new base")
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    power = [(e["event"], e["data"]["reason"]) for e in events if e["event"] in ("RESET", "SHUTDOWN")]
    assert ("RESET", "guest-reset") in power and power[-1] == ("SHUTDOWN", "guest-shutdown"), power


def main():
    if not __debug__:
        raise SystemExit("Run with assertions enabled")
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp).resolve()
        before, original, boot = install(folder, name="running-install")
        disk = folder/"volume-0.img"
        first = registration(verify_seals(disk, original), 1, "greet", original)
        # New command names make launches of each package distinguishable.
        # All three carry the same app ID and ordinary output-only executable.
        two, three = variant(original, "two"), variant(original, "three")
        spare = variant(original, "spare", new_product=True)
        probe = probe_builds(folder, names=("one",))["one"]
        imports = {"home/two": two, "home/three": three, "home/spare": spare, "home/probe": probe}
        v = Volume(disk)
        for path, data in imports.items():
            v = append(v, path, data)
        assert v.read_registrations() == before["registrations"]
        builds = original, two, three, spare
        cancel_load(folder, disk)
        updates(folder, disk, first, builds)
        removal(folder, disk, two)
        fault(folder, disk, probe)
        v = verify_seals(disk)
        assert not v.read_registrations() and v.identity == before["volume"]
        assert v.paths[NOTE] == before["object"] and v.read(NOTE) == b"new base"
        assert v.read("projects/peer") == b"kept" and v.read("downloads/greet.pkg") == original
        assert all(v.read(path) == data for path, data in imports.items())
        assert sha256((folder/"boot.img").read_bytes()).digest() == boot
        print("PASS ordinary exit and application fault release the last build, sibling edit survives reboot")


if __name__ == "__main__":
    main()
