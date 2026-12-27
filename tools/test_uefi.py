"""Exercise direct boot and same-session recovery through x64 UEFI GRUB."""
from hashlib import sha256
import subprocess
import tempfile
from pathlib import Path

from bundle import BUILD, make_image
from fixture_io import copy_image, fill_empty_region
from test import boot


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def gpt_disk(esp, name):
    """Wrap a FAT image in a disposable GPT disk without mounting it."""
    disk = esp.parent / name
    size = esp.stat().st_size
    assert size % 512 == 0
    with disk.open("xb") as target:
        target.truncate(size + (2 << 20))
    layout = f"label: gpt\nstart=2048, size={size // 512}, type=U\n"
    run("sfdisk", "--quiet", disk, input=layout.encode())
    with disk.open("r+b") as target, esp.open("rb") as source:
        target.seek(1 << 20)
        fill_empty_region(source, target)
        target.seek(1 << 20)
        source.seek(0)
        assert sha256(target.read(size)).digest() == sha256(source.read()).digest()
    return disk


def grub_image(esp, commands):
    config = esp.parent / "grub.cfg"
    config.write_text("serial --unit=0 --speed=115200\nterminal_output serial\n" + commands + "halt\n")
    grub = esp.parent / "grub.efi"
    run("grub-mkstandalone", "-O", "x86_64-efi", "--modules=part_gpt fat serial chain",
        "-o", grub, f"boot/grub/grub.cfg={config}")
    run("mcopy", "-o", "-i", esp, grub, "::/EFI/BOOT/BOOTX64.EFI")


def clone_device(disk, slot):
    return ["-drive", f"format=raw,readonly=on,if=none,id=copy{slot},file={disk}",
            "-device", f"virtio-blk-pci,disable-legacy=on,drive=copy{slot},addr={slot:02x}.0"]


def origins(folder):
    esp = folder / "origin.img"
    programs = {name: name for name in ("console", "shell", "filesystem", "echo", "boot-origin")}
    make_image(esp, dict(programs, init="origin-init"))
    original = gpt_disk(esp, "original.img")
    clone = folder / "clone.img"
    copy_image(original, clone)
    digest = sha256(original.read_bytes()).digest()
    for slot, chosen, other in [(5, original, clone), (6, clone, original)]:
        with boot(f"uefi-clone-{slot}", chosen, clone_device(other, 11-slot), boot_slot=slot) as serial:
            serial.expect(f"origin slot {slot}\r\n")
            serial.prompt()
            serial.command("echo direct", "direct\r\n")
    # An unobserved route must not fall back to the recognized clone.
    with boot("uefi-clone-unknown", original, clone_device(clone, 5), boot_slot=12) as serial:
        serial.expect("origin unsupported\r\n")
        serial.prompt()
        serial.command("echo offline", "offline\r\n")

    # Both copies have identical GPT and filesystem IDs. The manager on
    # another device chooses hd2, even though hd1 has the same contents.
    grub_image(esp, """echo GRUB-select-second
set root=(hd2,gpt1)
chainloader /EFI/BOOT/BOOTX64.EFI
boot
""")
    manager = gpt_disk(esp, "manager.img")
    devices = clone_device(original, 5) + clone_device(clone, 6)
    with boot("uefi-grub-clone", manager, devices, boot_slot=4) as serial:
        serial.expect("GRUB-select-second")
        serial.expect("origin slot 6\r\n")
        serial.prompt()
        serial.command("echo selected", "selected\r\n")
    for disk in (original, clone):
        assert sha256(disk.read_bytes()).digest() == digest


def exercise(folder):
    esp = folder / "esp.img"
    copy_image(BUILD / "zosimos.img", esp)
    with boot("uefi-direct", gpt_disk(esp, "direct.img")) as serial:
        serial.prompt()
        serial.command("echo direct", "direct\r\n")

    # Only GRUB gets a fallback path. A firmware retry cannot accidentally
    # launch the good image if the second chainloader command fails.
    run("mmd", "-i", esp, "::/EFI/Zosimos")
    run("mren", "-i", esp, "::/EFI/BOOT/BOOTX64.EFI", "::/EFI/Zosimos/loader.efi")
    good = gpt_disk(esp, "good.img")
    run("mdel", "-i", esp, "::/KERNEL.ELF")
    grub_image(esp, """echo GRUB-first
set root=(hd0,gpt1)
chainloader /EFI/Zosimos/loader.efi
boot
echo GRUB-retry
set root=(hd1,gpt1)
chainloader /EFI/Zosimos/loader.efi
boot
""")
    first = gpt_disk(esp, "first.img")
    with boot("uefi-retry", good, ["-drive", f"format=raw,readonly=on,if=virtio,file={first}"]) as serial:
        serial.expect("GRUB-first")
        serial.expect("loader: missing or unreadable kernel")
        serial.expect("GRUB-retry")
        serial.expect("Zosimos loader")
        serial.expect("Zosimos kernel: firmware exited")
        serial.prompt()
        serial.command("echo recovered", "recovered\r\n")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        exercise(Path(tmp))
        origins(Path(tmp))
