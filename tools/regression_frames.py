"""Losslessly pack completed QEMU screen captures, one ZIP per build."""
import gzip
import os
from pathlib import Path
import shutil
import stat
import tempfile
import zipfile
import zlib


ARCHIVE = "display-frames.zip"


# These are independent evidence, hashed at their original paths by the reporter.
SCENE_LOSS = ("512M-split", "96M-flat", "256M-flat")
COORDINATOR_ONLY = ("96M-flat-coordinator", "256M-flat-coordinator")
PRESSURE = tuple(
    name
    for variant in (*SCENE_LOSS, *COORDINATOR_ONLY)
    for name in (*(f"display-offline-pressure-{variant}-{step}.ppm" for step in ("retained", "repaint", "saved")),
                 f"display-pressure-{variant}-cold-saved.ppm")
) + tuple(f"display-offline-pressure-{variant}-restored.ppm" for variant in SCENE_LOSS)


def save(path, picture):
    """Publish one complete observation, including when polling the same step again."""
    if path.name not in PRESSURE:
        path = path.with_suffix(".ppm.gz")
        picture = gzip.compress(picture, compresslevel=1, mtime=0)
        # A wait may observe the same screen repeatedly. Still test every sample.
        try:
            info = path.lstat()
            if (stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and
                    info.st_size == len(picture) and path.read_bytes() == picture):
                return
        except FileNotFoundError:
            pass
    tmp = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    try:
        with tmp:
            tmp.write(picture)
        os.replace(tmp.name, path)
    except BaseException:
        Path(tmp.name).unlink(missing_ok=True)
        raise


def pixels(path):
    return gzip.decompress(path.with_suffix(".ppm.gz").read_bytes())


def private_files(work, protected, pattern):
    """Only private files directly under build. Never follow a redirected attempt or build."""
    build = work/"build"
    if build.resolve() != build.absolute():
        raise ValueError(f"redirected build: {build}")
    for path in sorted(build.glob(pattern)):
        info = path.lstat()
        if (stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and
                str(path.relative_to(work)) not in protected):
            yield path, info


def candidates(work, protected):
    found = {}
    for pattern in ("display-*.ppm", "display-*.ppm.gz"):
        for path, info in private_files(work, protected, pattern):
            name = path.name.removesuffix(".gz")
            if f"build/{name}" in protected:
                continue
            if name in found:
                raise ValueError(f"ambiguous capture: {name}")
            found[name] = path, info
    return dict(sorted(found.items()))


def opened(path):
    if path.suffix == ".gz":
        if not path.stat().st_size:
            raise ValueError(f"empty gzip file: {path}")
        return gzip.open(path, "rb")
    return path.open("rb")


def unchanged(path, before):
    after = path.lstat()
    if (not os.path.samestat(before, after) or before.st_size != after.st_size or
            before.st_ctime_ns != after.st_ctime_ns or before.st_mtime_ns != after.st_mtime_ns):
        raise ValueError(f"changed during compression: {path}")


def compare(archive, names, frames):
    with zipfile.ZipFile(archive) as saved:
        if saved.namelist() != names:
            raise ValueError(f"unexpected frame list in {archive}")
        for name, (path, info) in frames.items():
            unchanged(path, info)
            with opened(path) as raw, saved.open(name) as restored:
                while True:
                    block = raw.read(1024 * 1024)
                    if restored.read(1024 * 1024) != block:
                        raise ValueError(f"frame did not round-trip: {path}")
                    if not block:
                        break


def compact(work, names, protected):
    try:
        return _compact(work, names, protected)
    except (EOFError, zlib.error) as error:
        raise ValueError(f"damaged capture in {work}: {error}") from error


def _compact(work, names, protected):
    """Publish and sync a checked archive before removing any matching originals."""
    build = work/"build"
    dest = build/ARCHIVE
    frames = candidates(work, protected)
    # Only process names recorded when the batch finished, never later additions.
    wanted = set(names)
    frames = {name: info for name, info in frames.items() if name in wanted}
    if not names:
        return 0
    if dest.exists() or dest.is_symlink():
        # Resume after an interruption between publication and the last unlink.
        saved = dest.lstat()
        if not stat.S_ISREG(saved.st_mode) or saved.st_nlink != 1:
            raise ValueError(f"unexpected archive: {dest}")
        with dest.open("rb") as archive:
            compare(archive, names, frames)
            os.fsync(archive.fileno())
    else:
        if list(frames) != names:
            raise ValueError(f"capture set changed: {build}")
        with tempfile.NamedTemporaryFile(dir=build) as tmp:
            with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=1) as archive:
                for name, (path, info) in frames.items():
                    unchanged(path, info)
                    with opened(path) as raw, archive.open(name, "w") as member:
                        shutil.copyfileobj(raw, member, 1024 * 1024)
            tmp.flush()
            os.fsync(tmp.fileno())
            compare(tmp.name, names, frames)
            published = os.fstat(tmp.fileno())
            os.link(tmp.name, dest)  # Never replace another archive.
        saved = dest.lstat()
        if not os.path.samestat(published, saved):
            raise ValueError(f"archive changed during publication: {dest}")

    directory = os.open(build, os.O_DIRECTORY)
    try:
        os.fsync(directory)
        for path, info in frames.values():
            unchanged(dest, saved)
            unchanged(path, info)
            path.unlink()
        os.fsync(directory)
    finally:
        os.close(directory)
    return len(frames)
