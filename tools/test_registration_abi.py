"""A coherent foreign ABI on a disposable copy of an ordinary paired install."""
from hashlib import sha256
from pathlib import Path
import struct
import tempfile

from fixture_io import copy_image
from test_application import CHECKING, FAILED
import volume as fs


def foreign_copy(v, record, package, required, *, coherent):
    # Publish the seal and registration together. Keep all existing
    # extents, identities, rollback claims and the old bank untouched.
    index = v.index.copy()
    assert v._read(record.active) == package
    fields = list(fs.REGISTRATION.unpack(v._read(record.oid)))
    fields[16] = required
    changes = []
    if coherent:
        payload = package[:8] + struct.pack("<I", required) + package[12:]
        fields[15] = sha256(payload).digest()
        changes.append((record.active, payload, fields[15].hex().encode()))
    changes.append((record.oid, fs.REGISTRATION.pack(*fields), None))
    used = v.used.copy()
    with v.path.open("r+b", buffering=0) as disk:
        for oid, body, name in changes:
            offset = v.entries[oid][6] * fs.ENTRY.size
            row = list(fs.ENTRY.unpack_from(index, offset))
            assert len(body) == row[3]
            pages = (len(body)+fs.PAGE-1)//fs.PAGE
            start = next(i for i in range(fs.DATA, v.blocks-pages+1)
                         if used.isdisjoint(range(i, i+pages)))
            used.update(range(start, start+pages))
            row[4:6] = start, fs.digest(body)
            if name:
                assert row[8] == len(name)
                row[9] = name
            fs.ENTRY.pack_into(index, offset, *row)
            fs.write_at(disk, start, body)
        fs.publish(disk, v.identity, v.generation+1, v.next_id, v.blocks, index)
    result = fs.Volume(v.path)
    result.verify()
    return result


def exercise(folder, visit, normal, plain, record):
    source = folder/"volume-0.img"
    original = source.read_bytes()
    for n in (21, 23):
        with tempfile.TemporaryDirectory(dir=folder) as tmp:
            case = Path(tmp)
            disk = case/source.name
            copy_image(source, disk)
            copy_image(normal, case/"boot.img")
            data = plain[:8] + struct.pack("<I", n) + plain[12:]
            v = fs.append(fs.Volume(disk), "home/foreign", data)
            with visit(case, f"intake-{n}") as g:
                g.submit("deny", "install foreign", CHECKING, f"Declares ABI {n}.",
                         "Choose a build for ABI 22.", FAILED)
                g.submit("original", "greet", "Hello from a local application!")
            before = fs.Volume(disk)
            assert before._read(record.active) == plain and before.seals == v.seals
            assert before._read(record.oid) == v._read(record.oid)
            clean = disk.read_bytes()
            for coherent in (False, True):
                if coherent:
                    with disk.open("r+b") as target:
                        assert target.write(clean) == len(clean)
                current = foreign_copy(fs.Volume(disk), record, plain, n, coherent=coherent)
                expected = {oid: current._read(oid) for oid, row in current.entries.items()
                            if not row[0] and not row[2]}
                with visit(case, f"installed-{n}-{coherent}") as g:
                    message = ((f"Needs ABI {n}.", "Choose a build for ABI 22.") if coherent else
                               ("App failed verification. Check apps.",))
                    g.submit("deny", "greet", *message)
                    g.submit("peer", "other", "Hello from a local application!")
                    g.submit("edit", "write @projects/proof safe", "saved revision 2 (durable)")
                cold = fs.Volume(disk)
                cold.verify()
                assert cold.read("projects/proof") == b"safe"
                assert cold.seals == current.seals
                assert all(cold._read(oid) == body for oid, body in expected.items())
                print("PASS ABI", n, "coherent", coherent, "cold private objects", len(expected),
                      "boot", sha256(normal.read_bytes()).hexdigest(), flush=True)
    assert source.read_bytes() == original
