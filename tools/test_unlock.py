"""The launcher's half of using an unrecognized disk image, against a real QEMU without a guest.

Requests go straight to the launcher. QEMU keeps its CPU stopped, and its own
console stands in for writes by a VM.
"""
from hashlib import sha256
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

from bundle import BUILD
import pairing
import release

SIZE = 4 << 20
KEY = (release.pci_address(5), 0)


class Launcher(unittest.TestCase):
    """One workspace whose disk was not recognized, and a real VM that has it attached."""
    def recorded(self):
        """The workspace recorded another file, so this one is a replacement."""
        return dict(file="other", state="closed")

    def doubt(self):
        """Whatever happened to the record before the launcher read it."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=BUILD)
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name).resolve()/"volume-0.img"
        self.path.write_bytes(os.urandom(SIZE))
        self.folder, self.record = self.path.parent, self.path.parent/pairing.RECORD
        pairing.save(self.folder, {self.path.name: self.recorded(), "volume-9.img": dict(file="far away", state="in use")})
        self.doubt()
        self.held, self.file = self.record.read_bytes(), self.identity()
        disk = dict(name=self.path.name, id=1, serial="serial", blocks=SIZE//4096)
        self.work = pairing.Workspace(self.folder, dict(disks=[disk], display="paired"))
        self.image, = self.work.images
        self.addCleanup(os.close, self.image.fd)
        self.drive = release.Drive("data0", self.image, SIZE//4096)
        self.unlock = release.Release({KEY: self.drive}, self.work.renew)
        self.addCleanup(self.unlock.__exit__)
        self.before = self.digest()
        log = tempfile.TemporaryFile()
        self.addCleanup(log.close)
        self.vm = subprocess.Popen(
            [os.environ["QEMU"], "-machine", "q35", "-accel", "tcg", "-m", "64M", "-display", "none", "-S", "-nodefaults",
             "-drive", f"if=none,format=raw,id=data0,file=/proc/self/fd/{self.image.fd},snapshot=on",
             "-device", "virtio-blk-pci,disable-legacy=on,drive=data0,addr=05.0", *self.unlock.flags],
            pass_fds=(self.image.fd, *self.unlock.fds), stdout=log, stderr=log)
        self.addCleanup(self.stop)
        self.token = 0
        self.sent = []
        real, test = self.unlock.line, self

        class Line:
            """The VM's serial port never reads here, so keep what the launcher sends."""
            def settimeout(self, _):
                pass

            def sendall(self, data):
                test.sent.append(data)

            def close(self):
                real.close()
        self.unlock.line = Line()

    def identity(self):
        with self.record.open("rb") as f:
            return pairing.file_identity(f.fileno())

    def stop(self):
        if self.vm.poll() is None:
            self.vm.kill()
        self.vm.wait()

    def digest(self):
        return sha256(self.path.read_bytes()).digest()

    def ask(self, key=KEY):
        """Send one request. Its answer must repeat the request's own token."""
        self.token += 1
        _, result = self.unlock.answer(release.FRAME.pack(*key, self.token))
        self.assertEqual(release.ANSWER.unpack(self.sent.pop()), (release.ANSWERED, self.token, result))
        return result

    def wish(self, verb, key=KEY):
        self.token += 1
        _, _, result = self.unlock.answer_keep(release.KEEP_FRAME.pack(*key, self.token, verb))
        self.assertEqual(release.ANSWER.unpack(self.sent.pop()), (release.ANSWERED, self.token, result))
        return result

    def command(self, name, **arguments):
        self.unlock.deadline = time.monotonic()+release.LIMIT
        return self.unlock._do(name, **arguments)

    def connect(self):
        self.unlock.deadline = time.monotonic()+release.LIMIT
        self.unlock._next()
        self.command("qmp_capabilities")
        self.unlock.ready = True

    def write(self, offset):
        self.command("human-monitor-command", **{"command-line": f'qemu-io data0 "write -P 0x5a {offset} 4096"'})
        self.command("human-monitor-command", **{"command-line": 'qemu-io data0 "flush"'})

    def protected(self, result, expected):
        self.assertEqual((result, self.drive.state, self.unlock.used()), (expected, "protected", []))
        self.assertEqual(self.record.read_bytes(), self.held)


class Unlock(Launcher):
    def test_release_reaches_the_file_with_real_flushes_and_is_not_repeated(self):
        self.assertEqual(self.ask(), release.RELEASED)
        self.assertEqual(self.digest(), self.before)
        node = self.unlock._device("query-block", self.drive)["inserted"]
        self.assertEqual((node["drv"], node["ro"], node["backing_file_depth"], node["cache"]["no-flush"]), ("raw", False, 0, False))
        self.assertEqual(self.ask(), release.RELEASED)
        self.assertEqual(self.unlock.used(), [self.drive])
        self.write(8192)
        self.assertEqual(self.path.read_bytes()[8192:12288], b"\x5a"*4096)
        # Saves of this session have changed the file, so nobody may confirm it as unchanged again.
        self.assertEqual(self.ask(), release.CHANGED)

    def test_only_a_released_disk_can_be_kept_and_each_wish_can_be_repeated(self):
        for verb in (release.ASK, release.KEEP, release.UNDO):
            self.assertEqual((self.wish(verb), self.drive.pending), (release.REFUSED, False))
        self.assertEqual(self.ask(), release.RELEASED)
        for key in ((release.pci_address(6), 0), (KEY[0], 1)):
            self.assertEqual((self.wish(release.KEEP, key), self.drive.pending), (release.REFUSED, False))
        for verb in (0, 4, 255):
            self.assertEqual((self.wish(verb), self.drive.pending), (release.REFUSED, False))
        self.assertEqual((self.wish(release.ASK), self.drive.pending), (release.STANDING["other"], False))
        for _ in range(2):
            self.assertEqual((self.wish(release.KEEP), self.drive.pending), (release.DONE, True))
        # Saves of this session do not make it another disk.
        self.write(8192)
        self.assertEqual(self.wish(release.ASK), release.PENDING)
        for _ in range(2):
            self.assertEqual((self.wish(release.UNDO), self.drive.pending), (release.DONE, False))
        self.assertEqual(self.wish(release.ASK), release.STANDING["other"])

    def test_a_file_that_no_longer_is_the_chosen_one_cannot_be_kept(self):
        self.assertEqual(self.ask(), release.RELEASED)
        self.assertEqual(self.wish(release.KEEP), release.DONE)
        aside, data = self.path.with_name("aside"), self.path.read_bytes()
        self.path.rename(aside)
        for write in (lambda: None, lambda: self.path.write_bytes(data), lambda: (self.path.unlink(), self.path.symlink_to(aside))):
            write()
            for verb in (release.ASK, release.KEEP):
                self.assertEqual((self.wish(verb), self.drive.pending), (release.CHANGED, False))
        aside.replace(self.path)
        self.assertEqual(self.wish(release.KEEP), release.DONE)
        os.truncate(self.path, SIZE+4096)
        self.assertEqual((self.wish(release.ASK), self.drive.pending), (release.CHANGED, False))

    def test_a_disk_that_cannot_be_recorded_is_never_pending(self):
        self.assertEqual(self.ask(), release.RELEASED)
        self.image.standing = None
        for verb in (release.ASK, release.KEEP):
            self.assertEqual((self.wish(verb), self.drive.pending), (release.NO_RECORD, False))

    def test_reboot_after_release_ends_the_vm(self):
        self.assertEqual(self.ask(), release.RELEASED)
        self.command("system_reset")
        self.assertEqual(self.vm.wait(timeout=5), 0)
        self.assertIn(self.unlock.finish(), release.REBOOT)

    def test_quitting_is_not_a_reboot(self):
        self.assertEqual(self.ask(), release.RELEASED)
        self.command("quit")
        self.assertEqual(self.vm.wait(timeout=5), 0)
        self.assertNotIn(self.unlock.finish(), release.REBOOT)

    def test_protected_vm_reboots_in_place(self):
        self.protected(self.ask((release.pci_address(6), 0)), release.REFUSED)
        self.connect()
        self.command("system_reset")
        self.assertEqual(self.command("query-status")["running"], False)
        self.assertIsNone(self.vm.poll())

    def test_changed_file_stays_protected(self):
        with self.path.open("r+b") as file:
            file.seek(9000)
            file.write(b"changed")
        after = self.digest()
        self.protected(self.ask(), release.CHANGED)
        self.protected(self.ask(), release.CHANGED)
        self.assertEqual(self.digest(), after)

    def test_identical_file_under_the_same_name_stays_protected(self):
        data = self.path.read_bytes()
        self.path.rename(self.path.with_name("old"))
        self.path.write_bytes(data)
        self.protected(self.ask(), release.CHANGED)

    def test_other_capacity_or_drive_is_refused(self):
        for key in ((release.pci_address(6), 0), (KEY[0], 1), (0, 0)):
            self.protected(self.ask(key), release.REFUSED)
        # The same disk on a SATA port. A request for the port beside it, or one that names no port, does not mean it.
        del self.unlock.drives[KEY]
        self.unlock.drives[KEY[0], release.sata_place(1)] = self.drive
        for place in (0, release.sata_place(0), release.sata_place(2)):
            self.protected(self.ask((KEY[0], place)), release.REFUSED)
            self.assertEqual(self.wish(release.KEEP, (KEY[0], place)), release.REFUSED)
        self.unlock.drives = {KEY: self.drive}
        self.drive.blocks = None
        self.protected(self.ask(), release.REFUSED)
        self.drive.blocks = SIZE//4096+1
        self.protected(self.ask(), release.CHANGED)

    def test_a_write_to_the_protected_view_is_never_merged(self):
        self.connect()
        self.write(4096)
        self.protected(self.ask(), release.CHANGED)
        self.assertEqual(self.digest(), self.before)

    def test_frozen_vm_is_given_up_once_and_for_all(self):
        os.kill(self.vm.pid, signal.SIGSTOP)
        began = time.monotonic()
        self.protected(self.ask(), release.REFUSED)
        self.assertLess(time.monotonic()-began, release.LIMIT+1)
        os.kill(self.vm.pid, signal.SIGCONT)
        # Its late replies must not be taken for answers to new commands.
        self.protected(self.ask(), release.REFUSED)
        self.assertEqual(self.digest(), self.before)

    def test_lost_vm_is_refused(self):
        self.stop()
        for end in self.unlock.guest:
            end.close()
        self.protected(self.ask(), release.REFUSED)
        self.assertIsNone(self.unlock.finish())

    def test_a_failed_switch_is_uncertain_and_never_retried(self):
        done, real = [], self.unlock._do

        def fail(command, **arguments):
            done.append(command)
            if command == "block-job-complete":
                raise TimeoutError
            return real(command, **arguments)
        self.unlock._do = fail
        self.assertEqual(self.ask(), release.UNCERTAIN)
        count = len(done)
        self.assertEqual(self.ask(), release.UNCERTAIN)
        self.assertEqual((len(done), self.unlock.used(), self.digest()), (count, [self.drive], self.before))


class Renewal(Launcher):
    """The record would open this very file again, so it moves to a new file before the VM may write."""
    STEPS = (json, "dump"), (os, "fsync"), (os, "replace")

    def recorded(self):
        with self.path.open("rb") as f:
            entry = dict(file=pairing.file_identity(f.fileno()), **pairing.closing(f.fileno()))
        return entry | dict(modified=entry["modified"]-1)  # It changed on the host since then.

    def renewed(self):
        """Every recorded fact is still there, and only the record's own identity is new."""
        old, new = json.loads(self.held), json.loads(self.record.read_bytes())
        self.assertNotEqual(old.pop("record"), new.pop("record"))
        self.assertEqual(old, new)
        self.assertEqual(pairing.read(self.folder), (old["images"], None))
        self.assertEqual({p.name for p in self.folder.iterdir()}, {self.path.name, self.record.name})

    def moved(self):
        """The record lies in another file than at the start."""
        return self.identity() != self.file

    def again(self):
        """Put a record back that the launcher still takes for the one it read."""
        pairing.save(self.folder, self.work.entries)

    def refused(self, problem, *, final):
        """The file stays protected, the VM is as before, and the launcher knows why."""
        self.assertEqual((self.ask(), self.drive.state, self.unlock.used(), self.digest()), (release.REFUSED, "protected", [], self.before))
        self.assertIn(problem, self.unlock.problem)
        self.assertEqual(self.unlock.broken, final)
        self.assertEqual(self.unlock._layers(self.drive)[0], 1)

    def test_the_record_is_renewed_after_every_check_and_before_the_switch(self):
        seen, real = [], self.unlock._do

        def do(command, **arguments):
            seen.append((command, not self.moved()))
            return real(command, **arguments)
        self.unlock._do = do
        self.assertEqual(self.ask(), release.RELEASED)
        old = [command for command, same in seen if same]
        self.assertEqual(old, ["qmp_capabilities", "query-blockstats", "query-block"])
        self.assertEqual([command for command, _ in seen[len(old):]], ["set-action", "block-commit", "block-job-complete", "query-block"])
        self.renewed()
        self.assertEqual((self.digest(), self.unlock.problem), (self.before, None))
        # Asking again about a finished switch renews nothing.
        once = self.record.read_bytes(), self.identity()
        self.assertEqual(self.ask(), release.RELEASED)
        self.assertEqual((self.record.read_bytes(), self.identity()), once)

    def test_a_refused_request_leaves_the_record_alone(self):
        self.protected(self.ask((KEY[0], 1)), release.REFUSED)
        self.connect()
        self.write(4096)  # to the protected view
        self.protected(self.ask(), release.CHANGED)
        with self.path.open("r+b") as file:
            file.write(b"changed")
        self.protected(self.ask(), release.CHANGED)
        self.assertIsNone(self.unlock.problem)

    def test_without_a_new_record_the_file_stays_protected_and_the_person_can_try_again(self):
        for owner, name in self.STEPS:
            with self.subTest(step=name), patch.object(owner, name, side_effect=OSError(28, "No space left on device")):
                self.refused("could not be renewed (No space left on device)", final=False)
            self.assertEqual((self.record.read_bytes(), self.moved()), (self.held, False))
            self.assertEqual({p.name for p in self.folder.iterdir()}, {self.path.name, self.record.name})
        self.assertEqual(self.ask(), release.RELEASED)
        self.assertIsNone(self.unlock.problem)
        self.renewed()

    def test_an_unconfirmed_record_keeps_the_file_protected_for_good(self):
        real, seen = os.fsync, []

        def fail(fd):
            seen.append(fd)
            if len(seen) == 2:
                raise OSError(5, "Input/output error")
            return real(fd)
        with patch.object(os, "fsync", fail):
            self.refused("nobody can confirm that the workspace record is safely stored (Input/output error)", final=True)
        self.renewed()
        self.refused("nobody can confirm", final=True)
        self.assertEqual(len(seen), 2)

    def changes(self):
        """Before the request, and in the moment between writing the new record and putting it in place."""
        def edit():
            self.record.write_bytes(self.held.replace(b"far away", b"farther"))

        def swap():
            self.record.with_name("copy").write_bytes(self.held)
            self.record.with_name("copy").replace(self.record)
        return [(late, change) for late in (False, True) for change in (edit, swap)]

    def test_a_record_that_somebody_changed_is_not_replaced(self):
        real = os.fsync
        for late, change in self.changes():
            kept, self.unlock.broken = [], False

            def fsync(fd):
                if late and not kept:
                    change()
                    kept.append((self.record.read_bytes(), self.identity()))
                return real(fd)
            if not late:
                change()
                kept.append((self.record.read_bytes(), self.identity()))
            with self.subTest(late=late, change=change.__name__), patch.object(os, "fsync", fsync):
                self.refused(pairing.REPLACED, final=True)
            self.assertEqual((self.record.read_bytes(), self.identity()), kept[0])
            self.again()

    def test_a_record_that_vanished_is_not_written_again(self):
        self.record.unlink()
        self.refused("No such file or directory", final=False)
        self.assertFalse(self.record.exists())

    def test_a_later_failure_leaves_only_the_new_identity(self):
        real = self.unlock._do
        for command, result in (("set-action", release.REFUSED), ("block-commit", release.UNCERTAIN)):
            def do(name, **arguments):
                if name == command:
                    raise release.MonitorError(name)
                return real(name, **arguments)
            self.unlock._do, self.unlock.broken = do, False
            self.assertEqual((self.ask(), self.digest()), (result, self.before))
            self.renewed()
            self.assertIsNone(self.unlock.problem)

    def test_a_file_that_changes_while_the_record_is_stored_stays_protected(self):
        real = self.unlock.renew

        def renew(image):
            real(image)
            os.utime(self.path, ns=(1, 1))
        self.unlock.renew = renew
        self.assertEqual((self.ask(), self.drive.state, self.unlock.used()), (release.CHANGED, "protected", []))
        self.renewed()

    def test_a_slow_host_disk_leaves_time_for_the_switch_or_refuses(self):
        real = self.unlock.renew

        def renew(image):
            real(image)
            time.sleep(release.LIMIT/2+.1)
        self.unlock.renew = renew
        self.refused("took too long", final=False)
        self.unlock.renew = real
        self.assertEqual(self.ask(), release.RELEASED)


class Doubtful(Renewal):
    """A record in doubt may lie in the very file that a copy of the folder names. It moves at the same moment, under
    the same conditions and failures, but keeps every byte and stays in doubt."""
    STEPS = (os, "fsync"), (os, "replace")

    def doubt(self):
        state = json.loads(self.record.read_text())
        self.record.write_text(json.dumps(state | dict(record="the file of an older record")))

    def renewed(self):
        self.assertTrue(self.moved())
        self.assertEqual(self.record.read_bytes(), self.held)
        self.assertEqual(pairing.read(self.folder), (json.loads(self.held)["images"], pairing.RESTORED))
        self.assertEqual({p.name for p in self.folder.iterdir()}, {self.path.name, self.record.name})

    def again(self):
        self.record.write_bytes(self.held)

    def changes(self):
        # The same doubtful bytes in another file mean the same as before. Moving them loses nothing.
        return [(late, change) for late, change in super().changes() if late or change.__name__ == "edit"]


class Unreadable(Doubtful):
    """The same for a record that nobody can read."""
    def doubt(self):
        self.record.write_bytes(b'{"far away\xff')

    def changes(self):
        # Before the request it is as unreadable as at the start. It moves with every byte it has by then.
        return [(late, change) for late, change in super().changes() if late]

    def renewed(self):
        self.assertTrue(self.moved())
        self.assertEqual(self.record.read_bytes(), self.held)
        self.assertEqual(pairing.read(self.folder), (None, None))

    def test_a_record_that_vanished_is_not_written_again(self):
        # No copy can fall into a file that is gone, so nothing has to be stored first.
        self.record.unlink()
        self.assertEqual(self.ask(), release.RELEASED)
        self.assertFalse(self.record.exists())


if __name__ == "__main__":
    unittest.main()
