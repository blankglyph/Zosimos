"""Compare the guest's read-only PCI walk with QMP, independently of grants."""
from bundle import BUILD, make_image
from storage import GRID_DEVICES
from test import boot
from test_display import configure_q35, monitor, verify_screen
from test_pointer import KEYBOARD, key


def inventory(devices, parent=0):
    for dev in devices:
        address = 0x80000000 | dev["bus"] << 16 | dev["slot"] << 11 | dev["function"] << 8
        ident = dev["id"]["device"] << 16 | dev["id"]["vendor"]
        yield address, parent, ident, dev["class_info"]["class"]
        if "pci_bridge" in dev:
            yield from inventory(dev["pci_bridge"].get("devices", []), address)


def check(image, twin, matcher=None, stall=False, replacement=None, claim=False, resource=None):
    devices = KEYBOARD + [
        "-device", "pcie-root-port,id=p1,chassis=1,slot=3,addr=03.0",
        "-device", "virtio-tablet-pci,disable-legacy=on,bus=p1,addr=00.0",
        "-device", "pci-testdev,addr=0c.0",
    ]
    if twin:
        devices += ["-device", "virtio-tablet-pci,disable-legacy=on,addr=0b.0"]
    name = "pci-twins" if twin else "pci-behind-bridge"
    if matcher:
        name = "pci-stalled-activation" if stall else f"pci-{matcher}"
    if replacement:
        name = f"pci-replace-{replacement}"
    if resource:
        name = f"pci-{resource}"
    if claim:
        name = "pci-claim"
        devices += GRID_DEVICES[:2]  # Pixel-only Bochs display.
    with monitor() as (flags, execute), boot(name, image, devices + flags) as serial:
        execute("qmp_capabilities")
        serial.expect("Zosimos kernel: firmware exited")
        lines = serial.expect("PCI complete\r\n").splitlines()
        seen = sorted(tuple(map(int, line.split()[1:])) for line in lines if line.startswith(b"PCI "))
        root, = execute("query-pci")
        expected = sorted(inventory(root["devices"]))
        if seen != expected:
            raise AssertionError(f"guest {seen} != QMP {expected}")
        tablets = [row for row in expected if row[2:] == (0x10521af4, 0x0980)]
        if len(tablets) != 1 + twin or sum(row[1] != 0 for row in tablets) != 1:
            raise AssertionError(f"wrong test topology {tablets}")
        # A discovered device outside the existing grant is still unavailable.
        # A missing observation, tie, wrong reply or timeout must prevent
        # even the request. A later lifetime change is the kernel's check.
        selected = twin and matcher in (None, "matcher")
        prepared = selected and replacement != "pointer" and resource != "budget"
        live = prepared and not stall and not claim
        before = serial.expect("pointer absolute\r\n" if live else "pointer absent\r\n")
        if claim and before.count(b"boot display attached\r\n") != 2:
            raise AssertionError(f"expected two pixel grants in {name}: {before!r}")
        if before.count(b"PCI pointer requested\r\n") != (3 if claim else int(selected)):
            raise AssertionError(f"unexpected pointer launch in {name}: {before!r}")
        if before.count(b"PCI lifetime changed\r\n") != int(replacement is not None):
            raise AssertionError(f"unexpected lifetime change in {name}: {before!r}")
        if before.count(b"PCI pointer detached\r\n") != int(stall or claim):
            raise AssertionError(f"unexpected pointer retirement in {name}: {before!r}")
        if before.count(b"PCI pointer budget refused\r\n") != int(resource == "budget"):
            raise AssertionError(f"wrong budget outcome in {name}: {before!r}")
        if before.count(b"PCI pointer prepared\r\n") != int(prepared):
            raise AssertionError(f"wrong number of prepared grants in {name}: {before!r}")
        if before.count(b"PCI pointer activated\r\n") != int(prepared and not claim):
            raise AssertionError(f"wrong number of activations in {name}: {before!r}")
        for down in (True, False):
            key(execute, serial, "a", 30, down)


def premature_keyboard():
    # Normal init and serial desktop fallback. The driver claims readiness
    # without activating its grant. The shell must still own the screen.
    image = BUILD / "pci-premature-keyboard.img"
    programs = {p: p for p in ("init", "console", "display", "shell", "grid", "grid-view", "echo")}
    make_image(image, dict(programs, keyboard="prepared-keyboard"), kernel="pci-kernel.elf")
    with monitor() as (flags, execute), boot("pci-premature-keyboard", image, GRID_DEVICES + flags) as serial:
        serial.expect("PCI keyboard only prepared\r\n")
        serial.prompt()
        serial.command("echo hello", "hello\r\n")
        verify_screen(execute, "premature-keyboard", 1920, 1080)


def supervision():
    image = BUILD / "pci-supervision.img"
    make_image(image, {"init": "supervision-init", "keyboard": "keyboard", "grid": "watch-observer",
                       "pointer": "pointer", "hwcoord": "hwcoord"}, kernel="pci-kernel.elf")
    devices = KEYBOARD + ["-device", "virtio-tablet-pci,disable-legacy=on,addr=0b.0"]
    with monitor() as (flags, execute), boot("pci-supervision", image, devices + flags) as serial:
        execute("qmp_capabilities")
        before = serial.expect("pointer absolute\r\n")
        assert before.count(b"PCI pointer requested\r\n") == 1
        assert before.count(b"PCI pointer activated\r\n") == 1
        # The coordinator is gone and cannot restart until both devices
        # deliver input. No host sleeps determine the recovery order.
        execute("input-send-event", events=[
            dict(type="abs", data=dict(axis=axis, value=value))
            for axis, value in (("x", 2000), ("y", 900))])
        aim = serial.expect("\r\n", timeout=5)
        assert aim.startswith(b"aim 00000000000007d0 0000000000000384 "), aim
        for down in (True, False):
            key(execute, serial, "a", 30, down)
        # Another coordinator loss overlaps the pointer exit. Require
        # independent keyboard progress after the final reconciliation.
        gap = serial.expect("coordinator recovered\r\n", timeout=5)
        assert gap.count(b"PCI pointer detached\r\n") == 1 and b"pointer lost\r\n" in gap, gap
        assert b"PCI pointer requested" not in gap and b"PCI pointer activated" not in gap, gap
        for down in (True, False):
            key(execute, serial, "b", 48, down)


if __name__ == "__main__":
    configure_q35(cpus=1)
    premature_keyboard()
    supervision()
    image = BUILD / "pci-claim.img"
    make_image(image, {"init": "claim-init", "keyboard": "keyboard", "grid": "pointer"},
               kernel="pci-kernel.elf")
    check(image, True, claim=True)

    image = BUILD / "pci.img"
    make_image(image, {"init": "pointer-init", "keyboard": "keyboard", "grid": "pointer",
                       "pointer": "pointer"}, kernel="pci-kernel.elf")
    for twin in (False, True):
        check(image, twin)

    for matcher, driver in (("matcher", "pointer"), ("ambiguous-matcher", "pointer"),
                            ("stall-matcher", "pointer"), ("stale-matcher", "pointer"),
                            ("matcher", "start-stall-pointer")):
        image = BUILD / f"pci-{matcher}-{driver}.img"
        make_image(image, {"init": "match-init", "keyboard": "keyboard", "grid": "pointer",
                           "pointer": driver, "matcher": matcher}, kernel="pci-kernel.elf")
        check(image, True, matcher, stall=driver != "pointer")

    for resource in ("budget", "plan"):
        image = BUILD / f"pci-{resource}.img"
        make_image(image, {"init": "pointer-init", "keyboard": "keyboard", "grid": "pointer",
                           "pointer": "plan-pointer" if resource == "plan" else "pointer"},
                   kernel="pci-budget.elf" if resource == "budget" else "pci-kernel.elf")
        check(image, True, resource=resource)

    for replacement in ("pointer", "other"):
        image = BUILD / f"pci-replace-{replacement}.img"
        make_image(image, {"init": "match-init", "keyboard": "keyboard", "grid": "pointer",
                           "pointer": "pointer", "matcher": "matcher"},
                   kernel=f"pci-replace-{replacement}.elf")
        check(image, True, "matcher", replacement=replacement)
