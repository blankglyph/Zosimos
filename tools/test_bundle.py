"""Host-only checks for the boot archive, its application index and the size limit."""
from contextlib import chdir
from pathlib import Path
import struct
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
import zlib

import bundle

LIMIT = 4 * 1024 * 1024
RECORD = 10240  # Tar pads the whole archive to this, so no real one ends at the limit.
LARGEST = LIMIT // RECORD * RECORD


def members(archive):
    """Read the flat regular files written by pack, independently of tarfile."""
    found, at = {}, 0
    while at + 512 <= len(archive) and archive[at]:
        header = archive[at:at+512]
        name = header[:100].partition(b"\0")[0].decode("ascii")
        if header[156:157] != b"0" or header[257:263] != b"ustar\0" or header[345]:
            raise ValueError(f"unsupported header: {name}")
        if name in found:
            raise ValueError(f"ambiguous key: {name}")
        size, start = int(header[124:135], 8), at + 512
        if size > len(archive) - start:
            raise ValueError(f"truncated member: {name}")
        found[name] = archive[start:start+size]
        at = start + (size + 511) // 512 * 512
    if len(archive) - at < 1024 or any(archive[at:]):
        raise ValueError("missing end of archive")
    return found


def records(index):
    """Read the version 2 fields needed to check the builder’s output."""
    if index[:1] != b"\x02":
        raise ValueError("unknown index version")
    found, at, previous = {}, 1, b""

    def take():
        nonlocal at
        if at >= len(index):
            raise ValueError("missing field length")
        end = at + 1 + index[at]
        if end > len(index):
            raise ValueError("truncated index")
        value, at = index[at+1:end], end
        return value

    while at < len(index):
        action = index[at]
        at += 1
        selector, key, label = take(), take(), take()
        if action > 1 or selector <= previous or not key.startswith(b"app.") or not 1 <= len(label) <= 32:
            raise ValueError(f"invalid index record: {selector!r}")
        found[selector.decode()] = (key.decode(), label.decode(), action)
        previous = selector
    return found


class Bundle(unittest.TestCase):
    def test_offline_closure(self):
        programs = {role: role for role in bundle.PAIRED_SET}
        bundle.check_set(programs, bundle.PAIRED_SET)
        for role in programs:
            missing = programs.copy()
            del missing[role]
            with self.assertRaisesRegex(ValueError, "missing offline dependency"):
                bundle.check_set(missing, bundle.PAIRED_SET)
        with self.assertRaisesRegex(ValueError, "missing offline dependency"):
            bundle.check_set(programs, dict(bundle.PAIRED_SET, keyboard=("firmware",)))
        with self.assertRaisesRegex(ValueError, "cycle"):
            bundle.check_set(programs, dict(bundle.PAIRED_SET, hwcoord=("filesystem",)))
        with self.assertRaisesRegex(ValueError, "incompatible offline build"):
            bundle.check_set(dict(programs, keyboard="echo"), bundle.PAIRED_SET)

    def setUp(self):
        # The builder also looks for user/ and build/ in the current directory.
        self.folder = Path(self.enterContext(TemporaryDirectory()))
        self.enterContext(chdir(self.folder))
        self.binaries = self.folder / "binaries"
        self.binaries.mkdir()
        self.image = self.folder / "test.img"
        self.mtools = self.enterContext(patch.object(bundle.subprocess, "run"))

    def elf(self, name, size=700):
        data = (b"\x7fELF" + name.encode()).ljust(size, b"\0")
        (self.binaries / f"{name}.elf").write_bytes(data)
        return data

    def make(self, programs):
        """Return the files that make_image hands to mtools."""
        self.mtools.reset_mock()
        bundle.make_image(self.image, programs, binaries=self.binaries)
        inputs = [(call.args[0][-1], call.kwargs["input"]) for call in self.mtools.call_args_list]
        return {name: data for name, data in inputs if data is not None}

    def refuse(self, programs):
        """Require a refusal before mtools runs or the destination changes."""
        self.mtools.reset_mock()
        for before in (None, b"earlier image"):
            self.image.unlink(missing_ok=True)
            if before is not None:
                self.image.write_bytes(before)
            with self.assertRaisesRegex(ValueError, "boot bundle exceeds 4 MiB"):
                bundle.make_image(self.image, programs, binaries=self.binaries)
            self.mtools.assert_not_called()
            if before is None:
                self.assertFalse(self.image.exists())
            else:
                self.assertEqual(self.image.stat().st_size, len(before))
                self.assertEqual(self.image.read_bytes(), before)

    def test_aliases_share_one_payload_and_keep_their_labels(self):
        tool, other = self.elf("tool"), self.elf("other")
        actions = self.folder / "user/tool/actions"
        actions.parent.mkdir(parents=True)
        actions.write_text("read-document-v1\n")
        archive = bundle.pack({"first": "tool", "middle": "other", "second": "tool"},
                              {"second": "Second name"}, binaries=self.binaries)
        files = members(archive)
        index = records(files["apps"])
        self.assertEqual(list(index), ["first", "middle", "second"])
        shared, separate = index["first"][0], index["middle"][0]
        self.assertEqual(index, {"first": (shared, "first", 1), "middle": (separate, "middle", 0),
                                 "second": (shared, "Second name", 1)})
        self.assertEqual(files, {shared: tool, separate: other, "apps": files["apps"]})
        self.assertEqual((archive.count(tool), archive.count(other)), (1, 1))

    def test_boot_role_stays_out_of_the_index_when_apps_use_its_binary(self):
        # The scheduler image in tools/test.py runs one program as shell and worker.
        self.assertIn("shell", bundle.BOOT_ROLES)
        program = self.elf("exercise")
        archive = bundle.pack({"shell": "exercise", "worker": "exercise", "helper": "exercise"},
                              {"shell": "hidden"}, binaries=self.binaries)
        files = members(archive)
        index = records(files["apps"])
        shared = index["worker"][0]
        self.assertEqual(index, {"helper": (shared, "helper", 0), "worker": (shared, "worker", 0)})
        self.assertEqual(files, {"shell": program, shared: program, "apps": files["apps"]})
        self.assertEqual(archive.count(program), 2)

    def test_boot_binary_cannot_be_published_as_an_app(self):
        self.assertIn("shell", bundle.BOOT_ROLES)
        self.elf("shell")
        for programs in ({"tool": "shell"}, {"shell": "shell", "tool": "shell"}):
            with self.subTest(programs=programs), \
                    self.assertRaisesRegex(ValueError, "cannot publish a boot service as an app"):
                bundle.pack(programs, binaries=self.binaries)

    def test_image_adds_workspace_only_for_filesystem(self):
        payloads = {name: self.elf(name) for name in ("filesystem", "workspace", "tool")}
        cases = [
            ({"filesystem": "filesystem"}, "workspace"),
            ({"filesystem": "filesystem", "workspace": "tool"}, "tool"),
            ({"tool": "tool"}, None),
        ]
        for programs, expected in cases:
            with self.subTest(programs=programs):
                given = dict(programs)
                written = self.make(programs)
                self.assertEqual(programs, given)
                self.assertEqual(written["::/BOOT.CRC"], struct.pack("<I", zlib.crc32(written["::/BOOT.TAR"])))
                files = members(written["::/BOOT.TAR"])
                index = records(files["apps"])
                self.assertEqual("filesystem" in files, "filesystem" in programs)
                self.assertNotIn("filesystem", index)
                self.assertEqual("workspace" in index, expected is not None)
                if expected:
                    self.assertEqual(files[index["workspace"][0]], payloads[expected])

    def test_largest_archive_fits_and_one_more_byte_is_refused(self):
        # Three headers, one index block and two closing blocks surround the
        # programs. Only the added workspace takes this set to the limit.
        workspace = len(self.elf("workspace", 16 * 1024))
        filesystem = LARGEST - 6 * 512 - workspace
        programs = {"filesystem": "filesystem"}
        payload = self.elf("filesystem", filesystem)
        archive = self.make(programs)["::/BOOT.TAR"]
        self.assertEqual(len(archive), LARGEST)
        self.assertEqual(members(archive)["filesystem"], payload)
        self.elf("filesystem", filesystem + 1)
        alone = bundle.pack(programs, binaries=self.binaries)
        complete = bundle.pack(dict(programs, workspace="workspace"), binaries=self.binaries)
        self.assertLess(len(alone), LIMIT)
        self.assertEqual(len(complete), LARGEST + RECORD)
        self.assertGreater(len(complete), LIMIT)
        self.refuse(programs)

    def test_limit_itself_is_accepted(self):
        # Only the length is synthetic. The comparison under test is real.
        with patch.object(bundle, "pack", return_value=bytes(LIMIT)):
            self.assertEqual(len(self.make({})["::/BOOT.TAR"]), LIMIT)
        with patch.object(bundle, "pack", return_value=bytes(LIMIT + 1)):
            self.refuse({})


if __name__ == "__main__":
    unittest.main()
