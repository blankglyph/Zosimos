"""Host window and VM lifecycle shared by the kit and source launcher."""
from array import array
from contextlib import ExitStack, contextmanager
import json
import os
from pathlib import Path
import select
import socket
import subprocess
import sys
import tempfile
import threading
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
                        return response["return"]
            command("qmp_capabilities")
            yield command


def keyboard(args, *, cwd, pass_fds, watch):
    """The stock GTK widget delivers keys directly. Pause only this VM on an unexpected boot."""
    with tempfile.TemporaryDirectory(prefix="zosimos-") as directory:
        control = Path(directory).resolve()
        endpoint = str(control/"present-control").replace(",", ",,")
        cmd = [*args, "-qmp", f"unix:{endpoint},server=on,wait=off"]
        # Boot reports arrive on a separate thread. Install the callback
        # before spawn and publish the child before trying to stop it.
        starting = threading.Lock()
        vm = None

        def pause():
            with starting:
                if vm is None or vm.poll() is not None:
                    return
                try:
                    with display_monitor(control) as command:
                        command("stop")
                        if command("query-status")["status"] != "paused":
                            raise RuntimeError("VM did not pause")
                except (OSError, ValueError, KeyError, TypeError, AssertionError, RuntimeError):
                    # Never leave a usable keyboard on a failed pause.
                    vm.kill()

        with starting:
            watch.pause_keyboard_vm = pause
            vm = subprocess.Popen(cmd, cwd=cwd, pass_fds=pass_fds)
        with vm:
            try:
                status = vm.wait()
            except BaseException:
                vm.kill()
                raise
            if status:
                raise subprocess.CalledProcessError(status, cmd)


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


def notice_device(fd):
    return ["-chardev", f"socket,id=transition,fd={fd}",
            "-device", "isa-serial,chardev=transition,iobase=0x2f8,irq=3"]


class WindowLink:
    """One outstanding cancellation or capacity check, sequenced here."""
    def __init__(self, channel):
        self.channel = channel
        self.channel.settimeout(3)
        self.pending = None
        self.retired = None
        self.replacing = False
        self.sequence = 0
        self.started = False
        self.prefix = 0

    def drain_startup(self):
        # Each firmware character can consume a whole socket buffer on
        # KVM. Drain while idle too, before the next prompt can be drawn.
        # A reply always belongs to complete(), never this prefix reader.
        if self.pending is not None:
            raise OSError("window reply still pending")
        data = self.channel.recv(8192-self.prefix)
        if not data:
            raise OSError("guest window link closed")
        self.started = data.endswith(b"\xf4")
        mark = data.rfind(b"\xf4")
        self.prefix = len(data)-mark-1 if mark >= 0 else self.prefix+len(data)
        if self.prefix >= 8192:
            raise OSError("missing guest window link")

    def startup(self):
        # COM2 carries OVMF text before the guest takes over, also on a
        # reboot. No request is outstanding while reading that prefix.
        if self.started and not select.select([self.channel], [], [], 0)[0]:
            return
        deadline = time.monotonic()+3
        while time.monotonic() < deadline:
            self.drain_startup()
            if self.started:
                return
        raise OSError("missing guest window link")

    def complete(self):
        if self.pending is not None:
            expected = self.pending[0]
            response = self.channel.recv(1)
            if expected in (0xe0, 0xe8, 0xec):
                # Only an explicit grant can start or extend confinement.
                valid = (expected | 0x10, expected)
            else:
                valid = (expected, expected+32, expected+64) if expected & 3 == 0 else (expected,)
            if not response or response[0] not in valid:
                raise OSError("lost input acknowledgement")
            self.pending = None
            return valid.index(response[0])

    def cancel(self, kind):
        # A late acknowledgement belongs only to its original window.
        self.complete()
        self.startup()
        self.sequence = (self.sequence+1) % 16
        # Keep replies distinct from ASCII console text and the marker.
        if kind in (6, 7):
            request = 0xe0 if kind == 6 else 0xe8 | ((self.sequence & 1) << 2)
        elif kind in (4, 5):
            # Probes use low bits 00. Bit 2 selects the pointer. A busy
            # or unavailable answer keeps every source and sequence bit.
            request = 0x80 | ((self.sequence & 3) << 3) | ((kind-4) << 2)
        elif kind in (1, 2, 3, 0x42):
            request = 0x80 | (self.sequence << 2) | kind
        else:
            raise OSError("invalid window notification")
        self.pending = bytes([request])
        self.channel.sendall(self.pending)
        return self.complete()

    def release_display(self):
        # Only after an acknowledged reset or after the VM has exited.
        if self.retired is not None:
            self.retired.close()
            self.retired = None

    def finish_reset(self):
        if self.retired is not None:
            try:
                self.cancel(3)  # complete() consumes any old answer first.
            except OSError:
                return  # Keep the handle, including across stop/cont.
            self.release_display()

    def relay(self, client, display):
        # A replacement cannot own any input until its first reset succeeds.
        # Keep at most one previous owner, even across failed replacements.
        with client, ExitStack() as current:
            current.enter_context(display)
            active = False
            try:
                while True:
                    ready, _, _ = select.select([client, self.channel], [], [])
                    if self.channel in ready:
                        if self.pending is None:
                            self.drain_startup()
                        else:
                            self.complete()  # Discard a late result, never a new grant.
                        if client not in ready and self.started and self.retired is not None:
                            self.cancel(3)
                            self.release_display()
                    if client not in ready:
                        continue
                    message = client.recv(1)
                    if not message or (self.replacing and not active and message != b"\x03"):
                        break
                    status = self.cancel(message[0])
                    if not active:
                        self.release_display()
                        active = True
                    client.sendall(bytes([message[0] | status << 4]))
            except OSError:
                # Closing this window's private channel disarms it.
                pass
            finally:
                self.replacing = True
                if active:
                    self.retired = current.pop_all()
                    if self.pending is None:
                        self.finish_reset()


@contextmanager
def window(binary, *, test=False, records=None, log=None, session=None, relative=False):
    # Check the host and create the surface before allowing any guest work.
    # stdout carries only lifecycle events. No benchmark traces in a session.
    cmd = [binary]
    fds = ()
    if records:
        fds = (records.fileno(),)
        cmd.extend(["--measure", str(fds[0])])
    elif test:
        cmd.append("--test-input")
    if relative:
        print("Separate relative VM · F10 toggles mouse capture · F9 releases", flush=True)
        cmd.append("--relative")
    local, peer = socket.socketpair()
    client, server = socket.socketpair()
    with ExitStack() as owner, peer, client, server:
        owner.enter_context(local)
        if session:
            if session.watch is not None:
                output, terminal = session.watch.fileno(), session.watch.terminal.fileno()
                cmd.extend(["--stop-watch", str(terminal), "--output-watch", str(output)])
                fds += (output, terminal)
            cmd.extend(["--window-fd", str(client.fileno())])
            fds += (client.fileno(),)
        with subprocess.Popen(cmd, stdin=local, stdout=subprocess.PIPE, stderr=log, pass_fds=fds, bufsize=0) as ui:
            client.close()
            if session:
                session.relay = threading.Thread(target=session.link.relay, args=(server, local))
                session.relay.start()
                owner.pop_all()  # The relay now owns local beyond this window.
            else:
                local.close()
            try:
                xid, = status(ui, "WINDOW")
                ui.xid = int(xid)
                yield ui, peer
            finally:
                if ui.poll() is None:
                    ui.kill()
                if session:
                    session.relay.join()


class Session:
    def __init__(self, vm, control, channel=None):
        self.vm = vm
        self.control = control
        self.link = WindowLink(channel) if channel else None
        self.relay = None
        self.watch = None
        self._monitor = threading.Lock()
        self._starting = True
        self._parked = False
        self._listener = None

    def interrupted(self):
        return getattr(self.watch, "reason", None) is not None

    def output_stopped(self):
        return self.watch is not None and bool(select.select([self.watch], [], [], 0)[0])

    def connect(self, ui, peer):
        deadline = time.monotonic()+5
        while True:
            try:
                with self._monitor:
                    attach(self.control, peer)
                break
            except (FileNotFoundError, ConnectionRefusedError):
                if self.vm.poll() is not None or time.monotonic() >= deadline:
                    raise
                time.sleep(.02)
        peer.close()
        status(ui, "CONNECTED")
        self.resume()

    def resume(self):
        with self._monitor:
            if self.interrupted():
                return
            if self._starting:
                # Only the initial attach owns QEMU's -S startup stop.
                with display_monitor(self.control) as command:
                    command("cont")
                self._starting = False
            elif self._parked:
                self._resume()

    def _resume(self, *, warning=False):
        # The private monitor has one writer. A pre-existing stop, an
        # error or a shutdown never gives us permission to continue.
        with display_monitor(self.control) as command:
            state = command("query-status")
            if state["status"] == "paused" and not self.interrupted():
                command("cont")
                # The monitor accepted the continue. Any subsequent stop
                # belongs to someone else, even if the next query fails.
                self._parked = False
                if warning:
                    if command("query-status")["running"]:
                        print("Display stopped. Resumed the VM without input. Check saves after restart.",
                              file=sys.stderr, flush=True)
                    else:
                        print("Display stopped. The VM is not running. Check the launcher.", file=sys.stderr, flush=True)
            else:
                self._parked = False

    def _resume_on_warning(self):
        # Only display loss can justify unpausing a save without a window.
        if self.interrupted():
            return
        try:
            self._resume(warning=True)
        except (OSError, ValueError, AssertionError) as exc:
            print(f"Display stopped. Could not confirm VM resume: {exc}", file=sys.stderr, flush=True)

    def _late_warning(self, stop):
        # Observe the same persistent byte as the window. Do not consume
        # it or block the boot reader, which also handles disk requests.
        with os.fdopen(stop, "rb") as done:
            ready, _, _ = select.select([done, self.watch], [], [])
            with self._monitor:
                if done in ready or not self._parked or self.vm.poll() is not None:
                    return
                self._resume_on_warning()

    def stop_listener(self):
        if self._listener is not None:
            thread, cancel = self._listener
            with self._monitor:
                self._parked = False
                os.close(cancel)
            thread.join()
            self._listener = None

    def warning_state(self):
        if self.interrupted():
            return "Session interrupted. Check the launcher warning."
        with self._monitor:
            try:
                with display_monitor(self.control) as command:
                    state = command("query-status")
                if state["running"]:
                    return "Display stopped. VM still running."
                if state["status"] == "paused":
                    return "Display stopped. VM paused."
            except (OSError, ValueError, AssertionError):
                pass
            return "Display stopped. VM progress unknown."

    def park(self):
        with self._monitor:
            if self._parked or self.output_stopped():
                return
            with display_monitor(self.control) as command:
                if not command("query-status")["running"]:
                    return
                command("stop")
                self._parked = True
            if self.output_stopped():
                self._resume_on_warning()
            elif self.watch is not None and self._listener is None:
                # One sleeper at most, only after a reconnect pause. It
                # also covers a blocked prompt or failed window creation.
                stop, cancel = os.pipe()
                thread = threading.Thread(target=self._late_warning, args=(stop,))
                try:
                    thread.start()
                except RuntimeError:
                    os.close(stop)
                    os.close(cancel)
                    raise
                self._listener = thread, cancel

    def finished(self, ui):
        # A peer disconnect and clean guest power-off can race. Only a
        # guest exit ends the session. Never relaunch a powered-off VM.
        try:
            result = self.vm.wait(timeout=.25)
        except subprocess.TimeoutExpired:
            result = None
            if self.relay:
                self.relay.join()
                # One bounded attempt while the guest can still answer.
                if self.vm.poll() is None and not self.interrupted():
                    self.link.finish_reset()
                result = self.vm.poll()
            if result is None:
                self.park()
                return False
        if result:
            raise subprocess.CalledProcessError(result, self.vm.args)
        return True


@contextmanager
def machine(folder, profile, extra=(), keep=()):
    # Keep the privileged socket out of the workspace, even when its parent
    # is shared. The window gets the display endpoint and a private relay.
    channel, device = socket.socketpair()
    with channel, device, tempfile.TemporaryDirectory(prefix="zosimos-") as directory:
        control = Path(directory).resolve()
        profile = profile.copy()
        i = profile.index("-display")
        profile[i:i+2] = [*DISPLAY[:3], f"unix:{control}/present-control,server=on,wait=off"]
        cmd = [os.environ.get("QEMU", "qemu-system-x86_64"), *profile, "-S", *notice_device(device.fileno()), *extra]
        # Popen waits for exit before releasing a still-unacknowledged owner.
        with ExitStack() as cleanup, subprocess.Popen(cmd, cwd=folder, pass_fds=(*keep,device.fileno())) as vm:
            device.close()
            session = Session(vm, control, channel)
            cleanup.callback(session.link.release_display)
            try:
                yield session
            finally:
                session.stop_listener()
                if vm.poll() is None:
                    print("Stopping QEMU without guest shutdown. Unsaved work can be lost.", file=sys.stderr)
                    vm.terminate()
                    try:
                        vm.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        vm.kill()


def run(folder, profile, binary, keep=(), *, watch=None):
    """Return true after a successful QEMU exit and false after a forced power-off."""
    with machine(folder, profile, keep=keep) as session:
        session.watch = watch
        retries = 0
        while True:
            try:
                with window(binary, session=session) as (ui, peer):
                    session.connect(ui, peer)
                    # Only an explicit close on the stopped-session banner.
                    # A crashed presenter still gets a replacement window.
                    if ui.wait() == 42 and session.interrupted():
                        return False
                    if session.finished(ui):
                        return True
            except (RuntimeError, OSError, AssertionError) as exc:
                if not retries or session.vm.poll() is not None:
                    raise
                print(f"Display reconnect failed: {exc}", file=sys.stderr)
            lost = watch is not None and session.output_stopped()
            if retries:
                state = session.warning_state() if lost else "VM paused."
                print(state+" A forced power-off loses unsaved work.", file=sys.stderr)
                while True:
                    try:
                        action = input("Press Enter to reconnect or type poweroff to force exit: ")
                    except EOFError:
                        if session.interrupted():
                            raise RuntimeError("Session interrupted. Check saved work on the next start.")
                        if not session.output_stopped():
                            raise
                        return session.vm.wait() == 0
                    if action == "poweroff":
                        return False
                    if not action:
                        break
            else:
                print("Reopening the interrupted session warning." if lost and session.interrupted() else
                      "Reopening the display warning." if lost else
                      "Presenter disconnected. Reconnecting to the paused VM.", file=sys.stderr)
            retries += 1
