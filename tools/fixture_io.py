"""Host scratch for tests only. Never move a workspace or a guest disk to tmpfs."""
from contextlib import contextmanager
from io import BytesIO
from pathlib import Path
import shutil
import tempfile


ZERO = bytes(64 * 1024)
RAM_LIMIT = 32 * 1024 * 1024


def fill_empty_region(src, dst):
    """Stream into a known empty region, leaving full zero blocks untouched."""
    while block := src.read(len(ZERO)):
        if block == ZERO:
            dst.seek(len(block), 1)
        else:
            dst.write(block)


def _stream_image(src, target, mode):
    """Start empty, including for a restore into the same file."""
    with open(target, mode) as dst:
        fill_empty_region(src, dst)
        dst.truncate()  # Include a trailing hole in the logical size.


def copy_image(source, target):
    """Make a new, independent regular file. Unwritten zero runs read back as zeros."""
    with open(source, "rb") as src:
        _stream_image(src, target, "xb")


def restore_image(source, target):
    """Restore a disposable image in place, preserving the target's identity."""
    with open(source, "rb") as src:
        if source.samefile(target):
            raise shutil.SameFileError(source, target)
        _stream_image(src, target, "wb")


def restore_boot(kit, folder):
    """Extract the original boot image over the existing file, like ZipFile.extract."""
    with kit.open("boot.img") as src:
        _stream_image(src, folder/"boot.img", "wb")


def write_image(target, data):
    """Like Path.write_bytes for a disposable image, retaining an existing inode."""
    with BytesIO(data) as src:
        _stream_image(src, target, "wb")


def unpack_kit(kit, folder):
    """Stream the two fixed image members to fresh files, checking ZIP CRCs to EOF."""
    folder.mkdir(parents=True, exist_ok=True)
    for member in kit.infolist():
        if member.filename in ("boot.img", "volume-0.img"):
            with kit.open(member) as src:
                _stream_image(src, folder/member.filename, "xb")
        else:
            kit.extract(member, folder)


def copy_entry(source, target):
    """copytree callback for fresh fixtures, including metadata like copy2."""
    if Path(source).suffix != ".img":
        return shutil.copy2(source, target)
    copy_image(source, target)
    shutil.copystat(source, target)
    return target


@contextmanager
def scratch(folder, size):
    """One short-lived host sample. Keep the original filesystem as a fallback."""
    ram = Path("/dev/shm")
    tmp = None
    try:
        if size <= RAM_LIMIT and shutil.disk_usage(ram).free >= size + RAM_LIMIT:
            tmp = tempfile.NamedTemporaryFile(dir=ram, prefix="zosimos-")
    except OSError:
        pass
    with tmp or tempfile.NamedTemporaryFile(dir=folder) as sample:
        yield Path(sample.name).absolute()
