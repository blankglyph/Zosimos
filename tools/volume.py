"""Offline reader and image builder for Zosimos native volumes v1."""
from pathlib import Path
from typing import NamedTuple
from hashlib import sha256
import os
import secrets
import stat
import struct

PAGE = 4096
BANK = 20
SECOND = 2 + 2 * BANK
DATA = SECOND + 2
HALF = PAGE // 2
FRAGMENT = PAGE - 8 - HALF
LEGACY_MAGIC = b"DINOSFS1"
MAGIC = 0x315046534f4e4944
ENTRY = struct.Struct("<7QBB255s7x")
ROOT = struct.Struct(f"<{7+BANK}Q")
REGISTRATION = struct.Struct("<8s7Q16s32sBBB5s16s32sIIB255s")


class Registration(NamedTuple):
    oid: int
    installation: bytes
    revision: int
    token: int
    command: bytes
    active: int
    digest: bytes
    rollback: int
    previous: bytes
    native_abi: int


NAMES = ("home", "documents", "projects", "downloads", "archive")


def digest(data):
    h = 14695981039346656037
    for b in data:
        h = ((h ^ b) * 1099511628211) & 0xffffffffffffffff
    return h


def check(ok, reason):
    if not ok:
        raise ValueError(reason)


def parity(pages):
    value = 0
    for page in pages:
        value ^= int.from_bytes(page, "little")
    return value.to_bytes(PAGE, "little")


def write_at(f, block, payload):
    f.seek(block * PAGE)
    check(f.write(payload) == len(payload), "short write")


def publish(f, identity, generation, next_id, blocks, index, *, fresh=False):
    slot = generation % 2
    pages = [index[i:i+PAGE] for i in range(0, len(index), PAGE)]
    code = parity(pages)

    def roots(target, meta, halves):
        for i in range(2):
            block = target + i*SECOND
            record = bytearray(PAGE)
            ROOT.pack_into(record, 0, *meta, block)
            record[FRAGMENT:-8] = halves[i*HALF:(i+1)*HALF]
            struct.pack_into("<Q", record, PAGE-8, digest(record[:-8]))
            write_at(f, block, record)

    if fresh:
        roots(1-slot, (MAGIC, identity, 0, 0, blocks, 0, *([0]*BANK)), bytes(PAGE))
    write_at(f, 2+slot*BANK, index)
    os.fsync(f.fileno())
    roots(slot, (MAGIC, identity, generation, next_id, blocks, digest(index),
                 *map(digest, pages)), code)
    os.fsync(f.fileno())


def create(path, identity=None, blocks=4096):
    identity = identity or secrets.randbits(63) or 1
    check(DATA < blocks <= 16384, "invalid capacity")
    index = bytearray(PAGE * BANK)
    for i, key in enumerate(NAMES):
        ENTRY.pack_into(index, ENTRY.size*i, i+1, 0, 1, 0, 0, 0, 0, 1, len(key), key.encode())
    with path.open("xb", buffering=0) as out:
        out.truncate(blocks * PAGE)
        publish(out, identity, 1, 6, blocks, index, fresh=True)
    return identity


def read_page(f, block):
    try:
        f.seek(block*PAGE)
        page = f.read(PAGE)
        if len(page) == PAGE:
            return page
    except OSError:
        pass
    return None


def recover(f, blocks):
    # Select the commitment before touching either bank. An older bank may
    # be intact even when it no longer describes the user's saved state.
    best, identity, fragments = None, None, {}
    for slot in range(2):
        previous = None
        for i in range(2):
            block = slot+i*SECOND
            raw = read_page(f, block)
            if raw is None or digest(raw[:-8]) != int.from_bytes(raw[-8:], "little"):
                continue
            meta = ROOT.unpack_from(raw)
            if meta[-1] != block:
                continue
            magic, uid, gen, nxt, size = meta[:5]
            check(magic == MAGIC and uid and size == blocks and
                  (not gen or gen % 2 == slot), "invalid root")
            check(identity is None or uid == identity, "ambiguous volume identity")
            if previous and previous[2] == gen:
                check(previous == meta[:-1], "conflicting roots")
            previous, identity = meta[:-1], uid
            if not gen or best and gen < best[2]:
                continue
            if best is None or gen > best[2]:
                best, fragments = meta[:-1], {}
            fragments[i] = raw[FRAGMENT:-8]
        if previous is None:
            if any((read_page(f, i) or b"")[:8] == LEGACY_MAGIC for i in range(2)):
                raise ValueError("legacy volume: use tools/storage.py --folder SOURCE upgrade DESTINATION")
            raise ValueError("both roots unavailable for a slot")
    check(best is not None, "no published generation")
    _, uid, gen, nxt, _, checksum, *checks = best
    pages = [read_page(f, 2+gen%2*BANK+i) for i in range(BANK)]
    bad = [i for i, page in enumerate(pages) if page is None or digest(page) != checks[i]]
    if bad:
        check(len(bad) == 1 and len(fragments) == 2, "unrecoverable latest index")
        i = bad[0]
        pages[i] = fragments[0]+fragments[1]
        pages[i] = parity(pages)
        check(digest(pages[i]) == checks[i], "bad metadata reconstruction")
    index = bytearray().join(pages)
    check(digest(index) == checksum, "bad metadata digest")
    return uid, gen, nxt, index


def legacy_index(f, blocks):
    # Only the explicit offline copy path accepts DINOSFS1. A legacy
    # publication has no redundancy, so any ambiguous header stops the copy.
    roots = []
    for slot in range(2):
        raw = read_page(f, slot)
        check(raw is not None, "cannot read legacy root")
        if raw == bytes(PAGE):
            continue
        magic, uid, gen, nxt, size, checksum, crc = struct.unpack_from("<8s6Q", raw)
        check(magic == LEGACY_MAGIC and uid and gen and gen % 2 == slot and
              size == blocks and digest(raw[:48]) == crc, "invalid legacy root")
        roots.append((gen, uid, nxt, checksum))
    check(roots and len({r[1] for r in roots}) == 1, "unknown or ambiguous legacy volume")
    gen, uid, nxt, checksum = max(roots)
    check((len(roots) == 2 and gen == min(roots)[0]+1) or
          (gen == 1 and all(read_page(f, 2+i) == bytes(PAGE) for i in range(BANK))),
          "missing legacy generation")
    f.seek((2+gen%2*BANK)*PAGE)
    index = bytearray(f.read(PAGE*BANK))
    check(len(index) == PAGE*BANK and digest(index) == checksum, "damaged latest legacy index")
    return uid, gen, nxt, index


class Volume:
    def __init__(self, path, *, legacy=False):
        self.path = path
        self.data_start = SECOND if legacy else DATA
        st = path.lstat()
        check(stat.S_ISREG(st.st_mode) and st.st_nlink == 1 and
              SECOND*PAGE < st.st_size <= 16384*PAGE and st.st_size % PAGE == 0,
              "expected a regular data image")
        self.blocks = st.st_size // PAGE
        with path.open("rb", buffering=0) as f:
            reader = legacy_index if legacy else recover
            self.identity, self.generation, self.next_id, self.index = reader(f, self.blocks)
        check(self.blocks > self.data_start, "invalid capacity")
        self.entries = {}
        self.used = set(range(self.data_start))
        self.paths = {}
        self._records = []
        record_keys = set()
        self.seals = {}  # Never include private objects in collection traversal or export.
        for i, row in enumerate(ENTRY.iter_unpack(self.index)):
            oid, parent, rev, size, start, checksum, token, directory, n, raw = row
            if not oid:
                check(i >= 5, "missing collection")
                continue
            key = raw[:n].decode("utf-8")
            check(key not in ("", ".", "..") and "/" not in key and chr(0) not in key,
                  "invalid name")
            check(oid not in self.entries and oid < self.next_id and rev and directory <= 1,
                  "invalid object")
            if i < 5:
                check((oid, parent, key, directory) == (i+1, 0, NAMES[i], 1), "bad collection")
            elif not parent and key.startswith("reg."):
                check(not directory and len(raw[:n]) == 36 and size == REGISTRATION.size,
                      "invalid registration entry")
                check(key not in record_keys, "duplicate registration entry")
                record_keys.add(key)
                self._records.append(oid)
            elif not parent:
                check(not directory and rev == 1 and size and token == oid and len(key) == 64
                      and all(c in "0123456789abcdef" for c in key) and key not in self.seals,
                      "invalid private seal")
                self.seals[key] = oid
            if size:
                end = start + (size+PAGE-1)//PAGE
                check(not directory and self.data_start <= start < end <= self.blocks and
                      self.used.isdisjoint(range(start, end)), "bad extent")
                self.used.update(range(start, end))
            else:
                check(not start, "empty extent")
            self.entries[oid] = (parent, key, directory, start, size, checksum, i, rev, token)
        for oid, entry in self.entries.items():
            parent, key = entry[:2]
            if not parent and oid > 5:
                continue
            seen = {oid}
            while parent:
                check(parent in self.entries and self.entries[parent][2] and parent not in seen,
                      "missing parent or cycle")
                seen.add(parent)
                parent, prefix = self.entries[parent][:2]
                key = prefix + "/" + key
            check(key not in self.paths, "duplicate name")
            self.paths[key] = oid
        check(all(self.paths.get(name) == i+1 for i, name in enumerate(NAMES)), "missing root")

    def read_registrations(self):
        # Boot preparation needs the volume identity even if a record is
        # damaged. Leave body checks to verification and explicit reads.
        records = {}
        for oid in self._records:
            self._registration(oid, records)
        return records

    def _registration(self, oid, records):
        _, key, _, _, _, _, _, rev, token = self.entries[oid]
        (magic, volume, rid, revision, op, active, rollback, owner, installation, previous,
         scope, policy, pinned, reserved, app_id, build, abi, requested, n, raw) = REGISTRATION.unpack(self._read(oid))
        expected = bytearray(sha256(b"Zosimos installation v1" + struct.pack("<QQ", self.identity, oid)).digest()[:16])
        expected[6] = (expected[6] & 15) | 128
        expected[8] = (expected[8] & 63) | 128
        command = raw[:n]
        check(magic == b"NREG\x01\0\0\0" and (volume, rid, revision, op) == (self.identity, oid, rev, token)
              and installation == expected and 0 < op < self.next_id and key == "reg."+app_id.hex()
              and any(app_id) and app_id not in records, "invalid installation identity")
        check((owner, scope, policy, pinned, requested) == (1, 1, 1, 0, 1) and abi and not any(reserved)
              and n and b"\0" not in command and not any(raw[n:])
              and all(command != r.command and active != r.active for r in records.values()),
              "invalid registration policy or command")
        check(self.seals.get(build.hex()) == active and active != rollback and
              ((rev == 1 and not rollback and not any(previous)) or
               (rev > 1 and self.seals.get(previous.hex()) == rollback)), "invalid build reference")
        records[app_id] = Registration(oid, installation, rev, token, command, active,
                                       build, rollback, previous, abi)

    def read(self, key):
        return self._read(self.paths[key])

    def _read(self, oid):
        _, _, directory, start, size, checksum, *_ = self.entries[oid]
        check(not directory, "expected a document")
        with self.path.open("rb") as f:
            f.seek(start*PAGE)
            data = f.read(size)
        check(len(data) == size and (not size or digest(data) == checksum), "damaged data")
        return data

    def verify(self):
        self.read_registrations()
        for key, oid in self.seals.items():
            check(sha256(self._read(oid)).hexdigest() == key, "private seal mismatch")
        for key, oid in self.paths.items():
            if not self.entries[oid][2]:
                self.read(key)


def upgrade_copy(source, target, identity):
    """Copy a stopped legacy volume, preserving identities and all private entries."""
    old = Volume(source, legacy=True)
    check(old.identity == identity, "volume identity mismatch")
    old.verify()
    index = old.index.copy()
    # Compact even a maximum-size image without moving any source extent.
    blocks = min(16384, old.blocks+2)
    check(len(old.used)-SECOND <= blocks-DATA, "no room for protected metadata")
    first = DATA
    with target.open("xb", buffering=0) as out:
        out.truncate(blocks*PAGE)
        for oid, entry in old.entries.items():
            size, pos = entry[4], entry[6]
            if size:
                write_at(out, first, old._read(oid))
                struct.pack_into("<Q", index, pos*ENTRY.size+32, first)
                first += (size+PAGE-1)//PAGE
        publish(out, old.identity, old.generation, old.next_id, blocks, index, fresh=True)
    new = Volume(target)
    new.verify()
    check((new.identity, new.generation, new.next_id, new.index) ==
          (old.identity, old.generation, old.next_id, index), "upgrade verification failed")


def append(v, key, data=None):
    """Offline, create-only import. Publish a single entry at a time."""
    parent, name = key.rsplit("/", 1)
    raw = name.encode()
    check(key not in v.paths and name not in ("", ".", "..") and len(raw) <= 255
          and b"\x00" not in raw, "invalid or duplicate name")
    parent_id = v.paths[parent]
    check(v.entries[parent_id][2], "parent is a document")
    index = v.index.copy()
    offset = next((i for i, row in enumerate(ENTRY.iter_unpack(index)) if not row[0]), None)
    check(offset is not None, "entry table full")
    size = len(data) if data else 0
    first = 0
    if size:
        length = (size + PAGE-1)//PAGE
        run = 0
        for i in range(DATA, v.blocks):
            run = 0 if i in v.used else run + 1
            if run == length:
                first = i+1-run
                break
        check(first, "insufficient contiguous space")
    row = (v.next_id, parent_id, 1, size, first, digest(data) if data else 0,
           0, int(data is None), len(raw), raw)
    ENTRY.pack_into(index, offset*ENTRY.size, *row)
    parent_offset = v.entries[parent_id][6]*ENTRY.size + 16
    struct.pack_into("<Q", index, parent_offset, v.entries[parent_id][7]+1)
    check(v.data_start == DATA, "legacy volume is read-only")
    with v.path.open("r+b", buffering=0) as f:
        if size:
            write_at(f, first, data)
        publish(f, v.identity, v.generation+1, v.next_id+1, v.blocks, index)
    return Volume(v.path)


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["create", "check", "list"])
    parser.add_argument("path", type=Path)
    args = parser.parse_args()
    if args.command == "create":
        create(args.path)
    volume = Volume(args.path)
    volume.verify()
    print(f"volume {volume.identity} generation {volume.generation}")
    if args.command == "list":
        for key in sorted(volume.paths):
            print("@" + key)
