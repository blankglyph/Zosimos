"""Host-only checks for the source tree and standalone kit launchers."""
import argparse
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import Mock, patch

import interactive
import mvp_vm
import pairing
import release
import virtio_grid
from test_display import verify_accel


def workspace(folder, **display):
    disk = dict(name="volume-0.img", serial="ZOS-TEST")
    state = dict(disks=[disk], **display)
    (folder/disk["name"]).write_bytes(b"data")
    pairing.pair(folder, state)
    (folder/"mounts.json").write_text(json.dumps(state))


def without_kvm(path, *args, real=os.open, **options):
    return real(os.devnull if path == "/dev/kvm" else path, *args, **options)


def plain(args):
    # A launcher attaches the open file it recognized and its serial.
    found = [a for a in args if "id=data0" in a or "drive=data0" in a]
    assert found[0].partition("file=")[2].startswith("/proc/self/fd/") and "serial=ZOS-TEST" in found[1], found
    return [re.sub("file=/proc/self/fd/[0-9]+", "file=volume-0.img", a).replace("serial=ZOS-TEST,", "") for a in args]


class Profiles(unittest.TestCase):
    def without_channel(self, args):
        self.assertEqual(args[0], "-chardev")
        self.assertTrue(args[1].startswith("pipe,id=bootstatus,path="))
        self.assertEqual(args[2:4], ["-device", "isa-debugcon,chardev=bootstatus,iobase=0xe9"])
        return args[4:]

    def test_boot_warning_is_not_a_refusal_and_rearms_on_reset(self):
        messages = []
        changed = threading.Event()
        dialog = Mock()
        dialog.poll.return_value = None

        def notify(message):
            messages.append(message)
            changed.set()
            return dialog

        with mvp_vm.boot_channel(notify, timeout=.1) as args:
            self.assertTrue(changed.wait(2))
            self.assertIn("waiting", messages[0])
            changed.clear()
            with open(args[1].split("path=")[1]+".out", "wb", buffering=0) as guest:
                guest.write(b"ignore this\xba")
                self.assertFalse(changed.wait(.25))
                dialog.kill.assert_not_called()
                guest.write(b"\xbd")
                self.assertFalse(changed.wait(.25))
                dialog.kill.assert_called_once()
                guest.write(b"\xb0\xb3\xb6\xba")
                self.assertTrue(changed.wait(2))
                self.assertIn("first focused prompt", messages[1])
                changed.clear()
                guest.write(b"\xb0\xbd")  # Late success from an earlier boot.
                self.assertTrue(changed.wait(2))
                self.assertIn("UEFI loader", messages[2])
                changed.clear()
                guest.write(b"\xb3\xb5\xbd")
                self.assertTrue(changed.wait(2))
        self.assertEqual(len(messages), 4)
        self.assertIn("timer wakeup", messages[3])
        self.assertNotIn("ignore this", messages[3])

    def test_release_request_can_arrive_in_pieces_and_carry_any_byte(self):
        frame = bytes([0xb0, 0xbd, 0xd0, 0xc4, 0xcf, 0xb0, 0, 0xd0, 1, 2, 3, 0xce])
        unlock, stages, messages = Mock(), [], []
        unlock.answer.return_value = (None, release.REFUSED)
        with redirect_stderr(StringIO()) as said, mvp_vm.boot_channel(messages.append, observe=stages.append, unlock=unlock) as args:
            with open(args[1].split("path=")[1]+".out", "wb", buffering=0) as guest:
                for piece in (b"\xb0\xd0"+frame[:5], frame[5:9], frame[9:]+b"\xb3\xd0"+frame, b"\xd0"+frame[:11]):
                    guest.write(piece)
                    time.sleep(.05)
        # A cut-off request is never answered, and nothing inside one is a boot stage.
        self.assertEqual([call.args[0] for call in unlock.answer.call_args_list], [frame, frame])
        self.assertEqual(stages, [0xb0, 0xd0, 0xb3, 0xd0, 0xd0])
        self.assertEqual(said.getvalue().count("cannot unlock"), 2)
        self.assertEqual(messages, [None]*len(messages))

    def test_a_vm_that_dies_is_not_reported_as_one_that_never_started(self):
        def died(args, **_):
            if ran:
                with open(args[args.index("-chardev")+1].split("path=")[1]+".out", "wb", buffering=0) as guest:
                    guest.write(b"\xb0")
            raise subprocess.CalledProcessError(9, "qemu")

        with tempfile.TemporaryDirectory() as tmp, patch.object(mvp_vm, "firmware", return_value="OVMF.fd"), \
                redirect_stdout(StringIO()), redirect_stderr(StringIO()):
            folder = Path(tmp)
            workspace(folder, display="virtio-gpu-2d")
            for ran, expected in ((False, subprocess.CalledProcessError), (True, mvp_vm.Stopped)):
                with patch("subprocess.run", side_effect=died), self.assertRaises(expected):
                    mvp_vm.run(folder, "tcg")

    def test_an_offline_disk_gets_advice_that_can_work(self):
        def refused(args, **_):
            with open(args[args.index("-chardev")+1].split("path=")[1]+".out", "wb", buffering=0) as guest:
                guest.write(b"\xb0\xcf")

        whole = dict(serial="ZOS-0123456789ABCDEF", blocks=4096)
        for keys, old, advice in (((), False, "The record command above can change that."), (("serial", "blocks"), False, "type storage use"),
                                  (("serial",), False, "Restore mounts.json and pairing.json together"), ((), True, "make a converted copy. See docs/")):
            with self.subTest(keys, old=old), tempfile.TemporaryDirectory() as tmp, patch.object(mvp_vm, "firmware", return_value="OVMF.fd"), \
                    patch("subprocess.run", side_effect=refused), redirect_stdout(StringIO()), redirect_stderr(StringIO()) as said:
                folder = Path(tmp)
                workspace(folder, display="virtio-gpu-2d")
                state = json.loads((folder/"mounts.json").read_text())
                state["disks"] = [dict(kind="virtio", name="volume-0.img", id=1) | {k: whole[k] for k in keys}]
                (folder/"mounts.json").write_text(json.dumps(state))
                if not keys:
                    (folder/pairing.RECORD).unlink()
                if old:
                    (folder/"volume-0.img").write_bytes(pairing.OLD_MAGIC.ljust(8192, b"\0"))
                mvp_vm.run(folder, "tcg")
                line, = (line for line in said.getvalue().splitlines() if "(CF)" in line)
                self.assertIn(advice, line)
                self.assertEqual("storage use" in line, len(keys) == 2)
                self.assertEqual("To check and record it" in said.getvalue(), not keys and not old)

    def test_interactive_reconnects_once_without_replacing_the_vm(self):
        with patch("interactive.machine") as machine, patch("interactive.window") as window, \
                patch("builtins.input") as choice, redirect_stdout(StringIO()), redirect_stderr(StringIO()):
            session = machine.return_value.__enter__.return_value
            session.finished.side_effect = [False, True]
            window.return_value.__enter__.return_value = (Mock(), Mock())
            self.assertTrue(interactive.run(Path("test"), ["-display", "gtk"], Path("presenter")))
            machine.assert_called_once_with(Path("test"), ["-display", "gtk"], keep=())
            self.assertEqual((window.call_count, session.connect.call_count), (2, 2))
            choice.assert_not_called()

    def test_further_failure_waits_for_explicit_reconnect(self):
        with patch("interactive.machine") as machine, patch("interactive.window") as window, \
                patch("builtins.input", side_effect=["", "poweroff"]) as choice, \
                redirect_stdout(StringIO()), redirect_stderr(StringIO()):
            session = machine.return_value.__enter__.return_value
            session.finished.return_value = False
            window.return_value.__enter__.return_value = (Mock(), Mock())
            self.assertFalse(interactive.run(Path("test"), ["-display", "gtk"], Path("presenter")))
            self.assertEqual((machine.call_count, window.call_count, choice.call_count), (1, 3, 2))

    def test_guest_shutdown_does_not_restart_a_window(self):
        vm = Mock()
        session = interactive.Session(vm, Path("test"))
        with patch("interactive.display_monitor") as monitor:
            vm.wait.return_value = 0
            self.assertTrue(session.finished(Mock()))
            monitor.assert_not_called()
            vm.wait.side_effect = subprocess.TimeoutExpired("guest", .25)
            self.assertFalse(session.finished(Mock()))
            monitor.return_value.__enter__.return_value.assert_called_once_with("stop")

    def test_persistent_display_is_bound_to_the_kit(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(mvp_vm, "firmware", return_value="OVMF.fd"), \
                patch("subprocess.run") as start, redirect_stdout(StringIO()):
            folder = Path(tmp)
            manifest = folder / "mounts.json"
            workspace(folder)
            with self.assertRaisesRegex(ValueError, "wrong MVP display"):
                mvp_vm.run(folder, "tcg")
            mvp_vm.run(folder, "tcg", bochs=True)
            baseline = start.call_args.args[0]
            self.assertIn(mvp_vm.BOCHS, baseline)
            self.assertNotIn("-display", baseline)
            workspace(folder, display="virtio-gpu-2d")
            with self.assertRaisesRegex(ValueError, "wrong MVP display"):
                mvp_vm.run(folder, "tcg", bochs=True)
            mvp_vm.run(folder, "tcg")
            candidate = start.call_args.args[0]
            self.assertEqual(candidate[-2:], ["-display", "gtk,gl=off,show-menubar=off,zoom-to-fit=off"])
            baseline[baseline.index(mvp_vm.BOCHS)] = virtio_grid.GPU
            self.assertEqual(plain([candidate[0], *self.without_channel(candidate[1:-2])]), plain(baseline))
            manifest.write_text('{"display":"unknown"}')
            with self.assertRaisesRegex(ValueError, "unknown MVP display"):
                mvp_vm.run(folder, "tcg")
            self.assertEqual(start.call_count, 2)

    def test_paired_launcher_keeps_its_volatile_device_set(self):
        with patch.object(mvp_vm, "firmware", return_value="OVMF.fd"), patch("subprocess.run") as start:
            for accel in ("tcg", "kvm"):
                virtio_grid.run(accel)
                cmd = start.call_args.args[0]
                self.assertEqual(cmd.count("-accel"), 1)
                self.assertEqual(cmd[cmd.index("-accel")+1], accel)
                self.assertEqual(cmd[cmd.index("-smp")+1], "1")
                self.assertEqual(cmd.count("-drive"), 1)
                self.assertIn("readonly=on", cmd[cmd.index("-drive")+1])
                self.assertIn(virtio_grid.GPU, cmd)
                self.assertNotIn("-no-reboot", cmd)

    def test_same_machine_and_disks(self):
        with patch.object(mvp_vm, "firmware", return_value="OVMF.fd"):
            kvm = mvp_vm.flags("kvm")
            tcg = mvp_vm.flags("tcg")
        for cmd, accel, model in [(kvm, "kvm", "host"), (tcg, "tcg", "max")]:
            for option, value in [("-accel", accel), ("-cpu", model), ("-smp", "1")]:
                self.assertEqual(cmd.count(option), 1)
                self.assertEqual(cmd[cmd.index(option)+1], value)
            self.assertIn(accel.upper(), cmd[cmd.index("-name")+1])
            for option in ("-accel", "-cpu", "-name"):
                cmd[cmd.index(option)+1] = ""
        self.assertEqual(kvm, tcg)

    def test_only_a_request_changes_the_controller(self):
        with patch.object(mvp_vm, "firmware", return_value="OVMF.fd"):
            usual, named, sata = (mvp_vm.flags("tcg", paired=True, **how) for how in ({}, dict(controller="virtio"), dict(controller="sata")))
        self.assertEqual(usual, named)
        self.assertNotIn("sata", " ".join(usual))
        # One device becomes a controller and a disk on it. Everything else stays.
        at = usual.index("virtio-blk-pci,disable-legacy=on,drive=data0,addr=05.0")
        self.assertEqual(sata, [*usual[:at], "ich9-ahci,id=sata,addr=05.0", "-device", "ide-hd,bus=sata.1,drive=data0", *usual[at+1:]])
        self.assertEqual(mvp_vm.data_place("virtio"), (release.pci_address(5), 0))
        self.assertEqual(mvp_vm.data_place("sata"), (release.pci_address(5), 2))
        parser = argparse.ArgumentParser()
        mvp_vm.add_frontend(parser)
        self.assertEqual(parser.parse_args([]).controller, "virtio")

    def test_bochs_has_no_other_controller(self):
        with tempfile.TemporaryDirectory() as tmp, patch("subprocess.run") as start:
            workspace(Path(tmp))
            with self.assertRaisesRegex(ValueError, "only with a Virtio"):
                mvp_vm.run(Path(tmp), "tcg", bochs=True, controller="sata")
            start.assert_not_called()

    def test_missing_kvm_stops_before_creating_workspace(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp) / "new"
            with patch.object(sys, "argv", ["mvp.py", "run", str(folder)]), \
                    patch("os.open", side_effect=PermissionError(13, "denied")), \
                    patch("subprocess.run") as start:
                with self.assertRaisesRegex(SystemExit, "ACCEL=tcg"):
                    runpy.run_path("tools/mvp.py", run_name="__main__")
                start.assert_not_called()
                self.assertFalse(folder.exists())

    def test_kit_does_not_retry_failed_kvm_as_tcg(self):
        with tempfile.TemporaryDirectory() as tmp:
            launcher = Path(tmp) / "run.py"
            workspace(Path(tmp), display="virtio-gpu-2d")
            shutil.copyfile("tools/mvp_vm.py", launcher)
            with patch.dict(os.environ, OVMF=str(launcher)), patch.object(sys, "argv", ["run.py", "--frontend", "gtk"]), \
                    patch("os.open", side_effect=without_kvm), \
                    patch("subprocess.run", side_effect=subprocess.CalledProcessError(1, "qemu")) as start, \
                    redirect_stdout(StringIO()) as label:
                with self.assertRaisesRegex(SystemExit, "Cannot start"):
                    runpy.run_path(str(launcher), run_name="__main__")
                self.assertIn("KVM/host", label.getvalue())
                start.assert_called_once()
                self.assertIn("kvm", start.call_args.args[0])

    def test_explicit_tcg_needs_no_device_or_fallback(self):
        with tempfile.TemporaryDirectory() as tmp:
            launcher = Path(tmp) / "run.py"
            workspace(Path(tmp), display="virtio-gpu-2d")
            shutil.copyfile("tools/mvp_vm.py", launcher)
            with patch.dict(os.environ, OVMF=str(launcher)), patch("os.open", wraps=os.open) as device, \
                    patch("subprocess.run") as start, redirect_stdout(StringIO()) as label:
                with patch.object(sys, "argv", ["run.py", "--accel", "auto"]), \
                        redirect_stderr(StringIO()), self.assertRaises(SystemExit):
                    runpy.run_path(str(launcher), run_name="__main__")
                with patch.object(sys, "argv", ["run.py", "--accel", "tcg"]):
                    runpy.run_path(str(launcher), run_name="__main__")
                self.assertFalse(any(call.args[0] == "/dev/kvm" for call in device.call_args_list))
                start.assert_called_once()
                self.assertIn("tcg", start.call_args.args[0])
                self.assertIn("TCG/max", label.getvalue())

    def test_kvm_defaults_to_the_kit_presenter_and_never_retries_as_gtk(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(mvp_vm, "firmware", return_value="OVMF.fd"), \
                patch("subprocess.run") as gtk, patch("interactive.run") as vulkan:
            folder = Path(tmp)
            workspace(folder, display="virtio-gpu-2d")
            presenter = folder / "presenter-interactive"
            presenter.touch(mode=0o700)
            with patch.object(mvp_vm, "__file__", str(folder / "run.py")):
                mvp_vm.run(folder, "kvm")
            profile = mvp_vm.flags("kvm", paired=True)
            vulkan.assert_called_once()
            place, args, binary, keep = vulkan.call_args.args
            self.assertEqual((place, plain(self.without_channel(args)), binary), (folder, profile, presenter))
            self.assertEqual(len(keep), 1)
            vulkan.side_effect = RuntimeError("no display")
            with self.assertRaisesRegex(RuntimeError, "--frontend gtk"):
                mvp_vm.run(folder, "kvm", frontend="vulkan", binary=presenter)
            gtk.assert_not_called()
            presenter.unlink()
            with self.assertRaisesRegex(RuntimeError, "Missing or invalid"):
                mvp_vm.run(folder, "kvm", binary=presenter)
            presenter.touch(mode=0o600)
            with self.assertRaisesRegex(RuntimeError, "chmod u.x"):
                mvp_vm.run(folder, "kvm", binary=presenter)
            gtk.assert_not_called()
            mvp_vm.run(folder, "kvm", frontend="gtk")
            gtk.assert_called_once()
            # Nobody recorded this disk. Only then does the VM also get a way to unlock it.
            args = self.without_channel(gtk.call_args.args[0][1:])
            extra, args = args[:8], args[8:]
            self.assertEqual([re.sub("fd=[0-9]+", "fd=N", a) for a in extra],
                             ["-chardev", "socket,id=release,fd=N", "-qmp", "chardev:release", "-chardev", "socket,id=answer,fd=N",
                              "-device", "isa-serial,chardev=answer,iobase=0x2e8,irq=5"])
            self.assertEqual({int(re.search("fd=([0-9]+)", extra[i])[1]) for i in (1, 5)}, set(gtk.call_args.kwargs["pass_fds"][-2:]))
            self.assertEqual([re.sub("file=/proc/self/fd/[0-9]+,snapshot=on|serial=ZOS-[0-9A-F]+,", "", a) for a in args],
                             [a.replace("file=volume-0.img", "") for a in profile])

    def test_tcg_requires_gtk_before_workspace_creation(self):
        with tempfile.TemporaryDirectory() as tmp, redirect_stdout(StringIO()), redirect_stderr(StringIO()):
            folder = Path(tmp) / "new"
            args = ["mvp.py", "run", str(folder), "--accel", "tcg", "--frontend", "vulkan"]
            with patch.object(sys, "argv", args), self.assertRaises(SystemExit):
                runpy.run_path("tools/mvp.py", run_name="__main__")
            self.assertFalse(folder.exists())

    def test_kit_cannot_launch_twice_on_one_disk(self):
        with tempfile.TemporaryDirectory() as tmp, patch("subprocess.run") as start, redirect_stdout(StringIO()):
            from storage import exclusive
            launcher = Path(tmp) / "run.py"
            shutil.copyfile("tools/mvp_vm.py", launcher)
            with exclusive(Path(tmp)), patch.object(sys, "argv", ["run.py", "--accel", "tcg"]):
                with self.assertRaisesRegex(SystemExit, "already in use"):
                    runpy.run_path(str(launcher), run_name="__main__")
            start.assert_not_called()

    def test_every_boot_stage_has_a_launcher_meaning(self):
        source = Path("shared/abi/boot_status.odin").read_text().split("enum u8 {")[1].split("}")[0]
        names = [line.split("=")[0].strip(" \t,") for line in source.splitlines() if line.strip()]
        codes = {name: 0xb0+i for i, name in enumerate(names)}
        handled = {*mvp_vm.PROGRESS, *mvp_vm.FAILURES, *mvp_vm.STORAGE_NOTICES, mvp_vm.INTERACTIVE, 0xc1, 0xc4,
                   release.REQUEST, release.KEEP_REQUEST, *release.CLEAN}
        # The answer goes the other way. No guest sends it on this port.
        self.assertEqual((codes.pop("Release_Answer"), codes["Release_Disk"]), (release.ANSWERED, release.REQUEST))
        self.assertEqual({codes["Shutdown"]: "guest-shutdown", codes["Restart"]: "guest-reset"}, release.CLEAN)
        self.assertEqual([n for n, code in codes.items() if code not in handled], [])
        self.assertEqual((codes["Storage_Memory"], codes["Startup_Memory"], codes["Disk_Unrecognized"]), (0xcd, 0xce, 0xcf))
        self.assertIn("memory", mvp_vm.FAILURES[0xce])
        self.assertIn("memory", mvp_vm.STORAGE_NOTICES[0xcd])

    def test_query_requires_active_accelerator(self):
        for accel, enabled in [("kvm", True), ("tcg", False)]:
            execute = Mock(return_value=dict(present=True, enabled=enabled))
            self.assertIs(verify_accel(execute, accel), enabled)
            execute.assert_called_once_with("query-kvm")
            execute.return_value["enabled"] = not enabled
            with self.assertRaises(AssertionError):
                verify_accel(execute, accel)


if __name__ == "__main__":
    unittest.main()
