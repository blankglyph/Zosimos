"""Offline imports on the same v1 images as the paired registration controls."""
from hashlib import sha256
from pathlib import Path
import tempfile
import unittest

from fixture_io import write_image
import pairing
import storage
from test_registration_compatibility import APP, OTHER, snapshots
import volume as fs


def commit_object(volume, oid, payload):
    """Publish a fresh, checksummed extent without modifying the old bank."""
    index = volume.index.copy()
    offset = volume.entries[oid][6] * fs.ENTRY.size
    row = list(fs.ENTRY.unpack_from(index, offset))
    assert len(payload) == row[3] <= fs.PAGE
    row[4] = next(i for i in range(fs.DATA, volume.blocks) if i not in volume.used)
    row[5] = fs.digest(payload)
    fs.ENTRY.pack_into(index, offset, *row)
    with volume.path.open("r+b", buffering=0) as disk:
        fs.write_at(disk, row[4], payload)
        fs.publish(disk, volume.identity, volume.generation+1, volume.next_id, volume.blocks, index)
    return fs.Volume(volume.path)


class RegistrationPreservation(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.original = snapshots()["supported"]

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.disk = self.folder/"volume-0.img"
        self.note = self.folder/"note"
        self.note.write_bytes(b"new work\n")

    def image(self, mask=0x40000001, **fields):
        write_image(self.disk, self.original)
        volume = fs.Volume(self.disk)
        records = volume.read_registrations()
        self.app = records[APP]
        self.peer = records[OTHER]
        # The fixture's two independent app records and all their seals
        # already exist. Change just the requested field in the valid case.
        row = list(fs.REGISTRATION.unpack(volume._read(self.app.oid)))
        row[17] = mask
        for index, field in ((7, "owner"), (8, "installation"), (9, "previous"), (18, "length"), (19, "command")):
            if field in fields:
                row[index] = fields[field]
        return commit_object(volume, self.app.oid, fs.REGISTRATION.pack(*row))

    def import_note(self, volume, refusal=None):
        state = dict(bindings=dict.fromkeys(fs.NAMES, volume.identity),
                     disks=[dict(name=self.disk.name, id=volume.identity, blocks=volume.blocks,
                                 kind="virtio", serial=pairing.new_serial())])
        with storage.exclusive(self.folder):
            pairing.pair(self.folder, state)
            pairing.publish(self.folder/"mounts.json", state)
            with pairing.workspace(self.folder, state) as disks:
                disks.require(self.disk.name)
                args = "import", (self.note, "@projects/note"), self.folder, state, disks
                if refusal is None:
                    storage.maintain(*args)
                else:
                    before = self.disk.read_bytes(), (self.folder/pairing.RECORD).read_bytes()
                    with self.assertRaisesRegex(ValueError, refusal):
                        storage.maintain(*args)
                    self.assertEqual(before, (self.disk.read_bytes(), (self.folder/pairing.RECORD).read_bytes()))

    def test_document_import_preserves_both_registrations_and_every_build(self):
        for mask in (0x40000001, 0x10002, 0x10006, 0x1000E):
            with self.subTest(mask=mask):
                self.check_import(mask)

    def check_import(self, mask):
        before = self.image(mask)
        before.verify()
        private = {oid: before._read(oid) for oid, row in before.entries.items() if not row[0] and not row[2]}
        self.assertEqual(set(before.read_registrations()), {APP, OTHER})
        self.import_note(before)
        after = fs.Volume(self.disk)
        after.verify()
        self.assertEqual((after.identity, after.generation), (before.identity, before.generation+1))
        self.assertEqual(after.read("projects/note"), self.note.read_bytes())
        self.assertEqual((after.read("home/A"), after.read("home/B")), (b"original", b"untouched"))
        self.assertEqual(after.read_registrations(), {APP: self.app, OTHER: self.peer})
        self.assertEqual(after.seals, before.seals)
        self.assertEqual({oid: after._read(oid) for oid in private}, private)
        self.assertEqual(fs.REGISTRATION.unpack(after._read(self.app.oid))[17], mask)
        self.assertEqual(sha256(after._read(self.app.active)).digest(), self.app.digest)
        self.assertEqual(sha256(after._read(self.app.rollback)).digest(), self.app.previous)

    def test_unclassified_or_ambiguous_records_block_import(self):
        for mask in (0x80000001, 0x40000000, 0x40000003, 2, 0x10003, 0x1000A, 0x20002):
            with self.subTest(mask=mask):
                self.import_note(self.image(mask), "invalid registration policy")
        for change, reason in ((dict(owner=2), "invalid registration policy"),
                               (dict(installation=bytes(16)), "invalid installation identity"),
                               (dict(previous=bytes(32)), "invalid build reference"),
                               (dict(length=5, command=b"other"), "invalid registration policy")):
            with self.subTest(change=change):
                self.import_note(self.image(**change), reason)

    def test_changed_seal_with_valid_checksum_blocks_import(self):
        for field in ("active", "rollback"):
            with self.subTest(field=field):
                volume = self.image()
                seal = getattr(self.app, field)
                changed = commit_object(volume, seal, bytes(len(volume._read(seal))))
                self.import_note(changed, "private seal mismatch")

    def test_another_products_active_build_cannot_be_our_rollback(self):
        for request in (1, 0x40000001, 0x10002, 0x10006, 0x1000E):
            with self.subTest(request=request):
                volume = self.image(request)
                volume.verify()
                row = list(fs.REGISTRATION.unpack(volume._read(self.app.oid)))
                row[6], row[9] = self.peer.active, self.peer.digest
                conflict = commit_object(volume, self.app.oid, fs.REGISTRATION.pack(*row))
                self.assertEqual(conflict.seals, volume.seals)
                self.import_note(conflict, "conflicting build ownership")


if __name__ == "__main__":
    unittest.main()
