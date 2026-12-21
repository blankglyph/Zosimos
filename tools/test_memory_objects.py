"""Exercise CPU mappings in ring 3 on a single Q35 CPU, without a display."""
import os
import shlex

from bundle import BUILD, make_image
from test import boot
from test_display import configure_q35


if __name__ == "__main__":
    configure_q35()
    flags = shlex.split(os.environ["QEMU_FLAGS"])
    flags[flags.index("-smp") + 1] = "1"
    os.environ["QEMU_FLAGS"] = shlex.join(flags)
    image = BUILD / "memory-objects.img"
    make_image(image, {"init": "object-init"}, kernel="object-kernel.elf")
    with boot("memory-objects", image) as serial:
        serial.expect("Zosimos kernel: starting init\r\n")
        serial.expect("Zosimos kernel: protected memory objects passed\r\n")
