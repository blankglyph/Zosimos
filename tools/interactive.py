"""Vulkan host window and VM lifecycle shared by the kit and source launcher."""
from array import array
from contextlib import contextmanager
import json
import os
from pathlib import Path
import select
import socket
import subprocess
import sys
import tempfile
import time

DISPLAY = ["-display", "dbus,p2p=on,gl=off", "-qmp", "unix:present-control,server=on,wait=off"]


@contextmanager
def display_monitor(folder):
    with socket.socket(socket.AF_UNIX) as control:
        control.settimeout(5)
        control.connect(str(folder/"present-control"))
        with control.makefile("rb") as replies:
            if "QMP" not in json.loads(replies.readline()):
                raise AssertionError("missing presenter monitor greeting")

            def command(name, fd=None, **args):
                wire = (json.dumps(dict(execute=name, arguments=args))+"\n").encode()
                rights = [] if fd is None else [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array("i", [fd]))]
                if control.sendmsg([wire], rights) != len(wire):
                    raise AssertionError("short monitor write")
                while True:
                    response = json.loads(replies.readline())
                    if "event" not in response:
                        if "return" not in response:
                            raise AssertionError(response)
                        return
            command("qmp_capabilities")
            yield command


def attach(folder, peer):
    # Only the display peer goes to the UI. The launcher owns QMP.
    with display_monitor(folder) as command:
        command("getfd", peer.fileno(), fdname="display")
        command("add_client", protocol="@dbus-display", fdname="display")


def status(ui, expected, timeout=10):
    if select.select([ui.stdout], [], [], timeout)[0]:
        line = ui.stdout.readline().decode().split()
        if line and line[0] == expected:
            return line[1:]
    raise RuntimeError(f"presenter did not report {expected}")


@contextmanager
def window(binary, *, test=False, records=None, log=None):
    # Check the host and create the surface before allowing any guest work.
    # stdout carries only lifecycle events. No benchmark traces in a session.
    cmd = [binary]
    fds = ()
    if records:
        fds = (records.fileno(),)
        cmd.extend(["--measure", str(fds[0])])
    elif test:
        cmd.append("--test-input")
    local, peer = socket.socketpair()
    with local, peer:
        with subprocess.Popen(cmd, stdin=local, stdout=subprocess.PIPE, stderr=log, pass_fds=fds, bufsize=0) as ui:
            local.close()
            try:
                xid, = status(ui, "WINDOW")
                ui.xid = int(xid)
                yield ui, peer
            finally:
                if ui.poll() is None:
                    ui.kill()


class Session:
    def __init__(self, vm, control):
        self.vm = vm
        self.control = control

    def connect(self, ui, peer):
        deadline = time.monotonic()+5
        while True:
            try:
                attach(self.control, peer)
                break
            except (FileNotFoundError, ConnectionRefusedError):
                if self.vm.poll() is not None or time.monotonic() >= deadline:
                    raise
                time.sleep(.02)
        peer.close()
        status(ui, "CONNECTED")
        with display_monitor(self.control) as command:
            command("cont")

    def park(self):
        with display_monitor(self.control) as command:
            command("stop")

    def finished(self, ui):
        # A peer disconnect and clean guest power-off can race. Only a
        # guest exit ends the session. Never relaunch a powered-off VM.
        try:
            result = self.vm.wait(timeout=.25)
        except subprocess.TimeoutExpired:
            self.park()
            return False
        if result:
            raise subprocess.CalledProcessError(result, self.vm.args)
        return True


@contextmanager
def machine(folder, profile, extra=(), keep=()):
    # Keep the privileged socket out of the workspace, even when its parent
    # is shared. The presenter receives only the private display endpoint.
    with tempfile.TemporaryDirectory(prefix="zosimos-") as directory:
        control = Path(directory).resolve()
        profile = profile.copy()
        i = profile.index("-display")
        profile[i:i+2] = [*DISPLAY[:3], f"unix:{control}/present-control,server=on,wait=off"]
        cmd = [os.environ.get("QEMU", "qemu-system-x86_64"), *profile, "-S", *extra]
        with subprocess.Popen(cmd, cwd=folder, pass_fds=keep) as vm:
            try:
                yield Session(vm, control)
            finally:
                if vm.poll() is None:
                    print("Stopping QEMU without guest shutdown. Unsaved work can be lost.", file=sys.stderr)
                    vm.terminate()
                    try:
                        vm.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        vm.kill()


def run(folder, profile, binary, keep=()):
    """Return true after a successful QEMU exit and false after a forced power-off."""
    print("Zosimos · paired Vulkan · type shutdown in the guest to exit safely", flush=True)
    with machine(folder, profile, keep=keep) as session:
        retries = 0
        while True:
            try:
                with window(binary) as (ui, peer):
                    session.connect(ui, peer)
                    ui.wait()
                    if session.finished(ui):
                        return True
            except (RuntimeError, OSError, AssertionError) as exc:
                if not retries or session.vm.poll() is not None:
                    raise
                print(f"Display reconnect failed: {exc}", file=sys.stderr)
            if retries:
                print("VM paused. A forced power-off loses unsaved work.", file=sys.stderr)
                while True:
                    action = input("Press Enter to reconnect or type poweroff to force exit: ")
                    if action == "poweroff":
                        return False
                    if not action:
                        break
            else:
                print("Presenter disconnected. Reconnecting to the paused VM.", file=sys.stderr)
            retries += 1
