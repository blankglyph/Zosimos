"""Host-only checks for the source tree and standalone kit launchers."""
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch

import interactive
import mvp_vm
import virtio_grid
from test_display import verify_accel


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

    def test_interactive_reconnects_once_without_replacing_the_vm(self):
        with patch("interactive.machine") as machine, patch("interactive.window") as window, \
                patch("builtins.input") as choice, redirect_stdout(StringIO()), redirect_stderr(StringIO()):
            session = machine.return_value.__enter__.return_value
            session.finished.side_effect = [False, True]
            window.return_value.__enter__.return_value = (Mock(), Mock())
            interactive.run(Path("test"), ["-display", "gtk"], Path("presenter"))
            machine.assert_called_once_with(Path("test"), ["-display", "gtk"])
            self.assertEqual((window.call_count, session.connect.call_count), (2, 2))
            choice.assert_not_called()

    def test_further_failure_waits_for_explicit_reconnect(self):
        with patch("interactive.machine") as machine, patch("interactive.window") as window, \
                patch("builtins.input", side_effect=["", "poweroff"]) as choice, \
                redirect_stdout(StringIO()), redirect_stderr(StringIO()):
            session = machine.return_value.__enter__.return_value
            session.finished.return_value = False
            window.return_value.__enter__.return_value = (Mock(), Mock())
            interactive.run(Path("test"), ["-display", "gtk"], Path("presenter"))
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
            manifest.write_text('{}')
            with self.assertRaisesRegex(ValueError, "wrong MVP display"):
                mvp_vm.run(folder, "tcg")
            mvp_vm.run(folder, "tcg", bochs=True)
            baseline = start.call_args.args[0]
            self.assertIn(mvp_vm.BOCHS, baseline)
            self.assertNotIn("-display", baseline)
            manifest.write_text('{"display":"virtio-gpu-2d"}')
            with self.assertRaisesRegex(ValueError, "wrong MVP display"):
                mvp_vm.run(folder, "tcg", bochs=True)
            mvp_vm.run(folder, "tcg")
            candidate = start.call_args.args[0]
            self.assertEqual(candidate[-2:], ["-display", "gtk,gl=off,show-menubar=off,zoom-to-fit=off"])
            baseline[baseline.index(mvp_vm.BOCHS)] = virtio_grid.GPU
            self.assertEqual([candidate[0], *self.without_channel(candidate[1:-2])], baseline)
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
            (Path(tmp) / "mounts.json").write_text('{"display":"virtio-gpu-2d"}')
            shutil.copyfile("tools/mvp_vm.py", launcher)
            with patch.dict(os.environ, OVMF=str(launcher)), patch.object(sys, "argv", ["run.py", "--frontend", "gtk"]), \
                    patch("os.open", return_value=1234), patch("os.close"), \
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
            (Path(tmp) / "mounts.json").write_text('{"display":"virtio-gpu-2d"}')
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
            (folder / "mounts.json").write_text('{"display":"virtio-gpu-2d"}')
            presenter = folder / "presenter-interactive"
            presenter.touch(mode=0o700)
            with patch.object(mvp_vm, "__file__", str(folder / "run.py")):
                mvp_vm.run(folder, "kvm")
            profile = mvp_vm.flags("kvm", paired=True)
            vulkan.assert_called_once()
            workspace, args, binary = vulkan.call_args.args
            self.assertEqual((workspace, self.without_channel(args), binary), (folder, profile, presenter))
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
            self.assertEqual(self.without_channel(gtk.call_args.args[0][1:]), profile)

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
        handled = {*mvp_vm.PROGRESS, *mvp_vm.FAILURES, *mvp_vm.STORAGE_NOTICES, mvp_vm.INTERACTIVE, 0xc1, 0xc4}
        self.assertEqual([n for n, code in codes.items() if code not in handled], [])
        self.assertEqual((codes["Storage_Memory"], codes["Startup_Memory"]), (0xcd, 0xce))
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
