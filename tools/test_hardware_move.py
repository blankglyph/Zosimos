"""Cold-boot one disposable image pair on Q35 A, B and A again."""
from hashlib import sha256
import os
from pathlib import Path
import subprocess
import tempfile

from bundle import BUILD
from mvp import prepare_workspace
from mvp_vm import flags
from test_display import monitor, verify_accel
from test_grid import Grid
from volume import Volume


def profile(alternate):
    args = flags("tcg", paired=True, headless=True)
    if alternate:
        args[args.index("-m")+1] = "1G"
        args[args.index("-cpu")+1] = "max,avx2=off"
        # The guest still requires the data controller in slot 5. Change
        # its transport and put the read-only boot device in a new slot.
        data = args.index("virtio-blk-pci,disable-legacy=on,drive=data0,addr=05.0")
        args[data] = "nvme,drive=data0,serial=move-b,addr=05.0"
        boot = args.index("readonly=on,format=raw,if=virtio,file=boot.img")
        args[boot] = "readonly=on,format=raw,if=none,id=system,file=boot.img"
        args.extend(["-device", "virtio-blk-pci,drive=system,addr=0c.0,bootindex=1"])
    return args


def verify_machine(execute, alternate):
    verify_accel(execute, "tcg")
    memory = execute("query-memory-size-summary")["base-memory"]
    cpu, = execute("query-cpus-fast")
    avx2 = execute("qom-get", path=cpu["qom-path"], property="avx2")
    bus = next(b for b in execute("query-pci") if b["bus"] == 0)
    data = next(d for d in bus["devices"] if d["slot"] == 5 and d["function"] == 0)
    controller = data["id"]["vendor"], data["id"]["device"]
    assert memory == (1 if alternate else 2) << 30
    assert avx2 == (not alternate)
    assert controller == ((0x1b36, 0x0010) if alternate else (0x1af4, 0x1042))
    print(f"RAM {memory >> 20} MiB, AVX2 {avx2}, data {controller[0]:04x}:{controller[1]:04x}", flush=True)


def exercise(folder, name, previous, value, revision):
    alternate = name == "b"
    events = []
    with monitor(events=events) as (qmp, execute), (BUILD/f"move-{name}.log").open("wb") as log:
        cmd = [os.environ["QEMU"], *profile(alternate), *qmp]
        with subprocess.Popen(cmd, cwd=folder, stdout=log, stderr=subprocess.STDOUT) as vm:
            try:
                grid = Grid(execute, f"move-{name}")
                verify_machine(execute, alternate)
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


def round_trip():
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        source = Path(tmp)
        prepare_workspace(source, paired=True)
        boot, disk = source/"boot.img", source/"volume-0.img"
        boot_hash = sha256(boot.read_bytes()).hexdigest()
        initial = Volume(disk)
        package_hash = sha256(initial.read("downloads/greet.pkg")).digest()
        assert not initial.read_registrations()
        print(f"Boot SHA-256 {boot_hash}, volume {initial.identity}", flush=True)
        previous = registration = note_id = None
        for revision, (name, value) in enumerate((("a", "first"), ("b", "second"), ("return", "third")), 1):
            # Move only the two images. No launcher manifest, persistent
            # firmware variables, rebuilt boot archive or host-side import.
            dest = source/name
            dest.mkdir()
            boot = boot.rename(dest/boot.name)
            disk = disk.rename(dest/disk.name)
            exercise(dest, name, previous, value, revision)
            assert sha256(boot.read_bytes()).hexdigest() == boot_hash
            saved = Volume(disk)
            saved.verify()
            assert saved.identity == initial.identity and saved.read("projects/note") == value.encode()
            current_id = saved.paths["projects/note"]
            assert note_id is None or current_id == note_id
            current, = saved.read_registrations().values()
            assert current.command == b"greet" and current.digest == package_hash
            assert registration is None or current == registration
            previous, registration, note_id = value, current, current_id
            print(f"PASS {name} cold boot, application, revision {revision} and shutdown", flush=True)


if __name__ == "__main__":
    round_trip()
