"""Compare the four package intake paths on one ordinary paired installation."""
from hashlib import sha256
from pathlib import Path
import struct
import subprocess
import tempfile

from application import HEADER
from bundle import BUILD
from fixture_io import copy_image
from test_application import CHECKING, FAILED, SAME, sealed, summary
from test_display import terminal_grid
from test_grid import BANNER, PROMPT
from volume import Volume, append


GENERIC = "Incompatible native ABI. Rebuild the app."
HELLO = "Hello from a local application!"


def packages(plain):
    for n in (22, 21, 23, 0):
        data = plain[:8] + struct.pack("<I", n) + plain[12:]
        if n == 22:
            assert data == plain
            yield "pkg22", data, ()
        elif n == 0:
            yield "pkg0", data, (GENERIC,)
        else:
            yield f"pkg{n}", data, (f"Declares ABI {n}.", "Choose a build for ABI 22.")
    # An unknown format or request must take precedence over the foreign declaration.
    foreign = plain[:8] + struct.pack("<I", 23) + plain[12:]
    yield "badfmt", foreign[:4] + b"\xff" + foreign[5:], ("Unknown package format or version.",)
    yield "extra", foreign[:12] + struct.pack("<I", 3) + foreign[16:], (
        "Only os.output is allowed for this package.",)


def check_intake(folder, visit, normal, plain, record, copies):
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        case = Path(tmp)
        disk = case/"volume-0.img"
        copy_image(folder/disk.name, disk)
        copy_image(normal, case/"boot.img")
        v = Volume(disk)
        for name, data, issue in packages(plain):
            v = append(v, "home/"+name, data)
            path = case/name
            path.write_bytes(v.read("home/"+name))
            assert path.read_bytes() == data
            result = subprocess.run([BUILD/"appcheck", path], capture_output=True, text=True)
            assert result.returncode == int(bool(issue))
            if issue:
                assert not result.stdout and result.stderr.splitlines() == list(issue)
            else:
                assert not result.stderr and result.stdout.splitlines() == [
                    f"ABI 22, {len(data)-HEADER.size} executable bytes, os.output only"]
            print("Host intake", name, sha256(data).hexdigest(), result.returncode,
                  (result.stdout+result.stderr).splitlines(), flush=True)

        v.verify()
        assert record.rollback and v._read(record.active) == plain
        assert sha256(v._read(record.rollback)).digest() == record.previous
        objects = {oid: v._read(oid) for oid in (record.oid, record.active, record.rollback)}
        original = disk.read_bytes()

        def unchanged(step):
            cold = Volume(disk)
            cold.verify()
            assert cold.read("projects/proof") == b"original"
            assert all(cold._read(oid) == body for oid, body in objects.items())
            assert disk.read_bytes() == original
            print(step, "intake disk", sha256(original).hexdigest(), "active", record.active,
                  "previous", record.rollback, record.previous.hex(), flush=True)
            if copies:
                dest = copies/("intake-"+step)
                dest.mkdir()
                copy_image(disk, dest/disk.name)

        unchanged("before")
        missing = []
        with visit(case, "preflight") as g:
            left = [BANNER, PROMPT]
            right = [BANNER, PROMPT]
            g.key("ctrl", "ret")
            g.verify_pair("second", 1, left, right)
            g.type("oth")
            right[-1] += "oth"
            g.verify_pair("draft", 1, left, right)
            g.key("alt", "tab")
            g.verify_pair("return", 0, left, right)

            def submit(step, command, *output, detect_generic=False):
                g.type(command+"\n")
                prefix = left[:-1] + [PROMPT+command]
                expected = (prefix + [*output, PROMPT])[-8:]
                # Recognize a complete old refusal only to report both mismatches
                # after checking the sibling and cold disk. It can never pass.
                old = (prefix + [GENERIC, FAILED, PROMPT])[-8:] if detect_generic else None
                frame = g.verify_pair(step, 0, expected, right, left_after=old)
                if old:
                    pixels = terminal_grid(expected, True, area=(270, 368, 660, 344))
                    if not all(frame[at:at+len(row)] == row for at, row in pixels):
                        missing.append((command, output[:-1], GENERIC))
                        left[:] = old
                        return
                left[:] = expected

            for name, data, issue in packages(plain):
                check = f"open {name} with appcheck"
                if issue:
                    submit("check-"+name, check, *issue, FAILED, detect_generic=name in ("pkg21", "pkg23"))
                    for op in ("stage", "install"):
                        submit(op+"-"+name, op+" "+name, CHECKING, *issue, FAILED)
                else:
                    submit("check-"+name, check, *summary(data))
            submit("working", "greet", HELLO)
            g.key("alt", "tab")
            g.verify_pair("resume", 1, left, right)
            g.type("er\n")
            right[-1:] = [PROMPT+"other", HELLO, PROMPT]
            g.verify_pair("peer", 1, left, right)
        unchanged("shutdown")
        with visit(case, "preflight-cold") as g:
            g.submit("active", "greet", HELLO)
            g.submit("peer", "other", HELLO)
            g.submit("proof", "read @projects/proof", "original")
        unchanged("cold")
        assert not missing, ("missing ABI declaration and supported version", missing)

        # Successful staging and installation belong on a separate disk.
        with tempfile.TemporaryDirectory(dir=folder) as tmp2:
            control = Path(tmp2)
            copy_image(disk, control/disk.name)
            copy_image(normal, control/"boot.img")
            with visit(control, "preflight-valid") as g:
                g.submit("stage", "stage pkg22", *sealed(plain, existing=True))
                g.submit("install", "install pkg22", CHECKING, SAME)
                g.submit("run", "greet", HELLO)
        print("PASS paired package intake, independent draft, original builds and cold bytes", flush=True)
