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
import socket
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
from test_fallback_retirement import Fallback, nibbles
from test_window_link import PauseTests, WindowLinkTests  # Run with both existing launcher suites.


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
    def test_capacity_status_cannot_acknowledge_a_different_request(self):
        guest, launcher = socket.socketpair()
        with guest, launcher:
            link = interactive.WindowLink(launcher)
            for expected, reply, status in ((0x88, 0x88, 0), (0x8c, 0xac, 1), (0x8c, 0xcc, 2)):
                link.pending = bytes([expected])
                guest.sendall(bytes([reply]))
                self.assertEqual(link.complete(), status)
            for expected, stale in ((0x8c, 0x88), (0x8c, 0x94), (0x8c, 0x8d), (0x8e, 0xae), (0x8c, 0xf4)):
                link.pending = bytes([expected])
                guest.sendall(bytes([stale]))
                with self.assertRaises(OSError):
                    link.complete()
                self.assertEqual(link.pending, bytes([expected]))

    def test_idle_reboots_drain_firmware_before_input(self):
        # Single-byte writes fill a small socket long before a new user
        # action. Confirm that the idle launcher keeps firmware moving.
        guest, launcher = socket.socketpair()
        window, relay = socket.socketpair()
        with guest, launcher, window, relay, open(os.devnull) as display:
            guest.settimeout(2)
            window.settimeout(2)
            link = interactive.WindowLink(launcher)
            drained = threading.Event()
            read = link.drain_startup

            def observe():
                read()
                if link.started:
                    drained.set()

            link.drain_startup = observe
            thread = threading.Thread(target=link.relay, args=(relay, display))
            thread.start()
            try:
                for _ in range(4):
                    drained.clear()
                    for _ in range(246):
                        guest.sendall(b"x")
                    guest.sendall(b"\xf4")
                    self.assertTrue(drained.wait(2), "firmware waited for user input")
                window.sendall(b"\x03")
                self.assertEqual(guest.recv(1), b"\x87")
                guest.sendall(b"\x87")
                self.assertEqual(window.recv(1), b"\x03")
                window.close()
                self.assertEqual(guest.recv(1), b"\x8b")
                guest.sendall(b"\x8b")
            finally:
                window.close()
                guest.close()
                thread.join(timeout=4)
            self.assertFalse(thread.is_alive())
            self.assertIsNone(link.pending)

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
                guest.write(b"\xd4\xb0\xb3\xb6\xba")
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
        frame = bytes([0xb0, 0xbd, 0xd0, 0xc4, 0xcf, 0xb0, 0xd5, 0xd0, 1, 2, 3, 0xce])
        unlock, stages, messages = Mock(), [], []
        unlock.answer.return_value = (None, release.REFUSED)
        with redirect_stderr(StringIO()) as said, mvp_vm.boot_channel(messages.append, observe=stages.append, unlock=unlock) as args:
            with open(args[1].split("path=")[1]+".out", "wb", buffering=0) as guest:
                data = nibbles(frame)
                for piece in (b"\xb0\xd8"+data[:5], data[5:9], data[9:]+b"\xb3\xd8"+data, b"\xd8"+data[:-1]):
                    guest.write(piece)
                    time.sleep(.05)
        # A cut-off request is never answered, and nothing inside one is a boot stage.
        self.assertEqual([call.args[0] for call in unlock.answer.call_args_list], [frame, frame])
        self.assertEqual(stages, [0xb0, 0xd8, 0xb3, 0xd8, 0xd8])
        self.assertEqual(said.getvalue().count("cannot unlock"), 2)
        self.assertEqual(messages, [None]*len(messages))

    def test_output_warning_is_for_one_vm_and_outside_disk_messages(self):
        stages, messages = [], []
        with mvp_vm.output_watch(stages) as (watch, observe), \
                mvp_vm.boot_channel(messages.append, observe=observe) as args:
            session = interactive.Session(Mock(), Path("test"))
            session.watch = watch
            with open(args[1].split("path=")[1]+".out", "wb", buffering=0) as guest:
                guest.write(b"\xb0\xba\xbd")
                end = time.monotonic()+2
                while mvp_vm.INTERACTIVE not in stages:
                    self.assertLess(time.monotonic(), end)
                    time.sleep(.005)
                self.assertFalse(session.output_stopped())
                guest.write(bytes([mvp_vm.OUTPUT_STOPPED]))
        self.assertEqual(messages, [mvp_vm.OUTPUT_WARNING])
        with mvp_vm.output_watch([]) as (watch, observe):
            session.watch = watch
            self.assertFalse(session.output_stopped())
            observe(mvp_vm.OUTPUT_STOPPED)
            for _ in range(2):
                self.assertTrue(session.output_stopped())
                session.park()  # No QMP connection, even on a second disconnect.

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
                with patch("interactive.keyboard", side_effect=died), self.assertRaises(expected):
                    mvp_vm.run(folder, "tcg", frontend="qemu-gtk")

    def test_an_offline_disk_gets_advice_that_can_work(self):
        def refused(args, **_):
            with open(args[args.index("-chardev")+1].split("path=")[1]+".out", "wb", buffering=0) as guest:
                guest.write(b"\xb0\xcf")

        whole = dict(serial="ZOS-0123456789ABCDEF", blocks=4096)
        for keys, old, advice in (((), False, "The record command above can change that."), (("serial", "blocks"), False, "type storage use"),
                                  (("serial",), False, "Restore mounts.json and pairing.json together"), ((), True, "make a converted copy. See docs/")):
            with self.subTest(keys, old=old), tempfile.TemporaryDirectory() as tmp, patch.object(mvp_vm, "firmware", return_value="OVMF.fd"), \
                    patch("interactive.keyboard", side_effect=refused), redirect_stdout(StringIO()), redirect_stderr(StringIO()) as said:
                folder = Path(tmp)
                workspace(folder, display="virtio-gpu-2d")
                state = json.loads((folder/"mounts.json").read_text())
                state["disks"] = [dict(kind="virtio", name="volume-0.img", id=1) | {k: whole[k] for k in keys}]
                (folder/"mounts.json").write_text(json.dumps(state))
                if not keys:
                    (folder/pairing.RECORD).unlink()
                if old:
                    (folder/"volume-0.img").write_bytes(pairing.OLD_MAGIC.ljust(8192, b"\0"))
                mvp_vm.run(folder, "tcg", frontend="qemu-gtk")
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
            command = monitor.return_value.__enter__.return_value
            command.side_effect = [{"running": True, "status": "running"}, {}]
            self.assertFalse(session.finished(Mock()))
            self.assertEqual([c.args for c in command.call_args_list], [("query-status",), ("stop",)])

    def test_persistent_display_is_bound_to_the_kit(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(mvp_vm, "firmware", return_value="OVMF.fd"), \
                patch("subprocess.run") as start, patch("interactive.keyboard") as keyboard_vm, redirect_stdout(StringIO()):
            folder = Path(tmp)
            manifest = folder / "mounts.json"
            workspace(folder)
            with self.assertRaisesRegex(ValueError, "wrong MVP display"):
                mvp_vm.run(folder, "tcg", frontend="qemu-gtk")
            mvp_vm.run(folder, "tcg", bochs=True)
            baseline = start.call_args.args[0]
            self.assertIn(mvp_vm.BOCHS, baseline)
            self.assertNotIn("-display", baseline)
            workspace(folder, display="virtio-gpu-2d")
            with self.assertRaisesRegex(ValueError, "wrong MVP display"):
                mvp_vm.run(folder, "tcg", bochs=True)
            mvp_vm.run(folder, "tcg", frontend="qemu-gtk")
            candidate = keyboard_vm.call_args.args[0]
            self.assertEqual(candidate[-2:], ["-display", "gtk,gl=off,show-menubar=off,zoom-to-fit=off"])
            baseline[baseline.index(mvp_vm.BOCHS)] = virtio_grid.GPU
            # The keyboard-only profile retains the marked standby keyboard.
            keyboard = baseline.index("virtio-keyboard-pci,disable-legacy=on,addr=09.0")
            baseline[keyboard+1:keyboard+1] = [
                "-device", "pcie-root-port,id=keys,port=71,slot=71,chassis=71,hotplug=off,addr=17.0",
                "-device", "virtio-keyboard-pci,disable-legacy=on,bus=keys,addr=00.0",
            ]
            self.assertEqual(plain([candidate[0], *self.without_channel(candidate[1:-2])]), plain(baseline))
            manifest.write_text('{"display":"unknown"}')
            with self.assertRaisesRegex(ValueError, "unknown MVP display"):
                mvp_vm.run(folder, "tcg", frontend="qemu-gtk")
            start.assert_called_once()
            keyboard_vm.assert_called_once()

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
            with patch.dict(os.environ, OVMF=str(launcher)), patch.object(sys, "argv", ["run.py", "--frontend", "qemu-gtk"]), \
                    patch("os.open", side_effect=without_kvm), \
                    patch("interactive.keyboard", side_effect=subprocess.CalledProcessError(1, "qemu")) as start, \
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
                    patch("interactive.keyboard") as start, redirect_stdout(StringIO()) as label:
                with patch.object(sys, "argv", ["run.py", "--accel", "auto"]), \
                        redirect_stderr(StringIO()), self.assertRaises(SystemExit):
                    runpy.run_path(str(launcher), run_name="__main__")
                with patch.object(sys, "argv", ["run.py", "--accel", "tcg", "--frontend", "qemu-gtk"]):
                    runpy.run_path(str(launcher), run_name="__main__")
                self.assertFalse(any(call.args[0] == "/dev/kvm" for call in device.call_args_list))
                start.assert_called_once()
                self.assertIn("tcg", start.call_args.args[0])
                self.assertIn("TCG/max", label.getvalue())

    def test_paired_gtk_owns_input_and_never_downgrades_on_error(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(mvp_vm, "firmware", return_value="OVMF.fd"), \
                patch("interactive.keyboard") as stock, patch("interactive.run", return_value=True) as launch:
            folder = Path(tmp)
            binary = folder / "presenter-gtk"
            workspace(folder, display="virtio-gpu-2d")
            with patch.object(mvp_vm, "__file__", str(folder / "run.py")):
                with self.assertRaisesRegex(RuntimeError, "--frontend qemu-gtk"):
                    mvp_vm.run(folder, "tcg")
                binary.touch(mode=0o700)
                for accel, frontend in (("tcg", None), ("kvm", "gtk")):
                    mvp_vm.run(folder, accel, frontend=frontend)
                    place, args, program, keep = launch.call_args.args
                    self.assertEqual((place, program), (folder, binary))
                    self.assertIn(accel, args)
                    self.assertEqual(sum(s.startswith("virtio-tablet-pci") for s in args), 2)
                    self.assertEqual(sum(s.startswith("virtio-keyboard-pci") for s in args), 2)
                    self.assertIn("pcie-root-port,id=pointing,port=70,slot=70,chassis=70,hotplug=off,addr=16.0", args)
                launch.side_effect = RuntimeError("no display")
                with self.assertRaisesRegex(RuntimeError, "--frontend qemu-gtk"):
                    mvp_vm.run(folder, "tcg")
            stock.assert_not_called()

    def test_kvm_defaults_to_the_kit_presenter_and_never_retries_as_gtk(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(mvp_vm, "firmware", return_value="OVMF.fd"), \
                patch("interactive.keyboard") as gtk, patch("interactive.run") as vulkan:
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
            mvp_vm.run(folder, "kvm", frontend="qemu-gtk")
            gtk.assert_called_once()
            # Nobody recorded this disk. Only then does the VM also get a way to unlock it.
            args = self.without_channel(gtk.call_args.args[0][1:])
            extra, args = args[:8], args[8:]
            self.assertEqual([re.sub("fd=[0-9]+", "fd=N", a) for a in extra],
                             ["-chardev", "socket,id=release,fd=N", "-qmp", "chardev:release", "-chardev", "socket,id=answer,fd=N",
                              "-device", "isa-serial,chardev=answer,iobase=0x2e8,irq=5"])
            self.assertEqual({int(re.search("fd=([0-9]+)", extra[i])[1]) for i in (1, 5)}, set(gtk.call_args.kwargs["pass_fds"][-2:]))
            self.assertEqual([re.sub("file=/proc/self/fd/[0-9]+,snapshot=on|serial=ZOS-[0-9A-F]+,", "", a) for a in args],
                             [a.replace("file=volume-0.img", "") for a in mvp_vm.flags("kvm", paired=True, pointing=False)])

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
        fields = (line.split("//")[0].strip() for line in source.splitlines())
        names = [field.split("=")[0].strip(" \t,") for field in fields if field]
        codes = {name: 0xb0+i for i, name in enumerate(names)}
        handled = {*mvp_vm.PROGRESS, *mvp_vm.FAILURES, *mvp_vm.STORAGE_NOTICES, mvp_vm.INTERACTIVE, 0xc1, 0xc4,
                   release.REQUEST, release.KEEP_REQUEST, *release.CLEAN, mvp_vm.OUTPUT_STOPPED,
                   *mvp_vm.STOP_CAUSES, *release.LEGACY_REQUESTS}
        self.assertEqual(codes["Output_Stopped"], mvp_vm.OUTPUT_STOPPED)
        # The answer goes the other way. No guest sends it on this port.
        self.assertEqual(codes.pop("Release_Answer"), release.ANSWERED)
        self.assertEqual((codes["Release_Disk"], codes["Keep_Disk"]), release.LEGACY_REQUESTS)
        self.assertEqual((codes["Kernel_Panic"], codes["Kernel_Exception"]), (mvp_vm.PANIC, mvp_vm.EXCEPTION))
        self.assertEqual((codes["Release_Nibbles"], codes["Keep_Nibbles"]), (release.REQUEST, release.KEEP_REQUEST))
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


class LaunchResults(unittest.TestCase):
    def test_custom_banner_does_not_decide_whether_the_application_runs(self):
        for program, title in (("presenter-gtk", "GTK"), ("presenter-interactive", "Vulkan")):
            for error in (None, "write", "flush"):
                with self.subTest(program=program, error=error), patch("interactive.machine") as machine, \
                        patch("interactive.window") as window:
                    out = Mock(wraps=StringIO())
                    if error:
                        getattr(out, error).side_effect = BrokenPipeError
                    session = machine.return_value.__enter__.return_value
                    session.finished.return_value = True
                    window.return_value.__enter__.return_value = (Mock(), Mock())
                    with redirect_stdout(out):
                        self.assertTrue(mvp_vm.launch(Path("."), "fixture", True, [], Path(program), ()))
                    self.assertEqual([c.args[0] for c in out.write.call_args_list if c.args[0] != "\n"],
                                     [f"Zosimos · paired {title} · type shutdown in the guest to exit safely"])
                    machine.assert_called_once()
                    session.finished.assert_called_once()

    def test_machine_failure_still_reaches_the_caller_with_broken_stdout(self):
        out = Mock()
        out.write.side_effect = BrokenPipeError
        with redirect_stdout(out), patch("interactive.machine", side_effect=OSError("machine refused")) as start, \
                self.assertRaisesRegex(RuntimeError, "machine refused"):
            mvp_vm.launch(Path("."), "fixture", True, [], Path("presenter-gtk"), ())
        start.assert_called_once()

    def test_failed_workspace_close_preserves_the_error_after_a_successful_exit(self):
        error = OSError(5, "test sync failure")
        with tempfile.TemporaryDirectory() as tmp, patch.object(mvp_vm, "firmware", return_value="OVMF.fd"), \
                patch.object(shutil, "which"), patch.object(mvp_vm, "launch", return_value=True) as launch, \
                patch.object(pairing.Workspace, "finish", side_effect=error) as finish:
            folder = Path(tmp)
            workspace(folder, display=mvp_vm.PAIRED)
            with self.assertRaisesRegex(OSError, "Zosimos ended.*test sync failure") as caught:
                mvp_vm.run(folder, "tcg", frontend="qemu-gtk")
            self.assertIs(caught.exception.__cause__, error)
            launch.assert_called_once()
            finish.assert_called_once()


class Notifications(unittest.TestCase):
    def setUp(self):
        self.dialog = self.enterContext(patch.object(subprocess, "Popen"))
        self.enterContext(patch.dict(os.environ, DISPLAY="fixture"))

    def deliver(self, *events, unlock=None):
        """A scripted boot stream. None is a startup timeout. The last read races VM exit."""
        stream, stop, stages = 10, 11, []
        ready = [([] if event is None else [stream], [], []) for event in events]
        ready[-1][0].append(stop)
        ready.append(([stop], [], []))
        data = [event for event in events if event is not None]
        with patch("select.select", side_effect=ready), patch("os.read", side_effect=data):
            mvp_vm.watch_boot(stream, stop, mvp_vm.show_notice, 30, stages.append, unlock, None)
        return bytes(stages)

    def test_every_torn_request_is_discarded_before_reporting_a_stop(self):
        for kind, size in release.SIZES.items():
            fields = nibbles(bytes(range(size)))
            for n in range(len(fields)):
                with self.subTest(kind=kind, n=n), redirect_stderr(StringIO()) as err:
                    self.dialog.side_effect = OSError("headless")
                    unlock = Mock()
                    stages = self.deliver(b"\xb0\xba\xbd"+bytes([kind])+fields[:n],
                                          b"\xd7"+fields[n:]+b"\xd3", unlock=unlock)
                    self.assertEqual(stages, b"\xb0\xba\xbd"+bytes([kind])+b"\xd7")
                    self.assertIn("fatal kernel exception", err.getvalue())
                    self.assertFalse(unlock.mock_calls)

    def test_legacy_and_malformed_frames_cannot_authorize_a_request(self):
        for prefix in (b"\xd0", b"\xd2", b"\xd8\x10", b"\xd9\x80"):
            with redirect_stderr(StringIO()):
                self.dialog.side_effect = OSError("headless")
                unlock = Mock()
                self.deliver(prefix+bytes(32), unlock=unlock)
                self.assertFalse(unlock.mock_calls)

    def test_specific_boot_diagnosis_survives_another_fault(self):
        self.dialog.side_effect = OSError("headless")
        for code in mvp_vm.STARTUP_HALTS:
            with redirect_stderr(StringIO()) as err:
                self.deliver(bytes([code, mvp_vm.PANIC, 0xb0]))
                self.assertIn(mvp_vm.FAILURES[code], err.getvalue())
                self.assertNotIn("kernel panic", err.getvalue())

    def test_normal_delivery_and_a_dismissed_dialog(self):
        dismissed, active = Mock(), Mock()
        dismissed.poll.return_value = 0
        active.poll.return_value = None
        self.dialog.side_effect = [dismissed, active]
        with redirect_stdout(StringIO()) as out, redirect_stderr(StringIO()) as err:
            self.assertEqual(self.deliver(b"\xb0\xba", None, b"\xbd\xd5"), b"\xb0\xba\xbd\xd5")
        self.assertEqual(out.getvalue(), "Zosimos confirmed the first focused prompt.\n")
        wait, loss = err.getvalue().splitlines()
        self.assertIn("first focused prompt", wait)
        self.assertEqual(loss, mvp_vm.OUTPUT_WARNING)
        self.assertEqual([c.args[0][-1] for c in self.dialog.call_args_list], [wait, loss])
        dismissed.kill.assert_not_called()
        active.kill.assert_called_once_with()
        active.wait.assert_called_once_with()

    def test_dialog_failure_keeps_the_terminal_and_later_dialog(self):
        active = Mock()
        active.poll.return_value = None
        self.dialog.side_effect = [OSError("no helper"), active]
        with redirect_stderr(StringIO()) as err:
            codes = b"\xb0\xba\xbe\xb0\xba\xbd\xd5\xd3"
            self.assertEqual(self.deliver(codes), codes)
        refusal, loss = err.getvalue().splitlines()
        self.assertIn(mvp_vm.FAILURES[0xbe], refusal)
        self.assertEqual(loss, mvp_vm.OUTPUT_WARNING)
        self.assertEqual([c.args[0][-1] for c in self.dialog.call_args_list], [refusal, loss])
        active.kill.assert_called_once_with()
        active.wait.assert_called_once_with()

    def test_unavailable_stderr_does_not_hide_loss_or_skip_cleanup(self):
        closed = StringIO()
        closed.close()
        broken = Mock()
        broken.write.side_effect = BrokenPipeError
        for sink in (broken, closed, None):
            with self.subTest(sink=sink), redirect_stderr(sink), redirect_stdout(StringIO()) as out:
                first, last = Mock(), Mock()
                first.poll.return_value = last.poll.return_value = None
                self.dialog.reset_mock()
                self.dialog.side_effect = [first, last]
                codes = b"\xb0\xc1\xb3\xb6\xcf\xc4\xba\xbd\xd5\xd3"
                self.assertEqual(self.deliver(None, codes), codes)
                self.assertEqual(out.getvalue(), "")
                wait, loss = self.dialog.call_args_list
                self.assertIn("waiting for startup confirmation", wait.args[0][-1])
                self.assertEqual(loss.args[0][-1], mvp_vm.OUTPUT_WARNING)
                for dialog in (first, last):
                    dialog.kill.assert_called_once_with()
                    dialog.wait.assert_called_once_with()

    def test_failed_flush_does_not_disable_later_output(self):
        with redirect_stderr(StringIO()) as err, patch.object(err, "flush", side_effect=[OSError(), None]) as flush:
            self.assertEqual(self.deliver(b"\xb0\xcf\xba\xbd\xd5"), b"\xb0\xcf\xba\xbd\xd5")
            self.assertEqual(flush.call_count, 2)
            self.assertIn("(CF)", err.getvalue())
            self.assertTrue(err.getvalue().endswith(mvp_vm.OUTPUT_WARNING+"\n"))
        self.assertEqual(self.dialog.call_args.args[0][-1], mvp_vm.OUTPUT_WARNING)

    def test_late_prompt_with_broken_stdout_still_reports_loss(self):
        out = Mock()
        out.flush.side_effect = BrokenPipeError
        with redirect_stdout(out), redirect_stderr(StringIO()) as err, patch.dict(os.environ, DISPLAY=""):
            self.assertEqual(self.deliver(b"\xb0\xba", None, b"\xbd\xd5\xd3"), b"\xb0\xba\xbd\xd5\xd3")
        out.write.assert_any_call("Zosimos confirmed the first focused prompt.")
        self.assertTrue(err.getvalue().endswith(mvp_vm.OUTPUT_WARNING+"\n"))
        self.dialog.assert_not_called()

    def test_no_destinations_still_drains_the_last_stage(self):
        self.dialog.side_effect = OSError("no helper")
        with redirect_stderr(None), redirect_stdout(None):
            self.assertEqual(self.deliver(b"\xb0\xba\xbd\xd5\xd3"), b"\xb0\xba\xbd\xd5\xd3")
        self.assertEqual(self.dialog.call_args.args[0][-1], mvp_vm.OUTPUT_WARNING)

    def test_storage_notices_cannot_interrupt_answers_or_the_last_stage(self):
        failed, drive, unlock = Mock(), Mock(image=Path("disk.img")), Mock(problem=None)
        failed.write.side_effect = OSError("no terminal")
        unlock.answer.return_value = drive, release.RELEASED
        unlock.answer_keep.return_value = drive, release.KEEP, release.DONE
        frame = release.FRAME.pack(1, 0, 0xd5bdd4d3)
        keep = release.KEEP_FRAME.pack(1, 0, 0xd5bdd4d3, release.KEEP)
        with redirect_stderr(failed):
            stages = self.deliver(b"\xb0\xba\xbd\xd8"+nibbles(frame), b"\xd9"+nibbles(keep)+b"\xd3", unlock=unlock)
        unlock.answer.assert_called_once_with(frame)
        unlock.answer_keep.assert_called_once_with(keep)
        self.assertEqual(stages, b"\xb0\xba\xbd\xd8\xd9\xd3")
        self.dialog.assert_not_called()

    def test_unavailable_stderr_cannot_change_a_disk_keep(self):
        failed, drive, unlock = Mock(), Mock(pending=True, state="released"), Mock()
        failed.write.side_effect = BrokenPipeError
        unlock.used.return_value = [drive]
        for clean, error in ((True, None), (False, None), (True, OSError("sync failed"))):
            with self.subTest(clean=clean, error=error), redirect_stderr(failed), patch("os.fsync", side_effect=error) as sync:
                disks = Mock()
                kept = mvp_vm.report_end(disks, unlock, True, clean, "guest-shutdown" if clean else "host-ui")
                sync.assert_called_once_with(drive.image.fd)
                self.assertEqual(kept, clean and error is None)
                if kept:
                    disks.keep.assert_called_once_with(drive.image)
                else:
                    disks.keep.assert_not_called()

    def test_broken_stdout_does_not_decide_launch_or_restart(self):
        out = Mock()
        out.write.side_effect = BrokenPipeError
        with redirect_stdout(out), patch.object(subprocess, "run") as start:
            mvp_vm.select_profile("tcg")
            self.assertTrue(mvp_vm.launch(Path("."), "fixture", True, [], None, ()))
        start.assert_called_once_with(["fixture"], cwd=Path("."), check=True, pass_fds=())
        with tempfile.TemporaryDirectory() as tmp, redirect_stdout(out), patch.object(shutil, "which"), \
                patch.object(mvp_vm, "firmware"), patch.object(mvp_vm, "session", side_effect=[mvp_vm.RESTARTED, None]) as vm:
            folder = Path(tmp)
            workspace(folder, display=mvp_vm.PAIRED)
            mvp_vm.run(folder, "tcg", frontend="qemu-gtk")
            self.assertEqual(vm.call_count, 2)
            out.write.assert_any_call(mvp_vm.RESTARTED)

    def test_disk_error_still_escapes_and_reaps_the_dialog(self):
        unlock = Mock()
        unlock.answer.side_effect = OSError("disk answer")
        dialog = self.dialog.return_value
        dialog.poll.return_value = None
        with redirect_stderr(StringIO()), self.assertRaisesRegex(OSError, "disk answer"):
            self.deliver(b"\xb0\xba\xbd\xd5\xd8"+bytes(2*release.FRAME.size), unlock=unlock)
        dialog.kill.assert_called_once_with()
        dialog.wait.assert_called_once_with()


if __name__ == "__main__":
    unittest.main()
