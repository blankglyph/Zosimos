"""Paired QEMU GTK launcher, without a VM, window or presenter."""
from contextlib import contextmanager, nullcontext, redirect_stderr, redirect_stdout
from io import StringIO
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch

from fixture_io import copy_image, write_image
import mvp_vm
import pairing
import release


PROMPT = b"\xb0\xb3\xb6\xba\xbd"
LOSS = b"\xd5"


class Fallback(unittest.TestCase):
    def exercise(self, codes, *, status=0, dialog=None, reason=None, accel="tcg"):
        """One explicit stock VM. Feed the real boot FIFO through to session cleanup."""
        protected = reason is not None
        out, err, notices = StringIO(), StringIO(), []
        failure, waiting = [], threading.Event()
        real_watch = mvp_vm.output_watch
        expected = (subprocess.CalledProcessError if not codes else mvp_vm.Stopped) if status else None

        @contextmanager
        def watch(stages):
            with real_watch(stages) as (fd, observe):
                self.watch = fd
                self.assertFalse(select.select([fd], [], [], 0)[0])
                try:
                    yield fd, observe
                finally:
                    # boot_channel has drained the stream and joined the reader.
                    self.stages = bytes(stages)
                    self.signal = os.read(fd, 2) if select.select([fd], [], [], 0)[0] else b""

        def popen(args, **options):
            notices.append(args)
            waiting.set()
            if dialog == "unavailable":
                raise OSError("no helper")
            return helper

        class Scripted(release.Release):
            # The VM accepted a release. Supply its buffered monitor event.
            # Keep actual request framing, end classification and recording.
            def _release(self, drive):
                self.renew(drive.image)
                drive.state, self.ready = "released", True
                self.pending = json.dumps(dict(event="SHUTDOWN", data=dict(reason=reason))).encode()+b"\n"
                return release.RELEASED

            def _reply(self, token, result):
                replies.append((token, result))
                return result

        def stock(args, *, cwd, check, pass_fds):
            self.assertEqual(launch.call_count, 1, "unexpected VM replacement")
            self.assertTrue(check)
            self.assertEqual((args[0], cwd), (os.devnull, folder))
            self.assertEqual(args[args.index("-accel")+1], accel)
            self.assertEqual(args[args.index("-display")+1], "gtk,gl=off,show-menubar=off,zoom-to-fit=off")
            self.assertEqual(args.count(mvp_vm.GPU), 1)
            self.assertEqual(sum(a.startswith("virtio-keyboard-pci") for a in args), 2)
            self.assertFalse(any(s in a for s in ("tablet", "mouse", "pointing", "dbus", "notice") for a in args))
            self.assertEqual("-qmp" in args, protected)
            self.assertEqual(sum(a.startswith("isa-serial,") for a in args), int(protected))
            self.assertEqual(len(pass_fds), 4 if protected else 2)
            self.assertIn(lock.fileno(), pass_fds)
            self.assertNotIn(self.watch, pass_fds)
            data, = [a for a in args if "id=data0," in a]
            self.assertIn(f"file=/proc/self/fd/{pass_fds[0]}", data)
            self.assertEqual("snapshot=on" in data, protected)
            pipe, = [a for a in args if a.startswith("pipe,id=bootstatus,path=")]
            path = pipe.split("path=", 1)[1].replace(",,", ",")+".out"
            with open(path, "wb", buffering=0) as guest:
                self.assertEqual(guest.write(codes), len(codes))
                if dialog:
                    self.assertTrue(waiting.wait(5), "missing live warning")
                    self.assertIn(mvp_vm.OUTPUT_WARNING, err.getvalue())
                    self.assertEqual(select.select([self.watch], [], [], 0)[0], [self.watch])
                    self.assertEqual(pairing.load(folder)[disk.name]["state"], "in use")
                    helper.kill.assert_not_called()
                    # A later write by the stand-in is possible. No guest save is inferred.
                    self.assertEqual(os.pwrite(pass_fds[0], b"later", 0), 5)
            if status:
                raise subprocess.CalledProcessError(status, args)
            return subprocess.CompletedProcess(args, 0)

        replies, helper = [], Mock()
        helper.poll.return_value = None
        with tempfile.TemporaryDirectory() as tmp, redirect_stderr(err), redirect_stdout(out), \
                patch.dict(os.environ, QEMU=os.devnull, DISPLAY="fixture" if dialog else ""), \
                patch.object(mvp_vm.shutil, "which", return_value=os.devnull), \
                patch.object(mvp_vm, "firmware", return_value="OVMF.fd"), \
                patch.object(mvp_vm, "output_watch", watch), patch.object(release, "Release", Scripted), \
                patch.object(subprocess, "run", side_effect=stock) as launch, patch.object(subprocess, "Popen", popen), \
                patch.object(threading, "excepthook", failure.append):
            folder = Path(tmp)
            disk = folder/"volume-0.img"
            state = dict(display=mvp_vm.PAIRED, disks=[dict(name=disk.name, id=1, serial="ZOS-TEST", blocks=1)])
            write_image(disk, bytes(4096))
            (folder/"mounts.json").write_text(json.dumps(state))
            pairing.pair(folder, state)
            if protected:
                disk.rename(folder/"original")
                copy_image(folder/"original", disk)
            self.assertIn(disk.name, pairing.load(folder), "test directory needs lasting file identities")
            before = pairing.load(folder)[disk.name]
            with (folder/"lock").open("a") as lock, (self.assertRaises(expected) if expected else nullcontext()) as caught:
                mvp_vm.run(folder, accel, frontend="qemu-gtk", lock=lock)
            if failure:
                raise failure[0].exc_value
            if status:
                self.assertIn(f"status {status}", str(caught.exception))
                if codes:
                    self.assertIn(mvp_vm.STOPPED, str(caught.exception))
            launch.assert_called_once()
            self.assertIn("QEMU GTK · keyboard only", out.getvalue())
            after = pairing.load(folder)[disk.name]
            self.changed = before["file"] != after["file"]
            if not protected:
                self.assertEqual(after["state"], "in use" if status else "closed")
            if dialog:
                self.assertEqual(len(notices), 1)
                self.assertEqual(notices[0][:3], [sys.executable, "-I", "-c"])
                self.assertEqual(notices[0][-1], mvp_vm.OUTPUT_WARNING)
                self.assertEqual(disk.read_bytes()[:5], b"later")
                if dialog == "active":
                    helper.kill.assert_called_once_with()
                    helper.wait.assert_called_once_with()
            else:
                self.assertFalse(notices)
            self.replies = replies
            return err.getvalue()

    def test_status_and_exit_ready_together(self):
        # Make both descriptors ready in one select. A pending warning wins.
        stages, messages = [], []
        with patch.object(select, "select", side_effect=[([10, 11], [], []), ([11], [], [])]), \
                patch.object(os, "read", return_value=PROMPT+LOSS):
            mvp_vm.read_stages(10, 11, lambda message=None: messages.append(message), 30, stages.append)
        self.assertEqual(bytes(stages), PROMPT+LOSS)
        self.assertEqual([m for m in messages if m], [mvp_vm.OUTPUT_WARNING])

    def test_success_with_or_without_shutdown_marker_is_not_loss(self):
        for accel, codes in (("tcg", b""), ("tcg", PROMPT), ("kvm", PROMPT+b"\xd3")):
            with self.subTest(accel=accel, codes=codes):
                self.assertEqual(self.exercise(codes, accel=accel), "")
                self.assertEqual((self.stages, self.signal), (codes, b""))

    def test_exit_status_before_and_after_guest_evidence(self):
        for stream, status in ((b"", 9), (b"\xb0", 9), (PROMPT, 9), (PROMPT, -9)):
            with self.subTest(stream=stream, status=status):
                self.assertEqual(self.exercise(stream, status=status), "")
                self.assertEqual((self.stages, self.signal), (stream, b""))

    def test_startup_refusal_is_separate(self):
        for code in (0xb7, 0xb8, 0xbe, 0xbf, 0xc0):
            with self.subTest(code=code):
                began = PROMPT[:3] if code < 0xbe else PROMPT[:-1]
                said = self.exercise(began+bytes([code]))
                self.assertIn(f"({code:02X}) · {mvp_vm.FAILURES[code]}", said)
                self.assertIn("will not restart", said)
                self.assertNotIn(mvp_vm.OUTPUT_WARNING, said)
                self.assertEqual(self.signal, b"")

    def test_loss_warns_during_vm_even_if_dialog_fails(self):
        for dialog in ("active", "unavailable"):
            with self.subTest(dialog=dialog):
                said = self.exercise(PROMPT+LOSS, dialog=dialog)
                self.assertEqual(said, mvp_vm.OUTPUT_WARNING+"\n")
                for fact in ("last picture is stale", "input is disabled", "save may still be in progress",
                             "Forcing an exit can lose unsaved work"):
                    self.assertIn(fact, said)
                self.assertEqual((self.stages, self.signal), (PROMPT+LOSS, b"x"))

    def test_final_notice_survives_vm_exit_and_never_leaks_to_next_vm(self):
        for status in (0, 9):
            self.assertEqual(self.exercise(PROMPT+LOSS, status=status), mvp_vm.OUTPUT_WARNING+"\n")
            self.assertEqual((self.stages, self.signal), (PROMPT+LOSS, b"x"))
            self.assertEqual(self.exercise(PROMPT), "")
            self.assertEqual(self.signal, b"")

    def test_repeated_reports_signal_once_per_vm(self):
        said = self.exercise((PROMPT+LOSS)*2)
        self.assertEqual((self.stages, self.signal), ((PROMPT+LOSS)*2, b"x"))
        self.assertEqual(said.count(mvp_vm.OUTPUT_WARNING), 2)

    def test_unused_protected_drive_has_no_end_report(self):
        # No disk request means no negotiated QMP, even though it was attached.
        said = self.exercise(PROMPT, reason="host-ui")
        self.assertIn("offline", said)
        self.assertEqual((self.signal, self.replies, self.changed), (b"", [], False))
        for message in (mvp_vm.CLOSED, mvp_vm.STOPPED, mvp_vm.OUTPUT_WARNING):
            self.assertNotIn(message, said)

    def test_release_payload_and_closure_are_not_display_loss(self):
        place = mvp_vm.data_place("virtio")
        token = 0xd5bdd4d3  # Includes loss, prompt, reboot and shutdown bytes.
        frames = (b"\xd0"+release.FRAME.pack(*place, token) +
                  b"\xd2"+release.KEEP_FRAME.pack(*place, token, release.KEEP))
        for reason, suffix, ending, kept in (
                ("host-ui", b"", mvp_vm.CLOSED, False),
                ("host-qmp-quit", LOSS, mvp_vm.CLOSED, False),
                ("host-signal", b"", mvp_vm.STOPPED, False),
                ("guest-shutdown", b"\xd3", "Zosimos shut down.", True),
                ("guest-shutdown", b"\xd3"+LOSS, "Zosimos shut down.", False)):
            with self.subTest(reason=reason, suffix=suffix):
                said = self.exercise(PROMPT+frames+suffix, reason=reason)
                self.assertEqual(self.replies, [(token, release.RELEASED), (token, release.DONE)])
                self.assertEqual(self.stages, PROMPT+b"\xd0\xd2"+suffix)
                self.assertEqual(self.signal, b"x" if LOSS in suffix else b"")
                self.assertEqual(said.count(mvp_vm.OUTPUT_WARNING), int(LOSS in suffix))
                self.assertIn(ending, said)
                self.assertEqual("was not made permanent" in said, not kept)
                self.assertEqual(self.changed, kept)


if __name__ == "__main__":
    unittest.main()
