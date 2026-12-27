"""Produce a flat ustar archive and a bootable FAT volume without mounting it."""
from io import BytesIO
from hashlib import sha256
from graphlib import TopologicalSorter
from pathlib import Path
import struct
import subprocess
import sys
import tarfile
import zlib

BUILD = Path("build")
BOOT_ROLES = {"init", "console", "display", "virtio-display", "shell", "filesystem", "block", "grid", "grid-view", "keyboard", "keyboard32", "pointer", "appload", "matcher", "boot-origin", "hwcoord"}


# Closed paired Q35 profile. Edges are offline prerequisites, including
# compiled-in declarations and defaults in hwcoord. No firmware blobs.
PAIRED_SET = {
    "init": (), "hwcoord": ("init",), "display": ("hwcoord",),
    "keyboard": ("hwcoord",), "keyboard32": ("hwcoord",), "pointer": ("hwcoord",),
    "console": ("init",),
    "grid": ("display", "keyboard"), "grid-view": ("grid",),
    "block": ("hwcoord",), "filesystem": ("block",),
    "shell": ("grid-view", "filesystem"), "files": ("shell",),
    "workspace": ("shell",), "echo": ("shell",), "appload": ("filesystem",),
    "appcheck": ("filesystem",), "appstage": ("appcheck",),
}
# Explicit diagnostic substitutions are sealed as distinct images.
VARIANTS = {"display": {"delay-display", "flush-display"}, "block": {"retry-block"},
            "filesystem": {"held-filesystem"}, "shell": {"scroll-shell"}}


def check_set(programs, dependencies):
    order = tuple(TopologicalSorter(dependencies).static_order())
    for role in order:
        if role not in programs or role not in dependencies:
            raise ValueError(f"missing offline dependency: {role}")
        if programs[role] != role and programs[role] not in VARIANTS.get(role, ()):
            raise ValueError(f"incompatible offline build: {role}")
    if programs.keys() != dependencies.keys():
        raise ValueError("unknown offline component")


def pin_kit(loader, kernel, archive):
    # Trust the locally built EFI application. A checksum supplied by the
    # same archive cannot authorize changing a driver or its policy.
    marker = b"ZOSIMOS-Q35-OFFLINE-V1:"
    if loader.count(marker + bytes(64)) != 1:
        raise ValueError("incompatible paired loader")
    return loader.replace(marker + bytes(64), marker + sha256(kernel).digest() + sha256(archive).digest())


def counted(value, limit):
    data = value.encode("utf-8")
    if not 1 <= len(data) <= limit or b"\0" in data:
        raise ValueError(f"invalid bundle field: {value!r}")
    return bytes([len(data)]) + data


def pack(programs, labels=None, mounts=None, notices=None, *, binaries=BUILD):
    """Keep boot roles fixed. Only indexed apps are launchable by selector."""
    labels = labels or {}
    index = bytearray(b"\x02")  # App index format version.
    data = BytesIO()
    with tarfile.open(fileobj=data, mode="w", format=tarfile.USTAR_FORMAT) as bundle:
        def add(key, payload):
            info = tarfile.TarInfo(key)
            info.size = len(payload)
            bundle.addfile(info, BytesIO(payload))

        # Give aliases their own index records but share the immutable ELF.
        # Boot roles always keep separate keys outside the application index.
        app_keys = {}
        for i, (selector, binary) in enumerate(sorted(programs.items())):
            if Path(binary).name != binary:
                raise ValueError("expected a compiled program basename")
            if selector in BOOT_ROLES:
                key = selector
            else:
                if binary in BOOT_ROLES or binary in {"test-init", "stress-init", "scene-init", "recovery-init"}:
                    raise ValueError("cannot publish a boot service as an app")
                key = app_keys.setdefault(binary, f"app.{i}")
                default = selector if len(selector.encode()) <= 32 else "app"
                # The binary owns the declaration, even under a different selector.
                declaration = Path("user", binary, "actions")
                action = 0
                if declaration.exists():
                    if declaration.read_bytes().strip() != b"read-document-v1":
                        raise ValueError(f"unsupported action in {declaration}")
                    action = 1
                index.append(action)
                index += counted(selector, 255)
                index += counted(key, 99)
                index += counted(labels.get(selector, default), 32)
                if key != f"app.{i}":
                    continue
            add(key, (binaries / f"{binary}.elf").read_bytes())
        if mounts is not None:
            add("mounts", mounts)
        add("apps", index)
        if "console" in programs:
            add("font-license.txt", Path("user/console/font-license.txt").read_bytes())
        if notices:
            add("notices.txt", notices)
    return data.getvalue()


def make_image(path, programs, *, labels=None, missing_kernel=False, corrupt=False, mounts=None, notices=None,
               kernel="kernel.elf", binaries=BUILD, paired=False):
    if "filesystem" in programs and "workspace" not in programs:
        programs = dict(programs, workspace="workspace")
    if paired:
        if not mounts:
            raise ValueError("missing paired mount policy")
        programs = {"hwcoord": "hwcoord", "keyboard32": "keyboard32", "pointer": "pointer", **programs}
        check_set(programs, PAIRED_SET)
    archive = pack(programs, labels, mounts, notices, binaries=binaries)
    if len(archive) > 4 * 1024 * 1024:
        raise ValueError("boot bundle exceeds 4 MiB")
    crc = struct.pack("<I", zlib.crc32(archive))
    if corrupt:
        archive = archive[:512] + bytes([archive[512] ^ 1]) + archive[513:]

    if paired:
        executable = (binaries / kernel).read_bytes()
        loader = pin_kit((binaries / "BOOTX64.EFI").read_bytes(), executable, archive)

    def mtools(command, *args, payload=None):
        subprocess.run([command, "-i", path, *args], input=payload, check=True)

    with path.open("wb") as disk:
        disk.truncate(64 * 1024 * 1024)
    mtools("mformat", "-F", "-v", "ZOSIMOS", "::")
    mtools("mmd", "::/EFI", "::/EFI/BOOT")
    if paired:
        mtools("mcopy", "-", "::/EFI/BOOT/BOOTX64.EFI", payload=loader)
        mtools("mcopy", "-", "::/SAFE.ELF", payload=executable)
        mtools("mcopy", "-", "::/SAFE.TAR", payload=archive)
        mtools("mcopy", "-", "::/SAFE.CRC", payload=crc)
    else:
        mtools("mcopy", binaries / "BOOTX64.EFI", "::/EFI/BOOT/")
    if paired:
        mtools("mcopy", "-", "::/KERNEL.ELF", payload=executable)
    elif not missing_kernel:
        mtools("mcopy", binaries / kernel, "::/KERNEL.ELF")
    mtools("mcopy", "-", "::/BOOT.TAR", payload=archive)
    mtools("mcopy", "-", "::/BOOT.CRC", payload=crc)


if __name__ == "__main__":
    if len(set(sys.argv[2:])) != len(sys.argv[2:]):
        raise ValueError("duplicate program selector")
    make_image(Path(sys.argv[1]), {name: name for name in sys.argv[2:]})
