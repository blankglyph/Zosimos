"""One paired installation across a newer package writer and a preserving reader."""
import argparse
from contextlib import contextmanager
from hashlib import sha256
import json
from pathlib import Path
import struct
import tempfile
import zipfile

from bundle import BUILD
from fixture_io import copy_image
from mvp import ARCHIVE
from mvp_vm import FUNCTIONAL, select_profile
from provision import settle
import test_registration_abi
from test_registration_controls import check_controls, check_ownership
from test_registration_intake import check_intake
from storage import exclusive, prepare, GRID_APPS
from test_application import (CHECKING, FAILED, INSTALLED, RECOVERED, UPDATED,
                              inventory, review_lines, sealed, update_app, variant)
from test_grid import publication_medium
from test_hardware_move import A
from test_mvp import extract_kit, report_kit
from test_running_builds import NO_JOBS, STOPPED, pause_application
from test_system import guest
from volume import REGISTRATION, Volume, append

HELLO = "Hello from a local application!"
NEEDS = "App needs a newer Zosimos."
MANAGE = "Use a newer Zosimos to manage apps."
QUALIFIED = 0x40000001
DISK = "volume-0.img"
NOTE = "projects/proof"


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def snapshot(folder, kind, root=None):
    disk = folder/DISK
    v = Volume(disk)
    v.verify()
    records = {r.command: r for r in v.read_registrations().values()}
    assert set(records) == {b"greet", b"other"}
    payloads = {r.oid: v._read(r.oid) for r in records.values()}
    seals = {oid: v._read(oid) for oid in v.seals.values()}
    print(kind, "disk", digest(disk), "volume", v.identity, "generation", v.generation,
          "proof", v.read(NOTE), "record hashes", {k: sha256(d).hexdigest() for k, d in payloads.items()},
          "seals", v.seals, flush=True)
    for r in records.values():
        print("Registration", r.command, r.oid, r.installation.hex(), r.revision, r.token,
              hex(REGISTRATION.unpack(payloads[r.oid])[17]), r.active, r.digest.hex(),
              r.rollback, r.previous.hex(), flush=True)
    if root:
        # For the separately built historical reader. It gets its own copy.
        target = root/kind
        target.mkdir()
        copy_image(disk, target/DISK)
        (target/"mounts.json").write_bytes((folder/"mounts.json").read_bytes())
        assert digest(target/DISK) == digest(disk) and not disk.samefile(target/DISK)
    return v, records, payloads, seals


@contextmanager
def visit(folder, name, *, interrupt=False, data=DISK):
    boot = digest(folder/"boot.img")
    print("Boot", name, boot, flush=True)
    events = []
    with guest(folder, "versions-"+name, A, events, data=data) as (g, vm):
        yield g
        if interrupt:
            vm.kill()
            assert vm.wait(timeout=15) != 0
        else:
            g.type("shutdown\n")
            assert vm.wait(timeout=15) == 0
    power = [(e["event"], e["data"]["reason"]) for e in events if e["event"] in ("SHUTDOWN", "RESET")]
    assert power == ([] if interrupt else [("SHUTDOWN", "guest-shutdown")]), power
    assert digest(folder/"boot.img") == boot


def compare(folder, root):
    with zipfile.ZipFile(ARCHIVE) as kit:
        plain = extract_kit(kit, folder)
    with exclusive(folder):
        state = settle(folder, json.loads((folder/"mounts.json").read_text()))
    report_kit(folder)
    disk = folder/DISK
    boot = folder/"boot.img"
    original = digest(boot)
    mounts = (folder/"mounts.json").read_bytes()
    # Keep the full ELF, selector and application identity unchanged at the
    # second upgrade. The one execution qualifier changes the package digest.
    first = variant(plain, "early")
    future = plain[:12]+struct.pack("<I", QUALIFIED)+plain[16:]
    other = variant(plain, "other", new_product=True)
    rival = plain[:16] + bytes([plain[16] ^ 2]) + plain[17:]
    assert rival[16:32] not in (plain[16:32], other[16:32])
    assert first[16:32] == future[16:32] != other[16:32]
    v = Volume(disk)
    for name, data in (("early", first), ("next", future), ("other", other), ("rival", rival)):
        v = append(v, "home/"+name, data)
    identity = v.identity
    documents = {name: (oid, v.read(name)) for name, oid in v.paths.items() if not v.entries[oid][2]}

    def unchanged(volume):
        assert volume.identity == identity
        for path, (oid, data) in documents.items():
            assert volume.paths[path] == oid and volume.read(path) == data, path

    assert state["disks"][0]["id"] == identity
    # Both images use the same drive binding. The writer differs only in
    # which request it can check, publish and launch with os.output.
    writer = folder/"writer.img"
    prepare(folder, state, writer, GRID_APPS, binaries=BUILD/"registration-writer")
    normal = folder/"normal.img"
    boot.rename(normal)
    writer.rename(boot)
    with visit(folder, "setup") as g:
        g.submit("peer", "install other", CHECKING, INSTALLED)
        g.submit("original", "install early", CHECKING, INSTALLED)
        g.submit("before", "early", HELLO)
        update_app(g, "update", "install @downloads/greet.pkg", first, plain, 1, UPDATED)
        g.submit("active", "greet", HELLO)
        g.submit("document", "write @projects/proof original", "saved revision 1 (durable)")
    base, before, ordinary, originals = snapshot(folder, "supported", root)
    unchanged(base)
    reg = before[b"greet"]
    assert base.identity == identity and reg.revision == 2
    assert reg.digest == sha256(plain).digest() and reg.previous == sha256(first).digest()
    assert before[b"other"].digest == sha256(other).digest()
    print("PASS approved ordinary update and independent command on one registered volume", flush=True)
    check_intake(folder, visit, normal, plain, reg, root)
    test_registration_abi.exercise(folder, visit, normal, plain, reg)
    check_ownership(folder, visit, "ordinary", normal)

    previous = digest(disk)
    with visit(folder, "interrupted", interrupt=True) as g:
        g.type("install next\n")
        g.lines = review_lines(plain, future, 2)
        g.verify("approval")
    assert digest(disk) == previous
    # Seal first so that the failed write targets publication of the
    # registration itself. Compare both sides of that boundary on reboot.
    with visit(folder, "stage") as g:
        g.submit("stage", "stage next", *sealed(future))
    staged, _, body, stored = snapshot(folder, "staged")
    assert body == ordinary and stored == {**originals, staged.seals[sha256(future).hexdigest()]: future}
    fault = publication_medium(folder, staged, after_root=False)
    with visit(folder, "not-applied", data=fault) as g:
        update_app(g, "refused", "install next", plain, future, 2,
                   "Install not applied. Check apps.", FAILED)
        g.submit("peer", "other", HELLO)
        g.submit("read", "read @projects/proof", "original")
    recovered, same, body, held = snapshot(folder, "not-applied")
    assert recovered.identity == identity and recovered.generation == staged.generation
    assert same == before and body == ordinary and held == stored and recovered.read(NOTE) == b"original"
    unchanged(recovered)
    fault = publication_medium(folder, recovered, after_root=True)
    with visit(folder, "commit", data=fault) as g:
        g.submit("old", "greet", HELLO)
        update_app(g, "qualified", "install next", plain, future, 2, RECOVERED, UPDATED)
        g.submit("new", "greet", HELLO)
        g.submit("keep", "other", HELLO)
    mixed, current, raw, seals = snapshot(folder, "unfamiliar", root)
    unchanged(mixed)
    now = current[b"greet"]
    assert mixed.generation == recovered.generation + 1
    assert current[b"other"] == before[b"other"] and mixed.identity == identity
    assert (now.oid, now.installation, now.revision, now.rollback, now.previous) == (
        reg.oid, reg.installation, 3, reg.active, reg.digest)
    assert now.digest == sha256(future).digest() and REGISTRATION.unpack(raw[now.oid])[17] == QUALIFIED
    assert seals == {now.active: future, now.rollback: plain, reg.rollback: first, before[b"other"].active: other}
    assert mixed.read(NOTE) == b"original"
    print("PASS interrupted approval, failed publication and confirmed update after storage recovery", flush=True)

    boot.rename(writer)
    normal.rename(boot)
    assert digest(boot) == original
    check_controls(folder, visit)
    check_ownership(folder, visit, "mixed", writer, boot)
    with visit(folder, "preserve") as g:
        pause_application(g, "other")
        g.submit("denied", "greet", NEEDS)
        g.submit("restore-denied", "apps --restore greet", "app needs newer software", MANAGE)
        g.submit("peer", "other", HELLO)
        lines = list(inventory(future, 3))
        lines[1] = "Revision 3  Needs newer Zosimos  Rollback"
        g.submit("inventory", "apps", *inventory(other, 1, "other"), *lines)
        g.submit("edit", "write @projects/proof edited", "saved revision 2 (durable)")
        g.submit("prune", "apps --prune", "app needs newer software", MANAGE)
        g.submit("remove", "apps --remove greet", MANAGE, FAILED)
        g.submit("rival", "install rival", CHECKING, MANAGE, FAILED)
        g.submit("replace", "install @downloads/greet.pkg", CHECKING, MANAGE, FAILED)
        g.submit("again", "greet", NEEDS)
        g.submit("still", "other", HELLO)
        g.submit("read", "read @projects/proof", "edited")
        g.submit("still-held", "ps", "ID  State    Program", "1   blocked  other")
        g.submit("stop-peer", "stop 1", STOPPED)
        g.submit("retired", "ps", NO_JOBS)
    edited, same, intact, held = snapshot(folder, "edited")
    unchanged(edited)
    assert edited.generation == mixed.generation + 1
    assert same == current and intact == raw and held == seals
    assert edited.paths == mixed.paths and edited.read(NOTE) == b"edited"
    assert edited.entries[edited.paths[NOTE]][7] == 2
    print("PASS older reader kept the selector and every private byte, refused maintenance, saved a document and launched the peer", flush=True)

    boot.rename(normal)
    writer.rename(boot)
    with visit(folder, "newer") as g:
        g.submit("read", "read @projects/proof", "edited")
        g.submit("new", "greet", HELLO)
        g.submit("other", "other", HELLO)
        g.submit("prune", "apps --prune", "Unused builds removed 1")
    v, _, after, kept = snapshot(folder, "pruned")
    del held[reg.rollback]
    assert v.identity == identity and after == raw and kept == held
    with visit(folder, "rollback") as g:
        update_app(g, "rollback", "install @downloads/greet.pkg", future, plain, 3, UPDATED)
        g.submit("prior", "greet", HELLO)
    boot.rename(writer)
    normal.rename(boot)
    with visit(folder, "cold") as g:
        g.submit("read", "read @projects/proof", "edited")
        g.submit("restore-incompatible", "apps --restore greet", CHECKING, NEEDS, FAILED)
        g.submit("ordinary", "greet", HELLO)
        g.submit("other", "other", HELLO)
        g.submit("prune", "apps --prune", "Unused builds removed 0")
    final, records, bodies, retained = snapshot(folder, "rollback")
    unchanged(final)
    previous = records[b"greet"]
    assert previous.installation == reg.installation and previous.oid == reg.oid and previous.revision == 4
    assert (previous.active, previous.rollback, previous.digest, previous.previous) == (
        now.rollback, now.active, now.previous, now.digest)
    assert final.identity == identity and final.read(NOTE) == b"edited" and retained == held
    assert bodies[before[b"other"].oid] == raw[before[b"other"].oid]
    assert final.paths == edited.paths and final.entries[final.paths[NOTE]][7] == 2
    assert digest(boot) == original and (folder/"mounts.json").read_bytes() == mounts
    print("PASS newer boot, precise cleanup, rollback by approval and cold supported launch with saved data")


if __name__ == "__main__":
    assert __debug__
    parser = argparse.ArgumentParser()
    parser.add_argument("--copies", type=Path, help="new directory for the historical control")
    args = parser.parse_args()
    if args.copies:
        args.copies.mkdir()
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory() as tmp:
        compare(Path(tmp), args.copies)
