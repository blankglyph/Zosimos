"""Cold-boot one disposable image pair on changed Q35 machines and back on the original."""
import argparse
from hashlib import sha256
import os
from pathlib import Path
import subprocess
import tempfile
from typing import NamedTuple

from bundle import BUILD
from mvp import prepare_workspace
from mvp_vm import flags
from test import recorded_drive
from test_display import monitor, verify_accel
from test_grid import Grid
from volume import Volume


class Machine(NamedTuple):
    memory: int = 2  # GiB
    avx2: bool = True
    nvme: bool = False
    move_boot: bool = False


A = Machine()
B = Machine(memory=1, avx2=False, nvme=True, move_boot=True)

# Each boot has a name for its folder, log and captures, a machine and
# the note it saves. The next boot must read that note.
ROUND_TRIP = (("a", A, "first"), ("b", B, "second"), ("return", A, "third"))

# Change one thing at a time and return to A after each, so a failure
# belongs to a single change or to undoing it.
MATRIX = (
    ("matrix-1-a", A, "first"),
    ("matrix-2-ram", A._replace(memory=1), "second"),
    ("matrix-3-a", A, "third"),
    ("matrix-4-cpu", A._replace(avx2=False), "fourth"),
    ("matrix-5-a", A, "fifth"),
    ("matrix-6-storage", A._replace(nvme=True), "sixth"),
    ("matrix-7-a", A, "seventh"),
)

# Where QMP must find the boot controller. The launcher leaves the slot to
# QEMU, which picks the first free one. This only checks the fixture. A slot
# never shows which disk the system may trust.
BASELINE, RELOCATED = "00:01.0", "00:0c.0"


def profile(machine):
    # A keeps the launcher's arguments untouched.
    args = flags("tcg", paired=True, headless=True)
    if machine.memory != A.memory:
        args[args.index("-m")+1] = f"{machine.memory}G"
    if not machine.avx2:
        args[args.index("-cpu")+1] = "max,avx2=off"
    if machine.nvme:
        # The guest still requires the data controller in slot 5. Change
        # only its transport.
        data = args.index("virtio-blk-pci,disable-legacy=on,drive=data0,addr=05.0")
        args[data] = "nvme,drive=data0,addr=05.0"
    if machine.move_boot:
        # Put the read-only boot device in a new slot.
        boot = args.index("readonly=on,format=raw,if=virtio,file=boot.img")
        args[boot] = "readonly=on,format=raw,if=none,id=system,file=boot.img"
        args.extend(["-device", "virtio-blk-pci,drive=system,addr=0c.0,bootindex=1"])
    return args


def boot_placement(execute):
    # Start from the image, never from an expected slot or whatever is left
    # after the data controller. Then find the same function on the PCI bus.
    paths = [b.get("qdev") for b in execute("query-block") if b.get("inserted", {}).get("file") == "boot.img"]
    assert len(paths) == 1 and paths[0], f"expected one controller for boot.img, found {paths}"
    path = paths[0].removesuffix("/virtio-backend")
    parent = execute("qom-get", path=path, property="parent_bus")
    assert parent.endswith("/pcie.0"), f"expected the boot controller on the root bus, found {parent}"
    address = divmod(execute("qom-get", path=path, property="addr"), 8)
    found = [f"{b['bus']:02x}:{d['slot']:02x}.{d['function']}" for b in execute("query-pci") for d in b["devices"]
             if (d["slot"], d["function"]) == address
             and d["id"]["vendor"] == 0x1af4 and d["id"]["device"] in (0x1001, 0x1042)]
    assert len(found) == 1, f"expected one Virtio block function at {address} for boot.img, found {found}"
    return found[0]


def verify_machine(execute, machine):
    verify_accel(execute, "tcg")
    memory = execute("query-memory-size-summary")["base-memory"]
    cpu, = execute("query-cpus-fast")
    avx2 = execute("qom-get", path=cpu["qom-path"], property="avx2")
    bus = next(b for b in execute("query-pci") if b["bus"] == 0)
    data = next(d for d in bus["devices"] if d["slot"] == 5 and d["function"] == 0)
    controller = data["id"]["vendor"], data["id"]["device"]
    placement = boot_placement(execute)
    print(f"RAM {memory >> 20} MiB, AVX2 {avx2}, data {controller[0]:04x}:{controller[1]:04x}, boot {placement}", flush=True)
    assert memory == machine.memory << 30
    assert avx2 == machine.avx2
    assert controller == ((0x1b36, 0x0010) if machine.nvme else (0x1af4, 0x1042))
    expected = RELOCATED if machine.move_boot else BASELINE
    assert placement == expected, f"boot controller placement expected {expected}, observed {placement}"


def exercise(folder, name, machine, previous, value, revision):
    events = []
    with monitor(events=events) as (qmp, execute), (BUILD/f"move-{name}.log").open("wb") as log:
        cmd = [os.environ["QEMU"], *recorded_drive(profile(machine), folder/"boot.img"), *qmp]
        with subprocess.Popen(cmd, cwd=folder, stdout=log, stderr=subprocess.STDOUT) as vm:
            try:
                grid = Grid(execute, f"move-{name}")
                verify_machine(execute, machine)
                if previous is None:
                    grid.submit("install", "install @downloads/greet.pkg", "Checking package... Ctrl+C to stop.",
                                "Installed. Use apps to check the build.")
                else:
                    grid.submit("read", "read @projects/note", previous)
                grid.submit("run", "greet", "Hello from a local application!")
                grid.submit("write", f"write @projects/note {value}", f"saved revision {revision} (durable)")
                grid.type("shutdown\n")
                status = vm.wait(timeout=15)
                assert status == 0, status
            finally:
                if vm.poll() is None:
                    vm.kill()
    assert any(e["event"] == "SHUTDOWN" and e["data"]["reason"] == "guest-shutdown" for e in events)


def move_pair(boots):
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        source = Path(tmp)
        prepare_workspace(source, paired=True)
        boot, disk = source/"boot.img", source/"volume-0.img"
        boot_hash = sha256(boot.read_bytes()).hexdigest()
        initial = Volume(disk)
        package_hash = sha256(initial.read("downloads/greet.pkg")).digest()
        assert not initial.read_registrations()
        print(f"Boot SHA-256 {boot_hash}, volume {initial.identity}", flush=True)
        origin = "new"
        previous = registration = note_id = None
        for revision, (name, machine, value) in enumerate(boots, 1):
            print(f"Boot {revision}/{len(boots)}, {origin} -> {name}", flush=True)
            # Move only the two images. No launcher manifest, persistent
            # firmware variables, rebuilt boot archive or host-side import.
            dest = source/name
            dest.mkdir()
            boot = boot.rename(dest/boot.name)
            disk = disk.rename(dest/disk.name)
            exercise(dest, name, machine, previous, value, revision)
            assert sha256(boot.read_bytes()).hexdigest() == boot_hash
            saved = Volume(disk)
            saved.verify()
            assert saved.identity == initial.identity and saved.read("projects/note") == value.encode()
            current_id = saved.paths["projects/note"]
            assert note_id is None or current_id == note_id
            current, = saved.read_registrations().values()
            assert current.command == b"greet" and current.digest == package_hash
            assert registration is None or current == registration
            origin, previous, registration, note_id = name, value, current, current_id
            print(f"PASS {name} cold boot, application, revision {revision} and shutdown", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--matrix", action="store_true",
                        help="change RAM, AVX2 and the data controller one at a time over seven boots")
    args = parser.parse_args()
    if not __debug__:
        raise SystemExit("Run the hardware move tests with Python assertions enabled")
    move_pair(MATRIX if args.matrix else ROUND_TRIP)
