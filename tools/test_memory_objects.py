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
    image = BUILD / "memory-objects.img"
    make_image(image, {"init": "object-init"}, kernel="object-kernel.elf")
    for high in (False, True):
        args = flags.copy()
        if high:
            args[args.index("-m")+1] = "512M"
            args[args.index("-machine")+1] += ",max-ram-below-4g=256M"
        os.environ["QEMU_FLAGS"] = shlex.join(args)
        name = "memory-objects-high" if high else "memory-objects"
        with boot(name, image) as serial:
            serial.expect("Zosimos kernel: starting init\r\n")
            if high:
                serial.expect("Zosimos kernel: high object tables, data and reassignment verified\r\n")
            serial.expect("Zosimos kernel: protected memory objects passed\r\n")
