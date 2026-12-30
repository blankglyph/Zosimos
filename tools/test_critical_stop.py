"""Check status/diagnostic ordering with controlled init variants and the shipped kernel."""
from contextlib import chdir
from hashlib import sha256
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time

from bundle import BUILD
from mvp import PAIRED_BUILD, prepare_workspace
from mvp_vm import ESSENTIAL, INTERACTIVE, flags
from test import recorded_drive
from test_display import monitor


def prepare(root, fault):
    # Reuse every paired binary except init. No trigger in the production sources.
    (root/"user").mkdir()
    for name in ("Makefile", "tools", "shared", "arch"):
        (root/name).symlink_to(Path(name).resolve())
    for role in Path("user").iterdir():
        if role.name != "init":
            (root/role).symlink_to(role.resolve())
    shutil.copytree("user/init", root/"user/init")
    desktop = root/"user/init/desktop.odin"
    text = desktop.read_text()
    anchor = "\tfinish_startup(.Interactive)\n\treturn 0"
    assert text.count(anchor) == 1
    if fault:
        text = text.replace('import "os:abi"', 'import "base:intrinsics"\nimport "os:abi"')
    trigger = "intrinsics.trap()" if fault else "rt.exit(1)"
    desktop.write_text(text.replace(anchor, "\tfinish_startup(.Interactive)\n\t"+trigger))
    (root/PAIRED_BUILD).mkdir(parents=True)
    for path in PAIRED_BUILD.iterdir():
        if path.name in ("BOOTX64.EFI", "greet.pkg") or path.suffix == ".elf" and path.name != "init.elf":
            (root/path).symlink_to(path.resolve())
    subprocess.run(["make", "-j1", "MVP_BUILD=paired", PAIRED_BUILD/"init.elf"], cwd=root, check=True)
    folder = root/"guest"
    folder.mkdir()
    with chdir(root):
        prepare_workspace(folder, paired=True)
    return folder


def check(fault):
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, monitor() as (qmp, execute):
        folder = prepare(Path(tmp).resolve(), fault)
        # One byte stream records both ports in guest write order.
        out = folder/"ports"
        profile = recorded_drive(flags("tcg", paired=True, headless=True), folder/"boot.img")
        cmd = [os.environ["QEMU"], *profile, *qmp, "-chardev", "file,id=both,mux=on,path=ports",
               "-device", "isa-serial,chardev=both,iobase=0x3f8,irq=4",
               "-device", "isa-debugcon,chardev=both,iobase=0xe9"]
        with subprocess.Popen(cmd, cwd=folder) as vm:
            try:
                execute("qmp_capabilities")
                end = time.monotonic()+20
                while True:
                    if out.exists() and b"essential service failed: init\r\n" in out.read_bytes():
                        if "HLT=1" in execute("human-monitor-command", **{"command-line": "info registers"}):
                            break
                    assert vm.poll() is None and time.monotonic() < end, "missing critical stop"
                    time.sleep(.05)
                execute("quit")
                assert vm.wait(timeout=5) == 0
            finally:
                if vm.poll() is None:
                    vm.kill()
        data = out.read_bytes()
        prompt = bytes([INTERACTIVE])
        cause = bytes([ESSENTIAL])
        assert data.count(prompt) == data.count(cause) == 1, data[-256:]
        result = data.partition(prompt)[2]
        details = rb"user exception vector=0000000000000006 rip=[0-9a-f]{16} error=0000000000000000\r\n" if fault else b""
        assert re.fullmatch(cause+details+b"essential service failed: init\r\n", result), result
        print("PASS critical", "fault" if fault else "exit", "status precedes diagnostics", result)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with assertions enabled")
    print("Paired kernel", sha256((PAIRED_BUILD/"kernel.elf").read_bytes()).hexdigest())
    check(False)
    check(True)
