"""Build one local native application. Invoke with make local-app."""
import argparse
from hashlib import sha256
import os
from pathlib import Path
import shlex
import struct
import subprocess
import tempfile
import tomllib
import uuid

from bundle import BUILD

# Keep the encoded manifest in sync with shared/application/package.odin.
HEADER = struct.Struct("<8sII16sQB255s")
MAGIC = b"NAPP\x01\0\0\0"
OUTPUT = 1
WINDOW_MAGIC = b"NAPP\x02\0\0\0"
DECLARATIONS = (
    (["os.output"], MAGIC, OUTPUT),
    (["os.window.v1"], WINDOW_MAGIC, 0x10002),
    (["os.window.v1", "os.document.read"], WINDOW_MAGIC, 0x10006),
    (["os.window.v1", "os.document.edit"], WINDOW_MAGIC, 0x1000E),
)


def package(manifest, executable):
    if set(manifest) != {"id", "command", "abi", "capabilities"}:
        raise ValueError("app.toml requires exactly id, command, abi and capabilities")
    if not isinstance(manifest["id"], str):
        raise ValueError("id must be a UUID string")
    identity = uuid.UUID(manifest["id"])
    if not isinstance(manifest["command"], str):
        raise ValueError("command must be a string")
    command = manifest["command"].encode()
    if not 1 <= len(command) <= 255 or b"\0" in command:
        raise ValueError("command must contain 1 to 255 UTF-8 bytes without NUL")
    for capabilities, magic, request in DECLARATIONS:
        if manifest["capabilities"] == capabilities:
            break
    else:
        raise ValueError("use os.output alone or os.window.v1 with at most one document action")
    if magic == WINDOW_MAGIC and (len(command)>32 or any(b<33 or b>126 for b in command)):
        raise ValueError("window command needs 1-32 visible ASCII characters")
    abi = manifest["abi"]
    if type(abi) is not int or not 0 < abi < 2**32:
        raise ValueError("abi must be a positive 32-bit integer")
    return HEADER.pack(magic, abi, request, identity.bytes, len(executable),
                       len(command), command) + executable


def build(source, destination):
    manifest = tomllib.loads((source / "app.toml").read_text(encoding="utf-8"))
    if destination.suffix != ".pkg":
        raise ValueError("choose a .pkg output file")
    destination.parent.mkdir(parents=True, exist_ok=True)
    # Isolate concurrent builds and leave an existing package intact on failure.
    with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
        obj, elf, candidate = (Path(tmp)/name for name in ("app.o", "app.elf", "app.pkg"))
        subprocess.run([*shlex.split(os.environ["APP_COMPILER"]), str(source.resolve()),
                        *shlex.split(os.environ["APP_FLAGS"]), f"-out:{obj}"], check=True)
        subprocess.run([*shlex.split(os.environ["APP_LINK"]), str(obj), "-o", elf], check=True)
        data = package(manifest, elf.read_bytes())
        candidate.write_bytes(data)
        subprocess.run([BUILD/"appcheck", candidate], check=True)
        candidate.replace(destination)
    print(f"{destination} ({len(data)} bytes)  SHA-256 {sha256(data).hexdigest()}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    try:
        build(args.source, args.destination)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Cannot build application. {error}\n")
