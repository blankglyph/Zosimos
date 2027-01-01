"""Paired recovery of damaged and ambiguous personal installations."""
from hashlib import sha256
from pathlib import Path
import tempfile

from fixture_io import copy_image
from test_application import CHECKING, FAILED, UPDATED, update_app, variant
from test_registration_preservation import commit_object
from volume import REGISTRATION, Volume, append, write_at


def refused(case, visit, name, reason, peer):
    disk = case/"volume-0.img"
    damaged = Volume(disk)
    assert damaged.read("projects/proof") == b"original"
    try:
        damaged.verify()
    except ValueError as error:
        assert str(error) == reason, error
    else:
        raise AssertionError(f"offline verification accepted {name}")
    before = disk.read_bytes()
    with visit(case, name) as g:
        g.submit("apps", "apps", "damaged volume", "Stop writes and check the volume offline.")
        for command in ("greet", peer):
            g.submit(command, command, "App failed verification. Check apps.")
        g.submit("prune", "apps --prune", "damaged volume", "Stop writes and check the volume offline.")
        g.submit("remove", "apps --remove greet", "Damaged installation. Check storage.", FAILED)
        g.submit("restore", "apps --restore greet", "damaged volume", "Stop writes and check the volume offline.")
        g.submit("install", "install @downloads/greet.pkg", CHECKING, "Damaged installation. Check storage.", FAILED)
        g.submit("deny", "write @projects/proof changed", "access denied", "Check access or choose another path.")
        g.submit("read", "read @projects/proof", "original")
        g.submit("temporary", "write @temporary/note safe", "saved revision 1 (volatile)")
        g.submit("local", "read @temporary/note", "safe")
    assert disk.read_bytes() == before
    with visit(case, name+"-cold") as g:
        g.submit("read", "read @projects/proof", "original")
        g.submit("prune", "apps --prune", "damaged volume", "Stop writes and check the volume offline.")
    assert disk.read_bytes() == before
    print("PASS", name, "refused, temporary work available, unchanged disk after cold boot",
          sha256(before).hexdigest(), flush=True)


def check_ownership(folder, visit, label, boot, compatible=None):
    """Give both products a real rollback before varying a single checked reference."""
    source = folder/"volume-0.img"
    original = source.read_bytes()
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        base = Path(tmp)
        disk = base/source.name
        copy_image(source, disk)
        copy_image(boot, base/"boot.img")
        v = Volume(disk)
        v.verify()
        old = v.read("home/other")
        new = variant(old, "peer")
        append(v, "home/peer", new)
        with visit(base, label+"-pair") as g:
            update_app(g, "update", "install peer", old, new, 1, UPDATED)
            g.submit("launch", "peer", "Hello from a local application!")
        good = Volume(disk)
        good.verify()
        # Iteration follows the committed index order in both readers.
        first, second = good.read_registrations().values()
        assert (first.command, second.command) == (b"peer", b"greet")
        assert first.installation != second.installation
        claims = (first.active, first.rollback, second.active, second.rollback)
        assert all(claims) and len(set(claims)) == 4
        packages = {oid: good._read(oid) for oid in good.seals.values()}
        assert packages[first.active] == new and packages[first.rollback] == old
        assert new[16:32] != packages[second.active][16:32] == packages[second.rollback][16:32]
        # The same checked publication with disjoint claims must remain usable.
        good = commit_object(good, second.oid, good._read(second.oid))
        good.verify()
        clean = disk.read_bytes()
        with visit(base, label+"-healthy") as g:
            for command in ("peer", "greet"):
                g.submit(command, command, "Hello from a local application!")
        assert disk.read_bytes() == clean
        print(label, "healthy claims in order", claims, "seals", good.seals, flush=True)
        for left in ("active", "rollback"):
            for right in ("active", "rollback"):
                name = f"{label}-{left}-{right}"
                case = base/name
                case.mkdir()
                target = case/source.name
                copy_image(disk, target)
                assert not target.samefile(disk)
                ref = getattr(first, left)
                row = list(REGISTRATION.unpack(good._read(second.oid)))
                obj, digest = (5, 15) if right == "active" else (6, 9)
                row[obj], row[digest] = ref, sha256(packages[ref]).digest()
                record = REGISTRATION.pack(*row)
                changed = commit_object(Volume(target), second.oid, record)
                assert changed._read(second.oid) == record and changed.seals == good.seals
                assert all(changed._read(oid) == data for oid, data in packages.items())
                copy_image(boot, case/"boot.img")
                refused(case, visit, name, "conflicting build ownership", "peer")
                if compatible:
                    # Switch only the boot image on the exact same mixed disk.
                    copy_image(compatible, case/"reader.img")
                    (case/"reader.img").replace(case/"boot.img")
                    refused(case, visit, name+"-reader", "conflicting build ownership", "peer")
    assert source.read_bytes() == original


def duplicate_identity(v, target, peer):
    # Give the qualified record the peer's installation ID. Publish a new
    # checked bank so a checksum error cannot stand in for identity refusal.
    fields = list(REGISTRATION.unpack(v._read(target.oid)))
    assert fields[8] == target.installation != peer.installation
    fields[8] = peer.installation
    record = REGISTRATION.pack(*fields)
    latest = commit_object(v, target.oid, record)
    assert latest.generation == v.generation+1 and latest._read(target.oid) == record


def check_controls(folder, visit):
    source = folder/"volume-0.img"
    original = source.read_bytes()
    for name, reason in (("corruption", "damaged data"), ("identity", "invalid installation identity")):
        with tempfile.TemporaryDirectory(dir=folder) as tmp:
            case = Path(tmp)
            disk = case/source.name
            copy_image(folder/"boot.img", case/"boot.img")
            copy_image(source, disk)
            assert not disk.samefile(source) and disk.read_bytes() == original
            v = Volume(disk)
            v.verify()
            records = {r.command: r for r in v.read_registrations().values()}
            target, peer = records[b"greet"], records[b"other"]
            assert REGISTRATION.unpack(v._read(target.oid))[17] == 0x40000001 and target.rollback
            assert REGISTRATION.unpack(v._read(peer.oid))[17] == 1
            if name == "corruption":
                with disk.open("r+b") as f:
                    write_at(f, v.entries[target.oid][3], b"X")
            else:
                duplicate_identity(v, target, peer)
            assert disk.read_bytes() != original
            refused(case, visit, name, reason, "other")
            assert source.read_bytes() == original
