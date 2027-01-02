"""Functional Q35 visits. Install ordinary packages on a fresh paired image."""
from contextlib import contextmanager
from hashlib import sha256
import json
from pathlib import Path
import tempfile
from zipfile import ZipFile

from bundle import BUILD
from mvp import ARCHIVE
from mvp_vm import FUNCTIONAL, select_profile
from provision import settle
from storage import exclusive
from test_application import CHECKING, INSTALLED, review_lines
from test_grid import PROMPT
from test_mvp import extract_kit, report_kit
from test_registration_versions import visit
from volume import Volume, append, REGISTRATION


@contextmanager
def workspace(packages, *, other_moved=False):
    with tempfile.TemporaryDirectory() as name:
        folder = Path(name)
        with ZipFile(ARCHIVE) as kit:
            extract_kit(kit, folder)
        with exclusive(folder):
            settle(folder, json.loads((folder/"mounts.json").read_text()))
        report_kit(folder)
        boot = sha256((folder/"boot.img").read_bytes()).digest()
        disk = folder/"volume-0.img"
        v = Volume(disk)
        for filename, data in packages.items():
            v = append(v, "home/"+filename, data)
        v = append(v, "projects/tide", b"Low tide")
        v = append(v, "projects/other", b"Keep me")
        v.verify()
        print("One paired boot", boot.hex(), "disk", v.identity, flush=True)
        yield folder
        assert sha256((folder/"boot.img").read_bytes()).digest() == boot
        after = Volume(disk)
        after.verify()
        peer = "projects/ebb" if other_moved else "projects/other"
        assert after.identity == v.identity and after.read(peer) == b"Keep me"
        if other_moved:
            assert "projects/other" not in after.paths
            assert after.paths[peer] == v.paths["projects/other"]


def register(g, package, *, cancel=False):
    command = "install one"
    g.type(command+"\n")
    g.lines[-1] += command
    g.lines = (g.lines+[CHECKING, *review_lines(package,package,0)[3:6],
                        "New window v1, edit selected file",
                        "Older systems may block app changes",
                        "or all disk writes. Keep this OS.",
                        "Install? Type yes + Enter or Esc> "])[-8:]
    g.verify("cancel-review" if cancel else "review")
    if cancel:
        g.key("esc")
        outcome = "Installation cancelled."
    else:
        g.type("yes\n")
        g.lines[-1] += "yes"
        outcome = INSTALLED
    g.lines = (g.lines+[outcome,PROMPT])[-8:]
    g.verify("cancelled" if cancel else "installed")


def registration(folder, data, revision=1, previous=None, *, command=b"field"):
    v = Volume(folder/"volume-0.img")
    v.verify()
    record, = (r for r in v.read_registrations().values() if r.command == command)
    assert record.revision == revision and record.digest == sha256(data).digest()
    assert v._read(record.active) == data and REGISTRATION.unpack(v._read(record.oid))[17] == 0x1000E
    if previous is None:
        assert not record.rollback
    else:
        assert record.previous == sha256(previous).digest() and v._read(record.rollback) == previous
    print("Installed", record.installation.hex(), revision, record.digest.hex(),
          record.active, record.rollback, flush=True)
    return record


def intake(one):
    with workspace({"one":one}) as folder:
        disk = folder/"volume-0.img"
        before = disk.read_bytes()
        with visit(folder,"cancel-window-install") as g:
            register(g,one,cancel=True)
        assert disk.read_bytes() == before
        with visit(folder,"approve-window") as g:
            register(g,one)
            g.submit("no-ticket","field","Open this app from the desktop.")
        first = registration(folder,one)
        with visit(folder,"cold-window") as g:
            g.submit("no-ticket","field","Open this app from the desktop.")
            g.submit("sibling","echo ok","ok")
        assert registration(folder,one) == first
        print("PASS exact first approval, cancelled selection, cold build, no terminal ticket",flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    intake((BUILD/"field.pkg").read_bytes())
