"""Compare the guest's read-only PCI walk with QMP, independently of grants."""
from bundle import BUILD, make_image
from test import boot
from test_display import configure_q35, monitor
from test_pointer import KEYBOARD, key


def inventory(devices, parent=0):
    for dev in devices:
        address = 0x80000000 | dev["bus"] << 16 | dev["slot"] << 11 | dev["function"] << 8
        ident = dev["id"]["device"] << 16 | dev["id"]["vendor"]
        yield address, parent, ident, dev["class_info"]["class"]
        if "pci_bridge" in dev:
            yield from inventory(dev["pci_bridge"].get("devices", []), address)


def check(image, twin):
    devices = KEYBOARD + [
        "-device", "pcie-root-port,id=p1,chassis=1,slot=3,addr=03.0",
        "-device", "virtio-tablet-pci,disable-legacy=on,bus=p1,addr=00.0",
        "-device", "pci-testdev,addr=0c.0",
    ]
    if twin:
        devices += ["-device", "virtio-tablet-pci,disable-legacy=on,addr=0b.0"]
    name = "pci-twins" if twin else "pci-behind-bridge"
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
        serial.expect("pointer absolute\r\n" if twin else "pointer absent\r\n")
        for down in (True, False):
            key(execute, serial, "a", 30, down)


if __name__ == "__main__":
    configure_q35(cpus=1)
    image = BUILD / "pci.img"
    make_image(image, {"init": "pointer-init", "keyboard": "keyboard", "grid": "pointer",
                       "pointer": "pointer"}, kernel="pci-kernel.elf")
    for twin in (False, True):
        check(image, twin)
