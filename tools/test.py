"""Boot actual images, interact over COM1, and keep serial logs for diagnosis."""
import argparse
from contextlib import contextmanager
import os
from pathlib import Path
import re
import select
import shlex
import subprocess
import time

from regression_timeline import phase as report_phase
from bundle import BUILD, make_image


def recorded_serial(boot_image):
    serial, = set(re.findall(rb"ZOS-[0-9A-F]{16}", Path(boot_image).read_bytes()))
    return serial.decode()


def recorded_drive(args, boot_image):
    """Attach a fixture's data disk as the drive its boot image recorded.

    Only for disposable tests that move or copy images on purpose. A launcher
    must recognize the file with pairing.workspace before it assigns this serial.
    """
    serial = recorded_serial(boot_image)
    assert sum("drive=data0," in arg for arg in args) <= 1, args
    return [arg.replace("drive=data0,", f"drive=data0,serial={serial},") for arg in args]


class Serial:
    def __init__(self, process, log):
        self.process = process
        self.log = log
        self.pending = b""

    def expect(self, text, timeout=15):
        marker = text.encode()
        deadline = time.monotonic() + timeout
        while marker not in self.pending:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([self.process.stdout], [], [], remaining)[0]:
                raise AssertionError(f"timeout awaiting {marker!r} in {self.log.name}: {self.pending[-600:]!r}")
            chunk = os.read(self.process.stdout.fileno(), 4096)
            if not chunk:
                raise AssertionError(f"VM exited awaiting {marker!r}: {self.pending[-600:]!r}")
            self.log.write(chunk)
            self.pending += chunk
        before, _, self.pending = self.pending.partition(marker)
        return before

    def quiet(self):
        if self.pending or select.select([self.process.stdout], [], [], 0.4)[0]:
            raise AssertionError(f"unexpected activity after restart limit in {self.log.name}")

    def prompt(self):
        self.expect("Zosimos v0.1\r\nzosimos> ")

    def command(self, line, expected, *, echoed=None):
        raw = line if isinstance(line, bytes) else line.encode()
        self.process.stdin.write(raw + b"\r")
        self.process.stdin.flush()
        got = self.expect("zosimos> ")
        transcript = (raw if echoed is None else echoed.encode()) + b"\r\n" + expected.encode()
        if got != transcript:
            raise AssertionError(f"{line!r}: expected {transcript!r}, got {got!r}")


@contextmanager
def boot(name, image, devices=(), *, env=None, log_stderr=False, boot_slot=None):
    report_phase(name)
    drive = f"format=raw,readonly=on,if=virtio,file={image}"
    media = ["-drive", drive]
    if boot_slot is not None:
        media = ["-drive", f"format=raw,readonly=on,if=none,id=selected,file={image}",
                 "-device", f"virtio-blk-pci,disable-legacy=on,drive=selected,addr={boot_slot:02x}.0,bootindex=1"]
    cmd = [os.environ["QEMU"], *shlex.split(os.environ["QEMU_FLAGS"]), *devices, *media]
    with (BUILD / f"{name}.log").open("wb") as log, subprocess.Popen(
        cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env,
        stderr=log if log_stderr else subprocess.STDOUT
    ) as vm:
        try:
            yield Serial(vm, log)
        finally:
            vm.terminate()
            try:
                vm.wait(timeout=3)
            except subprocess.TimeoutExpired:
                vm.kill()
                vm.wait()
    print(f"PASS {name}", flush=True)


def main(*, local_timer=False):
    if not os.environ.get("OVMF") or not Path(os.environ["OVMF"]).is_file():
        raise SystemExit("Set OVMF to a combined x64 firmware file")
    variant = BUILD / "test.img"
    with boot("normal", BUILD / "zosimos.img") as serial:
        serial.expect("Zosimos kernel: firmware exited")
        if local_timer:
            # Without this setup the prompt can still answer while the clock is
            # stopped. The message confirms setup, not that time keeps advancing.
            startup = serial.expect("Zosimos kernel: starting init\r\n")
            if b"Zosimos kernel: Q35 local timer\r\n" not in startup:
                raise AssertionError("local timer setup was not confirmed before init started, so timeouts and "
                                     f"preemption may not work, see {serial.log.name}: {startup!r}")
        serial.prompt()
        serial.command("help", "help [command]   show usage\r\necho [words]     print words\r\n"
                       "ls @  collections  storage  bind  workspace\r\npwd  cd  ls  mkdir  info  read  write\r\n"
                       "edit  copy  move  remove  open\r\n")
        serial.command("help write", 'write path "text"\r\nCreate or replace a document.\r\n')
        serial.command("write note", 'write path "text"\r\nCreate or replace a document.\r\n')
        serial.command("help exit", "No help for that name. Try help.\r\n")
        serial.command("echo hello", "hello\r\n")
        serial.command("echo", "\r\n")
        serial.command("echo helo\x7flo", "hello\r\n", echoed="echo helo\b \blo")
        serial.command("  echo   a  b ", "a b\r\n")
        serial.command("   ", "")
        serial.command("unknown", "Unknown command. Type help for a list.\r\n")
        serial.command("init", "Unknown command. Type help for a list.\r\n")
        serial.command("echo " + "x"*251, "x"*251 + "\r\n")
        serial.command('echo "a   b" "" c', "a   b  c\r\n")
        serial.command(r'echo a\ b "x\"y"', 'a b x"y\r\n')
        serial.command('echo "incomplete', 'Close the double quote with ".\r\n')
        serial.command("echo 'incomplete", "Close the single quote with '.\r\n")
        serial.command("echo incomplete\\", "Trailing backslash. Use \\\\ to write one.\r\n")
        serial.command('""', "Use a command name of 1 to 255 bytes.\r\n")
        serial.command("x"*256, "Use a command name of 1 to 255 bytes.\r\n")
        serial.command("clear", "Use clear in a graphical grid shell.\r\n")
        serial.command("echo " + "x"*252, "Line too long. Use up to 256 characters.\r\n", echoed="echo " + "x"*251)
        serial.command("echo x\ty", "Unsupported input. Use printable ASCII.\r\n", echoed="echo x")
        # Send literal 0xff bytes. Neither the valid prefix nor the suffix may run.
        serial.command(b"echo prefix\xff\xffecho suffix", "Unsupported input. Use printable ASCII.\r\n",
                       echoed="echo prefix")
        serial.command("echo recovered", "recovered\r\n")
    programs = {name: name for name in ("init", "console", "shell", "echo")}
    diagnostics = dict(programs, probe="probe", fault="fault", spin="spin")
    diagnostics["argument probe"] = "probe"
    prefix = "x" * 254
    first, second = prefix + "A", prefix + "B"
    targets = {**diagnostics, "e": "echo", first: "probe", second: "alternate-probe"}
    make_image(variant, targets, labels={first: "shell", second: "shell"})
    with boot("isolation", variant) as serial:
        serial.prompt()
        # A one-byte selector leaves room for 127 one-byte words and a final space.
        serial.command("e " + "x " * 127, " ".join(["x"] * 127) + "\r\n")
        serial.command("probe", "access checks passed\r\n")
        serial.command(first, f"first: {first}\r\n")
        serial.command(second, f"second: {second}\r\n")
        for missing in (prefix, prefix[:99], "app.0", "apps", "shell", "console", "init"):
            serial.command(missing, "Unknown command. Type help for a list.\r\n")
        serial.command("""'argument probe' "" "a  b" 'say "hi"' ''""", "arguments preserved\r\n")
        for mode, code in (("negative", -6), ("denied", -2), ("minimum", -(1 << 63)), ("maximum", (1 << 63)-1)):
            serial.command(f"probe {mode}", f"command exited with code {code}\r\n")
        for target in ("kernel", "startup", "guard", "instruction"):
            serial.command(f"fault {target}", "Command faulted. Check for changes.\r\n")
            serial.command("echo alive", "alive\r\n")

    # Check the blocking deadline before scheduler stress. The spin workers
    # can switch at system calls even if timer interrupts never arrive.
    make_image(variant, dict(programs, shell="events", writer="events"))
    with boot("events", variant) as serial:
        serial.expect("wait snapshots and deadlines passed\r\nwaiting for input or exit\r\n")
        serial.expect("delayed writer\r\nexit collected before input\r\n")
        serial.expect("blocking read\r\ndelayed writer\r\n")
        serial.process.stdin.write(b"x")
        serial.process.stdin.flush()
        serial.expect("one byte consumed\r\nwaiting without a deadline\r\n")
        time.sleep(0.25)
        serial.process.stdin.write(b"y")
        serial.process.stdin.flush()
        serial.expect("idle clock advanced\r\n")

    make_image(variant, dict(diagnostics, init="test-init", console="quiet-console", shell="exercise", worker="exercise"))
    with boot("scheduler", variant) as serial:
        serial.expect("Zosimos kernel: starting init\r\n")
        if serial.expect("full diagnostic queue and retained service exits passed\r\n", timeout=10):
            raise AssertionError("diagnostic queue drained or silent child wrote output")
        serial.expect("private launch memory passed\r\n")
        serial.expect("arguments preserved\r\n255 arguments preserved\r\n")
        output = serial.expect("preemption passed\r\n")
        lines = output.splitlines()
        if (sorted(lines[:2]) != [b"spin A started", b"spin B started"] or
                sorted(lines[2:]) != [b"spin A finished", b"spin B finished"]):
            raise AssertionError(f"workers did not overlap: {lines!r}")
        serial.expect("ordinary reply at capacity\r\ncapacity recovered\r\n")
        cycles = serial.expect("64 cycles: frames and handles reclaimed\r\n")
        if cycles != b"cycle\r\n"*32:
            raise AssertionError(f"unexpected child output: {cycles!r}")
        serial.expect("structured completion passed\r\n")
        serial.expect("endpoint received\r\ncapability transfer and cleanup passed\r\n")
        data = serial.expect("\r\nnamed grants and fallible I/O passed\r\n")
        if data != b"z" * 700:
            raise AssertionError(f"unexpected large write: {data!r}")
        serial.expect("branch revocation and lifetime passed\r\n")
        leaked = serial.expect("explicit output passed\r\n")
        if leaked:
            raise AssertionError(f"unexpected console bytes during output tests: {leaked!r}")
        serial.expect("circular waits rejected\r\n")
        unexpected = serial.expect("object isolation and read-only access passed\r\n"
                                   "object delegation and revocation passed\r\n"
                                   "object reuse and fault cleanup passed\r\n")
        if unexpected:
            raise AssertionError(f"unexpected output during object tests: {unexpected!r}")
        serial.expect("oldest pending call passed\r\n")

    disabled = "init: shell restarts disabled\r\n"
    make_image(variant, dict(programs, init="recovery-init", shell="recovery-shell", survivor="recovery-shell"))
    with boot("recovery", variant) as serial:
        serial.prompt()
        serial.command("test-exit", "init: shell exited\r\nZosimos v0.1\r\n")
        serial.command("echo clean", "clean\r\n")
        # An existing worker launches and collects echo during the retry delay.
        worker = "worker alive\r\nworker done\r\n"
        for command, result in [("test-fault", "faulted"), ("test-error", "exited with error")]:
            serial.command(command, f"init: shell {result}\r\n" + worker + "Zosimos v0.1\r\n")
            serial.command("echo recovered", "recovered\r\n")
        serial.process.stdin.write(b"test-final\r")
        serial.process.stdin.flush()
        if serial.expect(disabled) != b"test-final\r\ninit: shell faulted\r\n":
            raise AssertionError("unexpected final shell completion")
        serial.process.stdin.write(b"x")
        serial.process.stdin.flush()
        if serial.expect(worker):
            raise AssertionError("unexpected activity before survivor reply")
        serial.quiet()

    make_image(variant, dict(init="recovery-init", console="console", shell="recovery-shell",
                             pressure="recovery-shell", park="recovery-shell", done="recovery-shell"))
    for mode in ("live", "exits"):
        with boot("recovery-capacity-"+mode, variant) as serial:
            serial.prompt()
            serial.command("test-"+mode, "init: shell faulted\r\nrecovery capacity protected\r\nZosimos v0.1\r\n")
            serial.command("", "")

    # Exercise every retry while the diagnostic reader never drains its grant.
    make_image(variant, dict(programs, console="quiet-console", shell="recovery-shell"))
    with boot("unread-reports", variant) as serial:
        serial.prompt()
        for _ in range(3):
            serial.command("test-exit", "Zosimos v0.1\r\n")
            serial.command("echo recovered", "recovered\r\n")

    # Check the production bound separately from the longer reclamation run.
    for name, init, shell, attempts in [
        ("crash-loop", "init", "fault", 4),
        ("missing-shell", "init", None, 4),
        ("shell-reclaim", "stress-init", "fault", 20),
    ]:
        roles = dict(init=init, console="console")
        if shell:
            roles["shell"] = shell
        make_image(variant, roles)
        with boot(name, variant) as serial:
            serial.expect("Zosimos kernel: starting init\r\n")
            line = b"init: shell faulted\r\n" if shell else b"init: shell start failed\r\n"
            output = serial.expect(disabled)
            if output != line * attempts:
                raise AssertionError(f"unexpected restart sequence: {output!r}")
            serial.quiet()

    for role in ("console", "init"):
        make_image(variant, {**programs, role: "fault"})
        with boot(f"fatal-{role}", variant) as serial:
            serial.expect("user exception vector=000000000000000e")
            serial.expect(f"essential service failed: {role}\r\n")
    for name, options, message in [
        ("missing", {"missing_kernel": True}, "missing or unreadable kernel"),
        ("corrupt", {"corrupt": True}, "damaged boot bundle"),
    ]:
        make_image(variant, {"init": "init"}, **options)
        with boot(name, variant) as serial:
            serial.expect(f"loader: {message}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--local-timer", action="store_true",
                        help="require the kernel to confirm its Q35 local timer on the first boot")
    main(**vars(parser.parse_args()))
