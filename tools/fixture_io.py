"""Host scratch for tests only. Never move a workspace or a guest disk to tmpfs."""
from contextlib import contextmanager
from pathlib import Path
import shutil
import tempfile


ZERO = bytes(64 * 1024)
RAM_LIMIT = 32 * 1024 * 1024


def copy_image(source, target):
    """Make a new, independent regular file. Unwritten zero runs read back as zeros."""
    with open(source, "rb") as src, open(target, "xb") as dst:
        while block := src.read(len(ZERO)):
            if block == ZERO:
                dst.seek(len(block), 1)
            else:
                dst.write(block)
        dst.truncate()  # Include a trailing hole in the logical size.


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
