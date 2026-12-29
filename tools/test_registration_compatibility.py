"""Read the store test's exact in-memory images. No packages are executed."""
import base64
from hashlib import sha256
from io import BytesIO
from pathlib import Path
import stat
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import volume as fs


APP = bytes([1]) + bytes(15)
OTHER = bytes([2]) + bytes(15)
FEATURE = 0x80000001  # Synthetic, never a real grant.
REFUSED = {"checksum": "damaged data", "identity": "invalid installation identity",
           "rollback": "invalid build reference"}
REFUSED.update(dict.fromkeys(("owner", "scope", "policy", "pin", "mixed"), "invalid registration policy"))


class MemoryImage:
    """Only the file operations used by the unmodified offline reader."""
    def __init__(self, data):
        self.data = data

    def lstat(self):
        return SimpleNamespace(st_mode=stat.S_IFREG, st_size=len(self.data), st_nlink=1)

    def open(self, mode, buffering=-1):
        if mode != "rb":
            raise ValueError("read only")
        return BytesIO(self.data)


def snapshots():
    with tempfile.TemporaryDirectory() as tmp:
        run = subprocess.run(["odin", "test", "shared/store", "-collection:os=shared", "-thread-count:1",
                              "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_RANDOM_SEED=7",
                              "-define:ODIN_TEST_NAMES=registration_compatibility",
                              "-define:REGISTRATION_IMAGES=true", f"-out:{Path(tmp)/'registrations'}"],
                             stdout=subprocess.PIPE, check=True)
    images = {}
    for line in run.stdout.splitlines():
        if line.startswith(b"REGISTRATION "):
            _, name, encoded = line.split()
            name = name.decode()
            fs.check(name not in images, "duplicate image")
            images[name] = base64.b64decode(encoded, validate=True)
    fs.check(images.keys() == {"supported", "edited", "pruned", "feature", "short", *REFUSED},
             f"unexpected fixture inventory {list(images)}")
    return images


class FeatureExample:
    """Test oracle only. Accept precisely one difference from a verified control.

    A production reader would need independent rules for interpreting the
    record. It cannot rely on a second, previously verified installation.
    """
    def __init__(self, image, control, *, understands):
        control.verify()
        records = control.read_registrations()
        target = records[APP].oid
        fields = list(fs.REGISTRATION.unpack(control._read(target)))
        fs.check(fields[-3] == 1, "expected output-only control")
        fields[-3] = FEATURE
        future = fs.REGISTRATION.pack(*fields)
        v = fs.Volume(MemoryImage(image))
        fs.check((v.identity, v.generation, v.next_id) ==
                 (control.identity, control.generation, control.next_id), "different installation")
        # Match the entire index, including every name, extent and reservation.
        # Only the checksum of the one changed record may differ.
        expected = control.index.copy()
        pos = control.entries[target][6] * fs.ENTRY.size
        row = list(fs.ENTRY.unpack_from(expected, pos))
        row[5] = fs.digest(future)
        fs.ENTRY.pack_into(expected, pos, *row)
        fs.check(v.index == expected, "unexpected index change")
        for oid, entry in v.entries.items():
            if not entry[2]:
                payload = future if oid == target else control._read(oid)
                fs.check(v._read(oid) == payload, "unexpected object change")
        self.volume = v
        self.reserved = {r.command: r for r in records.values()}
        self.disabled = set() if understands else {records[APP].command}

    def selectable(self, command):
        if command in self.disabled:
            return None
        return self.reserved[command].active

    def prune_plan(self, live):
        if self.disabled or live is None or not set(live).issubset(self.volume.seals.values()):
            return None
        keep = {oid for r in self.reserved.values() for oid in (r.active, r.rollback)}
        return set(self.volume.seals.values()) - keep - set(live)

    def edit(self):
        # Model just the one-block document replacement. Use real v1 bank
        # publication with an in-memory stream and no physical flush.
        v = self.volume
        oid = v.paths["home/A"]
        index = v.index.copy()
        offset = v.entries[oid][6] * fs.ENTRY.size
        row = list(fs.ENTRY.unpack_from(index, offset))
        block = next(i for i in range(fs.DATA, v.blocks) if i not in v.used)
        data = b"edited"
        row[2:6] = row[2]+1, len(data), block, fs.digest(data)
        fs.ENTRY.pack_into(index, offset, *row)
        with BytesIO(v.path.data) as out:
            out.fileno = lambda: -1
            with patch.object(fs, "os", SimpleNamespace(fsync=lambda fd: None)):
                fs.write_at(out, block, data)
                fs.publish(out, v.identity, v.generation+1, v.next_id, v.blocks, index)
            return out.getvalue()


class RegistrationCompatibility(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.images = snapshots()

    def open(self, name):
        return fs.Volume(MemoryImage(self.images[name]))

    def test_supported_update_save_and_exact_cleanup(self):
        v = self.open("supported")
        v.verify()
        records = v.read_registrations()
        self.assertEqual(set(records), {APP, OTHER})
        active = records[APP]
        self.assertEqual((active.command, active.revision), (b"greet", 3))
        self.assertEqual((active.digest, active.previous),
                         (sha256(b"active").digest(), sha256(b"rollback").digest()))
        self.assertEqual(v._read(active.active), b"active")
        self.assertEqual(v._read(active.rollback), b"rollback")
        self.assertEqual(v._read(records[OTHER].active), b"independent")
        self.assertEqual(v.read("home/A"), b"original")
        for label in ("edited", "pruned"):
            after = self.open(label)
            after.verify()
            self.assertEqual(after.read_registrations(), records)
            self.assertEqual(after.read("home/A"), b"edited")
            self.assertEqual(after.read("home/B"), b"untouched")
            removed = {sha256(b"expired").hexdigest()} if label == "pruned" else set()
            self.assertEqual(set(after.seals), set(v.seals)-removed)

    def test_current_offline_reader_refuses_unusable_inventory(self):
        generation = self.open("supported").generation
        for label, issue in {"feature": "invalid registration policy", **REFUSED}.items():
            with self.subTest(label=label):
                v = self.open(label)
                self.assertEqual(v.generation, generation)
                self.assertEqual(v.read("home/A"), b"original")
                self.assertEqual(v.read("home/B"), b"untouched")
                for read in (v.read_registrations, v.verify):
                    with self.assertRaisesRegex(ValueError, issue):
                        read()
        with self.assertRaisesRegex(ValueError, "invalid registration entry"):
            self.open("short")

    def test_model_preserves_unknown_through_edit_and_return(self):
        before = self.images["feature"]
        control = self.open("supported")
        newest = FeatureExample(before, control, understands=True)
        old = FeatureExample(before, control, understands=False)
        current = old.reserved[b"greet"]
        self.assertEqual(current, control.read_registrations()[APP])
        self.assertEqual(newest.selectable(b"greet"), current.active)
        self.assertIsNone(old.selectable(b"greet"))
        self.assertEqual(old.selectable(b"other"), control.read_registrations()[OTHER].active)
        self.assertIsNone(old.prune_plan([]))
        edited = old.edit()
        # Reopen the bytes afresh. Even after the edit, current v1 still
        # cannot use the newer app. A second reader understands the marker.
        with self.assertRaisesRegex(ValueError, "invalid registration policy"):
            fs.Volume(MemoryImage(edited)).read_registrations()
        new = FeatureExample(edited, self.open("edited"), understands=True)
        self.assertEqual(new.reserved, old.reserved)
        self.assertEqual(new.selectable(b"greet"), current.active)
        self.assertEqual(new.volume.read("home/A"), b"edited")
        self.assertEqual(new.volume.read("home/B"), b"untouched")
        for oid, entry in old.volume.entries.items():
            if not entry[0] and not entry[2]:
                self.assertEqual(new.volume._read(oid), old.volume._read(oid))
        expired = new.volume.seals[sha256(b"expired").hexdigest()]
        self.assertIsNone(new.prune_plan(None))
        self.assertIsNone(new.prune_plan([current.oid]))
        self.assertEqual(new.prune_plan([expired]), set())
        self.assertEqual(new.prune_plan([]), {expired})

    def test_model_refuses_uncertain_metadata_in_both_versions(self):
        control = self.open("supported")
        for label in (*REFUSED, "short"):
            for understands in (False, True):
                with self.subTest(label=label, understands=understands):
                    with self.assertRaises(ValueError):
                        FeatureExample(self.images[label], control, understands=understands)


if __name__ == "__main__":
    unittest.main()
