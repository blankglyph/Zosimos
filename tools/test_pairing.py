"""A launcher or offline tool may use only the exact disk file its workspace last closed.

A stand-in for QEMU writes to the disk it was given, so each case runs the real
launcher, the real offline tools and real process kills without a guest.
"""
from contextlib import redirect_stderr, redirect_stdout
import fcntl
from hashlib import sha256
from io import StringIO
import json
import os
from pathlib import Path
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

from bundle import BUILD
from fixture_io import copy_entry, copy_image, write_image
import mvp_vm
import pairing
import release
import storage
from test_migrate import STEPS
from volume import Volume

FAKE = r'''#!/usr/bin/env python3
import os, re, sys, time
from pathlib import Path
note = Path(os.environ["FAKE"])
disk = [a for a in sys.argv if "id=data0" in a]
serial = re.findall(r"serial=([^,]*)", " ".join(a for a in sys.argv if "drive=data0" in a))
record = Path("pairing.json")
note.write_text(repr((disk, serial, record.read_text() if record.exists() else "")))
if disk and "snapshot" not in disk[0]:
    fd = os.open(re.search("file=([^,]*)", disk[0])[1], os.O_RDWR)
    size = os.fstat(fd).st_size
    os.pwrite(fd, os.urandom(8), size-8)  # The last block of a new volume is unused.
end = note.with_suffix(".end")
while "hold" in os.environ.get("FAKE_MODE", "") and not end.exists():
    time.sleep(.01)
sys.exit(3 if "fail" in os.environ.get("FAKE_MODE", "") else 0)
'''
NORMAL, OTHER, CHANGED = "did not close normally", "different file", "changed after"
RESTORED, OLDER, UNCONFIRMED = "record was restored or copied", "record is from an earlier version", "nobody has confirmed it"


class Workspace(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=BUILD)
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.folder = self.base/"work"
        self.folder.mkdir()
        qemu = self.base/"qemu"
        qemu.write_text(FAKE)
        qemu.chmod(0o700)
        self.note = self.base/"note"
        self.env = {**os.environ, "QEMU": str(qemu), "OVMF": str(qemu), "FAKE": str(self.note),
                    "QEMU_FLAGS": "", "DISPLAY": "", "PYTHONPATH": "tools"}
        state = storage.create_inventory(self.folder, ["virtio"])
        state["display"] = "virtio-gpu-2d"
        pairing.pair(self.folder, state)
        storage.publish(self.folder/"mounts.json", state)
        self.serial = state["disks"][0]["serial"]
        self.kit(self.folder)

    def kit(self, folder):
        for source, name in (("mvp_vm.py", "run.py"), ("pairing.py", "pairing.py"), ("provision.py", "provision.py"), ("release.py", "release.py"), ("interactive.py", "interactive.py")):
            shutil.copyfile(Path("tools")/source, folder/name)
        (folder/"boot.img").touch()

    def disk(self, folder=None):
        return (folder or self.folder)/"volume-0.img"

    def state(self, folder=None):
        return json.loads(((folder or self.folder)/"mounts.json").read_text())

    def record(self, folder=None):
        return json.loads(((folder or self.folder)/pairing.RECORD).read_text())["images"]["volume-0.img"]

    def command(self, folder=None):
        return [sys.executable, (folder or self.folder)/"run.py", "--accel", "tcg", "--frontend", "qemu-gtk"]

    def start(self, folder=None, mode=""):
        self.note.unlink(missing_ok=True)
        done = subprocess.run(self.command(folder), env={**self.env, "FAKE_MODE": mode}, capture_output=True, text=True, timeout=20)
        self.attached = eval(self.note.read_text()) if self.note.exists() else None
        return done

    def used(self, folder=None):
        before = self.disk(folder).read_bytes()
        done = self.start(folder)
        disk, serial, during = self.attached
        self.assertEqual((done.returncode, done.stderr), (0, ""))
        self.assertEqual(serial, [self.serial])
        self.assertIn("in use", during)  # Durable before the VM could write.
        self.assertNotIn("snapshot", disk[0])
        self.assertNotEqual(self.disk(folder).read_bytes(), before)
        self.assertEqual(self.record(folder)["state"], "closed")

    def refused(self, reason, folder=None):
        """The VM still starts for temporary work, without this disk's serial."""
        folder = folder or self.folder
        kept = [(p, p.read_bytes()) for p in (self.disk(folder), folder/pairing.RECORD) if p.is_file()]
        seen = set()
        for _ in range(2):  # Running once offline must not pair it.
            done = self.start(folder)
            disk, serial, _ = self.attached
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertIn(reason, done.stderr)
            if disk:
                self.assertIn("snapshot=on", disk[0])
                self.assertNotIn(self.serial, serial)
                seen.add(*serial)
        self.assertIn(len(seen), (0, 2))
        for path, data in kept:
            self.assertEqual(path.read_bytes(), data)

    def tool(self, *args, folder=None):
        return subprocess.run([sys.executable, "tools/storage.py", "--folder", folder or self.folder, *map(str, args)],
                              env=self.env, capture_output=True, text=True, timeout=60)

    def test_ordinary_use_and_moves_need_no_question(self):
        self.used()
        self.used()
        moved = self.base/"renamed"
        self.folder.rename(moved)
        self.used(moved)
        # Away and back again, as when making room for a restore.
        self.disk(moved).rename(self.base/"aside.img")
        (self.base/"aside.img").rename(self.disk(moved))
        self.used(moved)

    def test_copies_and_replacements_stay_offline(self):
        self.used()
        copy = self.base/"copy"
        shutil.copytree(self.folder, copy, copy_function=copy_entry)  # Keeps names, sizes and times.
        self.refused(OTHER, copy)
        older = self.disk().read_bytes()
        self.used()
        for replace in ("rename", "remove"):
            aside = self.base/"original.img"
            self.disk().rename(aside)
            copy_entry(aside, self.disk())
            if replace == "rename":
                copy_entry(aside, self.base/"new.img")
                (self.base/"new.img").rename(self.disk())
            self.refused(OTHER)
            aside.rename(self.disk())  # Bringing the original back settles it.
            self.used()
        # An older copy written into the same file keeps its identity.
        when = os.stat(self.disk())
        write_image(self.disk(), older)
        self.refused(CHANGED)
        os.utime(self.disk(), ns=(when.st_atime_ns, when.st_mtime_ns-10**9))
        self.refused(CHANGED)
        with self.disk().open("ab") as f:
            f.write(bytes(4096))
        self.refused(CHANGED)

    def contents(self, folder=None):
        """Every name with its bytes, times and file. Reading changes none of these."""
        return {p.name: (p.read_bytes(), (s := p.stat()).st_ino, s.st_mtime_ns, s.st_ctime_ns)
                for p in (folder or self.folder).iterdir() if p.name != "lock"}

    def tools_refuse(self, reason, folder=None):
        """No offline command may write. Reading stays possible and says why the disk is not recognized."""
        held, target = self.contents(folder), self.state(folder)["disks"][0]["id"]
        for args in (("import", __file__, "@home/x"), ("migrate", "@home", target)):
            done = self.tool(*args, folder=folder)
            self.assertEqual((done.returncode, done.stdout), (1, ""))
            self.assertIn(reason, done.stderr)
            self.assertIn("Nothing was changed.", done.stderr)
        for args in (("status",), ("export", "@home", self.base/"out")):
            done = self.tool(*args, folder=folder)
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertIn(reason, done.stderr)
        shutil.rmtree(self.base/"out")
        self.assertEqual(self.contents(folder), held)

    def test_a_restored_backup_waits_for_a_choice(self):
        """Write an older workspace back into the files in use, after a clean end and after a crash."""
        self.used()
        subprocess.run(["cp", "-a", self.folder, self.base/"backup"], check=True)
        older = self.disk().read_bytes()
        for way, exact in (("cp -a ../backup/. .", True), ("cp -p ../backup/* .", True), ("cp -r ../backup/. .", False),
                           ("tar -C ../backup --format=posix -cf - . | tar --overwrite -xpf -", True)):
            for crash in (False, True):
                with self.subTest(way=way, crash=crash):
                    self.used()
                    if crash:
                        self.assertNotEqual(self.start(mode="fail").returncode, 0)
                    file = self.disk().stat().st_ino
                    subprocess.run(way, shell=True, cwd=self.folder, check=True)
                    self.assertEqual((self.disk().read_bytes(), self.disk().stat().st_ino), (older, file))
                    with self.disk().open("rb") as f:
                        # The old record describes the old disk exactly. That proves nothing.
                        self.assertEqual(pairing.matches(f.fileno(), self.record()), exact)
                    self.refused(RESTORED)
                    self.tools_refuse(RESTORED)
                    pairing.pair(self.folder, self.state())  # A person's explicit choice, made here by the test.
                    self.used()
                    self.used()

    def earlier(self, state="closed"):
        """What a version before this rule left for the disk as it is now."""
        with self.disk().open("rb") as f:
            facts = dict(file=pairing.file_identity(f.fileno()), **(pairing.closing(f.fileno()) if state == "closed" else dict(state=state)))
        (self.folder/pairing.RECORD).write_text(json.dumps(dict(version=1, images={"volume-0.img": facts}), indent=2))

    def test_a_record_from_an_earlier_version_is_not_trusted(self):
        for state in ("closed", "in use"):
            self.used()
            self.earlier(state)
            self.refused(OLDER)
            self.tools_refuse(OLDER)
            before = (self.folder/pairing.RECORD).read_bytes()
            for codes, reason in (([0xb0], "host-ui"), ([0xb0, 0xd3], "guest-reset")):  # Neither is a deliberate end.
                self.assertIn("was not made permanent", self.session(codes, reason))
                self.assertEqual((self.folder/pairing.RECORD).read_bytes(), before)
            self.assertIn("permanent disk", self.session([0xb0, 0xd3], "guest-shutdown"))
            self.used()

    def test_choosing_one_disk_approves_no_other(self):
        folder = self.base/"pair"
        folder.mkdir()
        state = storage.provision(folder, ["ssd", "hdd"])
        first, second = (disk["id"] for disk in state["disks"])
        storage.publish(folder/"mounts.json", state | dict(bindings=state["bindings"] | dict(home=first, archive=second)))
        subprocess.run(["cp", "-a", folder, self.base/"backup"], check=True)
        source = self.base/"note"
        source.write_text("newer")

        def reasons():
            with pairing.workspace(folder, self.state(folder)) as held:
                return [image.reason for image in held.images]

        def keep():
            with pairing.workspace(folder, self.state(folder)) as held:
                held.keep(held.images[0])

        for n, choose in enumerate((keep, lambda: pairing.pair(folder, dict(disks=state["disks"][:1])))):
            for collection in ("home", "archive"):
                self.assertEqual(self.tool("import", source, f"@{collection}/newer", folder=folder).returncode, 0)
            self.assertEqual(reasons(), [None]*2)
            subprocess.run("cp -a ../backup/. .", shell=True, cwd=folder, check=True)
            self.assertTrue(all(RESTORED in str(reason) for reason in reasons()), reasons())
            choose()
            self.assertIsNone(reasons()[0])
            self.assertIn(UNCONFIRMED, reasons()[1])
            # The chosen disk works on. That does not approve the other one either.
            self.assertEqual(self.tool("import", source, f"@home/chosen-{n}", folder=folder).returncode, 0)
            held = (folder/"volume-1.img").read_bytes()
            self.assertIn(UNCONFIRMED, self.tool("import", source, "@archive/note", folder=folder).stderr)
            self.assertIn(UNCONFIRMED, self.tool("migrate", "@archive", first, folder=folder).stderr)
            self.assertEqual((folder/"volume-1.img").read_bytes(), held)
            pairing.pair(folder, self.state(folder))
            self.assertEqual(reasons(), [None]*2)

    def test_a_backup_restored_during_a_session_is_noticed(self):
        self.used()
        subprocess.run(["cp", "-a", self.folder, self.base/"backup"], check=True)
        self.used()
        self.note.unlink()
        end = self.note.with_suffix(".end")
        with subprocess.Popen(self.command(), env={**self.env, "FAKE_MODE": "hold"}, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as launcher:
            while not self.note.exists() or not self.note.read_text():
                self.assertIsNone(launcher.poll())
                time.sleep(.01)
            subprocess.run("cp -a ../backup/. .", shell=True, cwd=self.folder, check=True)
            end.touch()
            _, said = launcher.communicate(timeout=20)
        self.assertNotEqual(launcher.returncode, 0)
        self.assertIn("Zosimos ended, but the workspace record changed during the session.", said)
        end.unlink()
        self.refused(RESTORED)

    def test_an_interrupted_record_is_the_old_or_the_new_one(self):
        """Kill a session before and after every step that makes its two records durable."""
        for late in (False, True):
            for at in range(1, 9):
                pairing.pair(self.folder, self.state())
                child = os.fork()
                if not child:
                    seen = 0

                    def step(real, *args):
                        nonlocal seen
                        seen += 1
                        if seen == at and not late:
                            os.kill(os.getpid(), signal.SIGKILL)
                        real(*args)
                        if seen == at:
                            os.kill(os.getpid(), signal.SIGKILL)

                    with patch.object(os, "fsync", lambda fd, real=os.fsync: step(real, fd)), \
                            patch.object(os, "replace", lambda a, b, real=os.replace: step(real, a, b)), pairing.workspace(self.folder, self.state()) as held:
                        held.begin()
                        os.pwrite(held.images[0].fd, os.urandom(8), 8)
                        held.finish()
                    os._exit(0)
                killed = os.waitstatus_to_exitcode(os.waitpid(child, 0)[1])
                with self.subTest(step=at, late=late), pairing.workspace(self.folder, self.state()) as held:
                    # Steps 2 and 6 replace the record. An interruption costs at most the usual question and never leaves a record that looks restored.
                    done = at+late
                    self.assertEqual(killed, -signal.SIGKILL if at < 8 else 0)
                    reason = held.images[0].reason
                    self.assertTrue(reason is None if done <= 2 or done > 6 else NORMAL in reason, reason)
                for left in self.folder.glob("tmp*"):
                    left.unlink()

    def once(self):
        """The host's part of storage use without storage keep: a save, and nothing recorded."""
        with pairing.workspace(self.folder, self.state()) as held:
            image, = held.images
            self.assertIsNotNone(image.reason)
            held.renew(image)
            os.pwrite(image.fd, os.urandom(8), 8)

    def test_work_of_one_boot_is_not_lost_to_a_restored_backup(self):
        self.used()
        record = self.folder/pairing.RECORD
        # Whatever else the record says has to survive as well.
        images = json.loads(record.read_text())["images"] | {"volume-9.img": dict(file="far away", state="in use")}
        pairing.publish(record, dict(version=pairing.VERSION, images=images, recording=["kept"]))
        subprocess.run(["cp", "-a", self.folder, self.base/"backup"], check=True)
        saved = json.loads(record.read_text())
        for _ in range(2):
            os.utime(self.disk())
            self.refused(CHANGED)
            self.once()
            now = json.loads(record.read_text())
            self.assertNotEqual(now["record"], saved["record"])
            self.assertEqual(now | dict(record=saved["record"]), saved)
            self.refused(CHANGED)  # It asks again and is not the workspace's disk yet.
        held = record.read_bytes()
        # The recorded disk itself still opens without a question, exactly as it was recorded.
        with self.disk().open("rb") as f:
            self.assertFalse(pairing.matches(f.fileno(), self.record()))
        aside = self.disk().read_bytes()
        subprocess.run("cp -a ../backup/volume-0.img .", shell=True, cwd=self.folder, check=True)
        with pairing.workspace(self.folder, self.state()) as disks:
            self.assertIsNone(disks.images[0].reason)
        self.assertEqual(record.read_bytes(), held)
        # The whole backup needs a choice, however often it is restored and used for one boot.
        write_image(self.disk(), aside)
        for way in ("cp -a ../backup/. .", "cp -p ../backup/* ."):
            subprocess.run(way, shell=True, cwd=self.folder, check=True)
            self.assertEqual(json.loads(record.read_text()), saved)
            self.refused(RESTORED)
            self.tools_refuse(RESTORED)
            restored = record.read_bytes(), record.stat().st_ino
            self.once()
            self.assertEqual(record.read_bytes(), restored[0])
            self.assertNotEqual(record.stat().st_ino, restored[1])
            self.refused(RESTORED)

    def test_the_copy_kept_before_a_wrong_restore_asks_too(self):
        """The record in doubt lay in the very file that this copy names. Work was saved since, so the copy is an older state."""
        record, copy = self.folder/pairing.RECORD, self.base/"present"
        subprocess.run(["cp", "-a", self.folder, self.base/"older"], check=True)

        def edited():
            state = json.loads(record.read_text())
            record.write_text(json.dumps(state | dict(record="another file")))

        wrong = dict(restored=lambda: subprocess.run("cp -a ../older/. .", shell=True, cwd=self.folder, check=True),
                     older=self.earlier, damaged=lambda: record.write_bytes(b"{\xff"), edited=edited)
        for name, change in wrong.items():
            for way, boots in (("cp -a ../present/. .", 1), ("cp -p ../present/* .", 2)):
                with self.subTest(name, way=way, boots=boots):
                    pairing.pair(self.folder, self.state())
                    self.used()
                    shutil.rmtree(copy, ignore_errors=True)
                    subprocess.run(["cp", "-a", self.folder, copy], check=True)
                    change()
                    doubted = record.read_bytes()
                    for _ in range(boots):
                        self.once()
                        self.assertEqual(record.read_bytes(), doubted)
                    subprocess.run(way, shell=True, cwd=self.folder, check=True)
                    self.assertEqual((record.read_bytes(), self.disk().read_bytes()),
                                     ((copy/pairing.RECORD).read_bytes(), self.disk(copy).read_bytes()))
                    self.refused(RESTORED)
                    self.tools_refuse(RESTORED)
                    with pairing.workspace(self.folder, self.state()) as held:
                        held.keep(held.images[0])
                    self.used()

    def test_a_record_that_asks_anyway_never_gains_standing(self):
        """No doubt may disappear because someone used the disk for one boot. A doubtful record moves, byte for byte the same."""
        moves = "restored", "older", "damaged"
        record = self.folder/pairing.RECORD

        def entry(**change):
            state = json.loads(record.read_text())
            state["images"]["volume-0.img"] |= change
            pairing.publish(record, state)

        def nobody():
            state = json.loads(record.read_text())
            del state["images"]["volume-0.img"]
            pairing.publish(record, state)

        cases = dict(restored=lambda: shutil.copyfile(self.base/"older.json", record), older=self.earlier, damaged=lambda: record.write_text("{"),
                     missing=record.unlink, crashed=lambda: entry(state="in use"), unconfirmed=lambda: entry(state="unconfirmed"),
                     nameless=nobody, replaced=self.replace, unsupported=lambda: None)
        for name, change in cases.items():
            with self.subTest(name):
                pairing.pair(self.folder, self.state())
                shutil.copyfile(record, self.base/"older.json")
                self.used()
                os.utime(self.disk())
                change()
                before = (record.read_bytes(), record.stat().st_ino) if record.exists() else None
                with patch.object(pairing, "file_identity", return_value=None) if name == "unsupported" else redirect_stdout(StringIO()):
                    self.once()
                    with pairing.workspace(self.folder, self.state()) as held:
                        self.assertIsNotNone(held.images[0].reason)
                after = (record.read_bytes(), record.stat().st_ino) if record.exists() else None
                if name in moves:
                    self.assertEqual(after[0], before[0])
                    self.assertNotEqual(after[1], before[1])
                else:
                    self.assertEqual(after, before)
                record.unlink(missing_ok=True)
                (self.base/"before.img").unlink(missing_ok=True)

    def test_an_interrupted_renewal_loses_no_fact(self):
        """Kill the launcher before and after every step. The disk is still protected then, so it cannot have changed."""
        self.used()
        record, closed = self.folder/pairing.RECORD, self.disk().stat()
        for late in (False, True):
            for at in range(1, 4):
                os.utime(self.disk())
                old = json.loads(record.read_text())
                child = os.fork()
                if not child:
                    seen = 0

                    def step(real, *args):
                        nonlocal seen
                        seen += 1
                        if seen == at and not late:
                            os.kill(os.getpid(), signal.SIGKILL)
                        real(*args)
                        if seen == at:
                            os.kill(os.getpid(), signal.SIGKILL)

                    with patch.object(os, "fsync", lambda fd, real=os.fsync: step(real, fd)), \
                            patch.object(os, "replace", lambda a, b, real=os.replace: step(real, a, b)), pairing.workspace(self.folder, self.state()) as held:
                        held.renew(held.images[0])
                    os._exit(0)
                self.assertEqual(os.waitstatus_to_exitcode(os.waitpid(child, 0)[1]), -signal.SIGKILL)
                with self.subTest(step=at, late=late):
                    now = json.loads(record.read_text())
                    self.assertEqual(now["record"] != old["record"], at+late > 2)
                    self.assertEqual(now["images"], old["images"])
                    with pairing.workspace(self.folder, self.state()) as held:
                        self.assertIn(CHANGED, held.images[0].reason)
                    os.utime(self.disk(), ns=(closed.st_atime_ns, closed.st_mtime_ns))
                    with pairing.workspace(self.folder, self.state()) as held:
                        self.assertIsNone(held.images[0].reason)
                for left in self.folder.glob("tmp*"):
                    left.unlink()

    def test_an_interrupted_move_of_a_doubtful_record_leaves_it_in_doubt(self):
        """Kill the launcher before and after every step. Whichever file is in place says the same and opens nothing."""
        self.used()
        record, older = self.folder/pairing.RECORD, self.base/"older.json"
        shutil.copyfile(record, older)
        self.used()
        for late in (False, True):
            for at in range(1, 4):
                shutil.copyfile(older, record)
                before = record.stat().st_ino
                child = os.fork()
                if not child:
                    seen = 0

                    def step(real, *args):
                        nonlocal seen
                        seen += 1
                        if seen == at and not late:
                            os.kill(os.getpid(), signal.SIGKILL)
                        real(*args)
                        if seen == at:
                            os.kill(os.getpid(), signal.SIGKILL)

                    with patch.object(os, "fsync", lambda fd, real=os.fsync: step(real, fd)), \
                            patch.object(os, "replace", lambda a, b, real=os.replace: step(real, a, b)), pairing.workspace(self.folder, self.state()) as held:
                        held.renew(held.images[0])
                    os._exit(0)
                self.assertEqual(os.waitstatus_to_exitcode(os.waitpid(child, 0)[1]), -signal.SIGKILL)
                with self.subTest(step=at, late=late):
                    self.assertEqual(record.read_bytes(), older.read_bytes())
                    self.assertEqual(record.stat().st_ino != before, at+late > 2)
                    with pairing.workspace(self.folder, self.state()) as held:
                        self.assertIn(RESTORED, held.images[0].reason)
                for left in self.folder.glob("tmp*"):
                    left.unlink()

    def test_a_restored_serial_workspace_moves_on_by_export(self):
        """Its launcher cannot ask about a disk. It keeps the disk offline, names the way out, and that way works."""
        folder, target, source = self.base/"serial", self.base/"new", self.base/"song"
        source.write_text("restored work")
        folder.mkdir()
        storage.provision(folder, ["virtio"])
        self.assertEqual(self.tool("import", source, "@projects/song", folder=folder).returncode, 0)
        subprocess.run(["cp", "-a", folder, self.base/"backup"], check=True)
        self.assertEqual(self.tool("import", source, "@projects/later", folder=folder).returncode, 0)
        subprocess.run("cp -a ../backup/. .", shell=True, cwd=folder, check=True)
        held = self.contents(folder)
        with patch.object(storage, "make_image"), patch.dict(os.environ, self.env), storage.exclusive(folder) as lock, redirect_stderr(StringIO()) as said:
            storage.launch(folder, self.state(folder), self.base/"boot.img", storage.APPS, [], lock)
        disk, serial, _ = eval(self.note.read_text())
        self.assertIn("snapshot=on", disk[0])
        self.assertNotIn(self.state(folder)["disks"][0]["serial"], serial)
        for text in (RESTORED, "cannot confirm a disk", " export."):
            self.assertIn(text, said.getvalue())
        self.assertEqual(self.tool("export", "@projects/song", self.base/"exported", folder=folder).returncode, 0)
        self.assertEqual(self.tool("create", folder=target).returncode, 0)
        self.assertEqual(self.tool("import", self.base/"exported", "@projects/song", folder=target).returncode, 0)
        self.assertEqual(Volume(self.disk(target)).read("projects/song"), b"restored work")
        self.assertEqual(self.contents(folder), held)

    def test_failures_leave_the_disk_in_use(self):
        done = self.start(mode="fail")
        self.assertNotEqual(done.returncode, 0)
        self.assertEqual(self.record()["state"], "in use")
        self.refused(NORMAL)

    def test_killed_launcher(self):
        for victim in ("launcher", "both"):
            with self.subTest(victim):
                pairing.pair(self.folder, self.state())  # A person's explicit choice, made here by the test.
                end = self.note.with_suffix(".end")
                end.unlink(missing_ok=True)
                self.note.unlink(missing_ok=True)
                with subprocess.Popen(self.command(), env={**self.env, "FAKE_MODE": "hold"}, stdout=subprocess.DEVNULL,
                                      stderr=subprocess.DEVNULL, start_new_session=True) as launcher:
                    while not self.note.exists() or not self.note.read_text():
                        self.assertIsNone(launcher.poll())
                        time.sleep(.01)
                    if victim == "both":
                        os.killpg(launcher.pid, signal.SIGKILL)
                    else:
                        launcher.kill()
                    self.assertEqual(launcher.wait(timeout=5), -signal.SIGKILL)
                if victim == "launcher":
                    # The VM still runs and still owns the workspace.
                    done = subprocess.run(self.command(), env=self.env, capture_output=True, text=True, timeout=20)
                    self.assertIn("already in use", done.stderr)
                    self.assertIn("already in use", self.tool("import", __file__, "@home/x").stderr)
                    end.touch()
                    self.unlocked()
                end.unlink(missing_ok=True)
                self.refused(NORMAL)

    def unlocked(self):
        with (self.folder/"lock").open("a") as lock:
            until = time.monotonic()+5
            while True:
                try:
                    return fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    self.assertLess(time.monotonic(), until)
                    time.sleep(.01)

    def test_setup_faults_change_nothing(self):
        before = self.record()
        for change in ({"QEMU": str(self.base/"none")}, {"OVMF": str(self.base/"none")}):
            with patch.dict(self.env, change):
                done = self.start()
            self.assertNotEqual(done.returncode, 0)
            self.assertIsNone(self.attached)
            self.assertEqual(self.record(), before)
        self.used()

    def test_missing_or_damaged_evidence_is_never_guessed(self):
        self.used()
        record, original = self.folder/pairing.RECORD, self.base/"original.json"
        good = record.read_text()
        self.assertIn('"version": 2', good)
        named, disk = json.loads(good), self.record()["file"]
        record.rename(original)
        # The last ones hold every fact about the disk, but the file they are in is not the one they name.
        for text, reason in ((None, "no record of this disk"), ("{", "record is unreadable"), ("[]", "record is unreadable"),
                             (good.replace('"version": 2', '"version": 3'), "record is unreadable"),
                             ('{"version": 2, "images": {}}', "no record of this disk"),
                             (good.replace("ext:", "xfs:").replace("tmpfs:", "xfs:"), OTHER), (good, RESTORED),
                             *((json.dumps(named | dict(record=bad)), RESTORED) for bad in (None, "", 1, [], disk)),
                             (json.dumps({k: v for k, v in named.items() if k != "record"}), RESTORED)):
            with self.subTest(text):
                record.unlink(missing_ok=True)
                if text is not None:
                    record.write_text(text)
                self.refused(reason)
                self.assertEqual(record.read_text() if record.exists() else None, text)
        original.replace(record)  # Only the file itself settles it, and moving it away and back changed nothing.
        self.used()
        state = self.state()
        serial = state["disks"][0].pop("serial")
        storage.publish(self.folder/"mounts.json", state)
        self.refused("never paired")  # A workspace from an older release.
        state["disks"][0]["serial"] = serial
        storage.publish(self.folder/"mounts.json", state)
        self.used()

    def region(self, folder=None):
        """The medium size, start, length and rights a source build seals for the first disk."""
        folder, sealed = folder or self.folder, []
        with patch.object(storage, "make_image", lambda *_, mounts, **__: sealed.append(mounts)), \
                pairing.workspace(folder, self.state(folder)) as held:
            storage.prepare(folder, self.state(folder), self.base/"boot.img", images=held.images)
        return struct.unpack_from("<4Q", sealed[0], 9*8)

    def test_a_candidate_never_sets_its_own_size(self):
        blocks = self.disk().stat().st_size//4096
        expected = (blocks, 0, blocks, 3)
        self.assertEqual(self.state()["disks"][0]["blocks"], blocks)
        self.assertEqual(self.region(), expected)
        for size in (blocks+1, blocks-1, blocks):
            candidate = self.base/"candidate"
            copy_entry(self.disk(), candidate)
            os.truncate(candidate, size*4096)
            os.replace(candidate, self.disk())
            self.refused(OTHER)
            self.assertEqual(self.region(), expected)
        # Without a recorded size nothing can be checked, so nothing is accepted.
        state = self.state()
        for bad in (None, 0, blocks*8, str(blocks), True):
            state["disks"][0]["blocks"] = bad
            storage.publish(self.folder/"mounts.json", state)
            self.assertEqual(self.region(), (0, 0, 0, 0))
        # A recognized disk of another size than the installation gave it is refused too.
        state["disks"][0]["blocks"] = blocks+1
        storage.publish(self.folder/"mounts.json", state)
        pairing.pair(self.folder, state)
        self.refused("not the size")
        del state["disks"][0]["blocks"]
        storage.publish(self.folder/"mounts.json", state)
        self.assertEqual(self.region(), expected)

    def test_missing_or_linked_disk(self):
        aside = self.base/"aside.img"
        self.disk().rename(aside)
        self.refused("it is missing")
        self.disk().symlink_to(aside)
        self.refused("symbolic link")
        self.disk().unlink()
        self.disk().mkdir()
        self.refused("cannot be opened")
        self.disk().rmdir()
        aside.rename(self.disk())
        self.used()

    def test_filesystem_without_lasting_identity(self):
        with patch.object(pairing, "FILESYSTEMS", {}):
            state = self.state()
            with pairing.workspace(self.folder, state) as held:
                self.assertIn("no lasting identity", held.images[0].reason)
                self.assertNotEqual(held.images[0].serial, self.serial)
                held.begin()
                held.finish()
            self.assertEqual(self.record()["state"], "closed")
            pairing.pair(self.folder, state)
        self.refused("no record of this disk")

    def test_unused_kit_disk_waits_for_its_own_identity(self):
        state = self.state()
        state["disks"][0]["template"] = sha256(self.disk().read_bytes()).hexdigest()
        storage.publish(self.folder/"mounts.json", state)
        (self.folder/pairing.RECORD).unlink()
        second = self.base/"second"
        shutil.copytree(self.folder, second, copy_function=copy_entry)  # Extracted twice from one archive.
        # Recognizing it here would let both copies write under the same identity.
        for folder in (self.folder, second):
            done = self.start(folder)
            self.assertIn("all its copies share one identity. Nothing was changed.", done.stderr)
            self.assertTrue(done.returncode and self.attached is None and not (folder/pairing.RECORD).exists())
            with pairing.workspace(folder, state) as held:
                self.assertEqual(held.images[0].reason, "this new workspace is not set up yet")
            # The version before this one accepted it, and such workspaces go on.
            pairing.pair(folder, state)
        self.used()
        self.used(second)
        # A used disk without its record is a copy like any other.
        third = self.base/"third"
        shutil.copytree(self.folder, third, copy_function=copy_entry, ignore=shutil.ignore_patterns(pairing.RECORD))
        self.refused("no record of this disk", third)
        # Two workspaces from one archive never accept each other's disk.
        copy_entry(self.disk(second), self.base/"kept.img")
        self.disk(second).unlink()
        os.link(self.disk(), self.disk(second))
        self.refused(OTHER, second)

    def test_replacement_during_the_session_is_not_recorded(self):
        state = self.state()
        with pairing.workspace(self.folder, state) as held:
            held.begin()
            self.disk().rename(self.base/"aside.img")
            copy_entry(self.base/"aside.img", self.disk())
            with self.assertRaisesRegex(ValueError, "moved or replaced"):
                held.finish()
        self.assertEqual(self.record()["state"], "in use")

    def replace(self):
        """Another file takes the place of the recorded disk."""
        self.disk().rename(self.base/"before.img")
        copy_image(self.base/"before.img", self.disk())
        return (self.folder/pairing.RECORD).read_bytes()

    def session(self, codes, reason, *, fails=False, pending=True):
        """Run the launcher's own session around a VM that ends as told. Return what it said."""
        class Asked(release.Release):
            def finish(self):
                return reason

        def launch(folder, qemu, paired, profile, binary, keep, *, watch):
            self.assertIsNotNone(watch)
            self.assertNotIn(watch, keep)
            drive, = self.drives
            self.renew(drive.image)  # As the launcher does before it unlocks a disk.
            drive.state, drive.pending = "released", pending
            os.pwrite(drive.image.fd, os.urandom(8), 8)  # a save of this session
            channel = next(a for a in profile if "id=bootstatus" in a)
            with open(channel.split("path=")[1]+".out", "wb", buffering=0) as guest:
                guest.write(bytes(codes))
            if fails:
                raise subprocess.CalledProcessError(1, "qemu")
            return True

        def release_for(drives, renew):
            self.drives, self.renew = list(drives.values()), renew
            return Asked(drives, renew)

        with patch.object(mvp_vm, "launch", launch), patch.object(mvp_vm.release, "Release", release_for), \
                patch.object(mvp_vm, "firmware", return_value="OVMF.fd"), redirect_stderr(StringIO()) as said, redirect_stdout(StringIO()):
            try:
                self.again = mvp_vm.session(self.folder, self.state(), "tcg", "qemu", True, None, None)
            except mvp_vm.Stopped:
                self.again = None
        return said.getvalue()

    def test_only_a_deliberate_end_of_the_vm_keeps_a_disk(self):
        began, ends = [0xb0, 0xb3, 0xb6, 0xcf, 0xba, 0xbd], (("guest-shutdown", 0xd3), ("guest-reset", 0xd4))
        reasons = ("guest-shutdown", "guest-reset", "guest-panic", "host-qmp-system-reset", "subsystem-reset", "host-qmp-quit",
                   "host-ui", "host-signal", "host-error", "unknown", None)
        for reason in reasons:
            for last in ([], [0xd3], [0xd4], [0xd3, 0xb0], [0xd4, 0xc4], [0xd2, 1]):
                for fails, pending in ((False, True), (True, True), (False, False)):
                    before = self.replace()
                    said = self.session(began+last, reason, fails=fails, pending=pending)
                    good = not fails and pending and len(last) == 1 and (reason, last[0]) in ends
                    with self.subTest(reason=reason, last=last, fails=fails, pending=pending):
                        if good:
                            self.assertIn("permanent disk", said)
                            with self.disk().open("rb") as f:
                                self.assertEqual(self.record(), dict(file=pairing.file_identity(f.fileno()), **pairing.closing(f.fileno())))
                        else:
                            self.assertEqual((self.folder/pairing.RECORD).read_bytes(), before)
                            self.assertEqual("was not made permanent" in said, pending)
                            self.assertNotIn("is now", said)
                        self.assertEqual(self.again, None if fails or reason != "guest-reset" or last != [0xd4] else
                                         mvp_vm.RESTARTED if good else mvp_vm.RESTARTED_PROTECTED)

    def test_a_kept_disk_is_recorded_completely_or_not_at_all(self):
        """Fail or kill the launcher at every step that makes the new record durable."""
        steps = [(os, "fsync", n) for n in range(3)]+[(os, "replace", 0), (json, "dump", 0)]
        for owner, name, at in steps:
            for kill in (False, True):
                before = self.replace()
                (self.disk().parent/"other.txt").write_text("mine")
                real, seen = getattr(owner, name), []

                def step(*args, **options):
                    seen.append(name)
                    if len(seen) == at+1:
                        if kill:
                            os.kill(os.getpid(), signal.SIGKILL)
                        raise OSError(28, "No space left on device")
                    return real(*args, **options)

                with self.subTest(step=name, at=at, kill=kill):
                    if kill:
                        child = os.fork()
                        if not child:
                            with patch.object(owner, name, step):
                                self.session([0xb0, 0xd3], "guest-shutdown")
                            os._exit(0)
                        self.assertEqual(os.waitstatus_to_exitcode(os.waitpid(child, 0)[1]), -signal.SIGKILL)
                    else:
                        with patch.object(owner, name, step):
                            said = self.session([0xb0, 0xd3], "guest-shutdown")
                        self.assertEqual(sorted(p.name for p in self.folder.iterdir()),
                                         sorted(["boot.img", "interactive.py", "mounts.json", "other.txt", "pairing.json", "pairing.py", "provision.py", "release.py", "run.py", "volume-0.img"]))
                    now = (self.folder/pairing.RECORD).read_bytes()
                    if (name, at) == ("fsync", 2):
                        # The new record is in place. Only its folder entry might not survive a power cut, and nobody claims otherwise.
                        with self.disk().open("rb") as f:
                            self.assertEqual(self.record()["file"], pairing.file_identity(f.fileno()))
                        if not kill:
                            self.assertIn("could not confirm that the record is safely stored", said)
                            self.assertNotIn("is now", said)
                    else:
                        self.assertEqual(now, before)
                        if not kill:
                            self.assertIn("was not made permanent", said)
                            self.assertIn("The earlier record is unchanged", said)
                            self.assertEqual("could not confirm the last saves" in said, (name, at) == ("fsync", 0))
                for left in self.folder.glob("tmp*"):
                    left.unlink()

    def test_keep_reports_the_replacement_step_even_if_verification_is_lost(self):
        for reason, last in (("guest-shutdown", 0xd3), ("guest-reset", 0xd4)):
            for at in (2, 3):  # Image first, then the temporary record, then its directory.
                with self.subTest(reason=reason, at=at):
                    before = self.replace()
                    sync, read, calls = os.fsync, pairing.read, []

                    def fail(fd):
                        calls.append(fd)
                        if len(calls) == at:
                            raise OSError(5, "same sync error")
                        sync(fd)

                    def verify(folder):
                        return (None, None) if len(calls) >= at else read(folder)

                    with patch.object(os, "fsync", fail), patch.object(pairing, "read", verify):
                        said = self.session([0xb0, last], reason)
                    self.assertEqual(len(calls), at)
                    self.assertIn("same sync error", said)
                    self.assertNotIn("is now", said)
                    self.assertEqual(self.again is not None, reason == "guest-reset")
                    if at == 2:
                        self.assertEqual((self.folder/pairing.RECORD).read_bytes(), before)
                        self.assertIn("The earlier record is unchanged", said)
                        self.assertNotIn("could not confirm", said)
                    else:
                        with self.disk().open("rb") as f:
                            self.assertEqual(self.record()["file"], pairing.file_identity(f.fileno()))
                        self.assertIn("could not confirm that the record is safely stored", said)
                        self.assertNotIn("unchanged", said)
                        self.assertNotIn("asks about this disk again", said)
                        if self.again:
                            self.assertIn("check", self.again)
                            self.assertNotIn("protected again", self.again)
                            self.assertNotIn("disk you kept", self.again)

    def test_unsynced_image_never_promises_durable_saves(self):
        for pending in (False, True):
            with self.subTest(pending=pending):
                before = self.replace()
                with patch.object(os, "fsync", side_effect=OSError(5, "image sync failed")) as sync:
                    said = self.session([0xb0, 0xd4], "guest-reset", pending=pending)
                sync.assert_called_once()
                self.assertEqual((self.folder/pairing.RECORD).read_bytes(), before)
                self.assertIn("could not confirm the last saves", said)
                self.assertIn("image sync failed", said)
                self.assertEqual("was not made permanent" in said, pending)
                self.assertIn("protected again", self.again)
                self.assertNotIn("Durable saves", said + self.again)

    def test_keeping_one_disk_leaves_the_others_alone(self):
        self.replace()
        record = json.loads((self.folder/pairing.RECORD).read_text())
        record["images"]["volume-1.img"] = other = dict(file="ext:0:1:2", state="in use")
        (self.folder/pairing.RECORD).write_text(json.dumps(record))
        self.assertIn("The disk recorded before was not changed.", self.session([0xb0, 0xd4], "guest-reset"))
        record = json.loads((self.folder/pairing.RECORD).read_text())
        self.assertEqual(record["images"].pop("volume-1.img"), other)
        self.assertEqual(list(record["images"]), ["volume-0.img"])
        self.used()

    def test_offline_import(self):
        source = self.base/"note.txt"
        source.write_text("imported")
        self.assertEqual(self.tool("import", source, "@home/note").returncode, 0)
        self.assertEqual(Volume(self.disk()).read("home/note"), b"imported")
        before = self.record()
        for args in ((self.base/"none", "@home/x"), (source, "@home/note"), (source, "@home/none/x"), (source, "@nowhere/x")):
            self.assertNotEqual(self.tool("import", *args).returncode, 0)
            self.assertEqual(self.record(), before)  # An ordinary mistake costs nothing.
        self.used()
        # Interrupt a real import after its first change.
        tree = self.base/"tree"
        tree.mkdir()
        for i in range(150):
            (tree/f"{i:03}").write_text("x"*100)
        size = Volume(self.disk()).generation
        with subprocess.Popen([sys.executable, "tools/storage.py", "--folder", self.folder, "import", tree, "@home/tree"],
                              env=self.env) as run:
            while True:
                self.assertIsNone(run.poll(), "the import finished before it was interrupted")
                try:
                    if Volume(self.disk()).generation > size+3:
                        break
                except ValueError:
                    pass  # Read during a publication.
            run.kill()
        self.unlocked()
        Volume(self.disk()).verify()
        self.refused(NORMAL)
        held = self.disk().read_bytes()
        done = self.tool("import", source, "@home/again")
        self.assertIn(NORMAL, done.stderr)
        self.assertIn("no upgrade command", self.tool("upgrade", self.base/"upgraded").stderr)
        self.assertFalse((self.base/"upgraded").exists())
        # Reading stays possible, with a warning.
        done = self.tool("export", "@home/note", self.base/"out")
        self.assertEqual((done.returncode, (self.base/"out").read_text()), (0, "imported"), done.stderr)
        self.assertIn(NORMAL, done.stderr)
        self.assertEqual(self.disk().read_bytes(), held)

    def test_migration(self):
        folder = self.base/"pair"
        folder.mkdir()
        state = storage.provision(folder, ["ssd", "hdd"])
        source, target = state["disks"]
        note = self.base/"file"
        note.write_text("moved")
        self.assertEqual(self.tool("import", note, "@projects/file", folder=folder).returncode, 0)

        def states():
            return [e["state"] for e in json.loads((folder/pairing.RECORD).read_text())["images"].values()]

        self.assertNotEqual(self.tool("migrate", "projects", 12345, folder=folder).returncode, 0)
        self.assertEqual(states(), ["closed"]*2)
        # Kill the real command until a new file exists. Neither disk was ever in use, so nothing has to be chosen again.
        for stop in range(1, 40):
            subprocess.run([sys.executable, "-c", STEPS, str(stop), "kill", "--folder", folder, "migrate", "projects", str(target["id"])], capture_output=True)
            if (folder/"volume-2.img").exists():
                break
        self.assertEqual(self.state(folder), state)
        with pairing.workspace(folder, state) as held:
            self.assertEqual([i.reason for i in held.images], [None]*2)
        done = self.tool("migrate", "projects", target["id"], folder=folder)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(states(), ["closed"]*2)
        self.assertEqual(self.state(folder)["bindings"]["projects"], target["id"])
        target = self.state(folder)["disks"][1]
        self.assertEqual(Volume(folder/target["name"]).read("projects/file"), b"moved")
        # One unknown disk leaves the other usable.
        os.replace(copy_entry(folder/target["name"], self.base/"t"), folder/target["name"])
        self.assertEqual(self.tool("import", note, "@documents/file", folder=folder).returncode, 0)
        self.assertIn(OTHER, self.tool("import", note, "@projects/again", folder=folder).stderr)
        self.assertEqual(states(), ["closed"]*2)


if __name__ == "__main__":
    unittest.main()
