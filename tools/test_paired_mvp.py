"""Exercise delayed presentation and lost flush completions on isolated MVP disks."""
import argparse
from contextlib import contextmanager
import json
from pathlib import Path
import tempfile
import time
import zipfile

from fixture_io import unpack_kit
from bundle import BUILD
from mvp import ARCHIVE, PAIRED_BUILD
from mvp_vm import FUNCTIONAL, GPU, add_accel, select_profile
from storage import GRID_APPS, GRID_DEVICES, prepare
from test_display import boot, capture, configure_q35, monitor, terminal_grid, verify_accel
from test_grid import BANNER, PROMPT, Grid, editor_caret, editor_rows
from volume import Volume


@contextmanager
def fixture(display, *, scroll=False):
    # Only replace the specified roles in a disposable boot image. Keep the
    # candidate's kernel, grants, mount identities and original boot image.
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp)
        unpack_kit(kit, folder)
        state = json.loads((folder / "mounts.json").read_text())
        roles = dict(GRID_APPS, display=display)
        if scroll:
            roles["shell"] = "scroll-shell"
        image = folder / "fixture.img"
        drives = prepare(folder, state, image, roles, binaries=PAIRED_BUILD)
        yield folder, image, ["-device", GPU, *GRID_DEVICES[2:], *drives]


def pixels(execute, name):
    return capture(execute, name, 1920, 1080, first=False)


def delayed_layout(accel):
    name = "paired-layout-" + accel
    configure_q35(serial="none", cpus=1, accel=accel)
    with fixture("delay-display") as (folder, image, devices):
        with monitor() as (qmp, execute), boot(name, image, devices + qmp) as vm:
            g = Grid(execute, name)
            verify_accel(execute, accel)
            left, right = [BANNER, PROMPT], [BANNER, PROMPT]
            g.key("ctrl", "ret")
            before = g.verify_pair("open", 1, left, right)
            # Switch focus while staging still holds the read grant.
            g.key("a")
            right[-1] += "a"
            time.sleep(.1)
            g.key("ctrl", "bracket_right")
            g.type("bad")
            assert pixels(execute, name+"-stage") == before
            before = g.verify_pair("left", 0, left, right, timeout=3)
            # Close the editing window after staging but before the switch.
            g.key("b")
            left[-1] += "b"
            time.sleep(.1)
            g.key("ctrl", "w")
            assert pixels(execute, name+"-commit") == before
            g.centered("closed", right, True)
            g.key("ctrl", "ret")
            g.verify_pair("reopened", None, left, right)
            began = time.monotonic()
            g.key("ctrl", "bracket_right")
            g.type("bad")
            g.verify_pair("restored", 0, left, right, timeout=3)
            assert time.monotonic()-began >= .6
            g.key("backspace")
            g.type("write @projects/kept first\n")
            left = [BANNER, PROMPT+"write @projects/kept first", "saved revision 1 (durable)", PROMPT]
            g.verify_pair("stored", 0, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("right", 1, left, right)
            g.key("backspace")
            g.type("read @projects/kept\n")
            right = [BANNER, PROMPT+"read @projects/kept", "first", PROMPT]
            g.verify_pair("read", 1, left, right)
            g.type("shutdown\n")
            assert vm.process.wait(timeout=15) == 0
        disk = Volume(folder / "volume-0.img")
        disk.verify()
        assert disk.read("projects/kept") == b"first"


def writes(execute):
    stats = next(d["stats"] for d in execute("query-blockstats") if d["device"] == "data0")
    return stats["wr_bytes"], stats["flush_operations"]


def lost_flush(accel):
    name = "paired-flush-" + accel
    # COM1 reports driver detach. Only the virtual keyboard sends input.
    configure_q35(cpus=1, accel=accel)
    with fixture("flush-display", scroll=True) as (folder, image, devices):
        with monitor() as (qmp, execute), boot(name, image, devices+qmp, log_stderr=True) as vm:
            g = Grid(execute, name)
            verify_accel(execute, accel)
            vm.expect("trusted virtio GPU attached\r\n")
            g.edit("edit", "edit @projects/note", "")
            left = g.lines
            g.key("ctrl", "ret")
            g.verify_pair("open", 1, left, [BANNER, PROMPT])
            g.type("test-grid-scroll\n")
            time.sleep(.35)
            g.key("ctrl", "bracket_right")

            def editing(step):
                expected = terminal_grid(left, True, caret=editor_caret(left), area=(270, 368, 660, 344))
                return g.verify_pixels(step, expected, timeout=2)

            editing("focused")
            execute("trace-event-set-state", name="virtio_gpu_cmd_get_display_info", enable=True)
            before = writes(execute)
            began = time.monotonic()
            g.key("x")
            left[-6:] = editor_rows("x", column=1)
            # The device has selected the edit. Its flush acknowledgement
            # is withheld for 500 ms. The focused editor can still save.
            frozen = editing("pending")
            g.key("ctrl", "s")
            while True:
                written = writes(execute)
                if written[0] > before[0] and written[1] > before[1]:
                    break
                assert time.monotonic()-began < 2, (before, written)
                time.sleep(.01)
            assert pixels(execute, name+"-saving") == frozen
            saved_at = time.monotonic()-began
            assert saved_at < .5, "did not witness disk activity during the lost flush"
            left = left[:-6]+editor_rows("x", column=1, status="Saved r1 durable.")
            recovered = editing("recovered")
            resumed_at = time.monotonic()-began
            assert resumed_at >= .45
            print(f"{name} · +{written[0]-before[0]} bytes, +{written[1]-before[1]} disk flushes "
                  f"by {saved_at:.3f}s, recovered pixels at {resumed_at:.3f}s", flush=True)
            right = ["".join(chr(65+(i+j) % 26) for j in range(42)) for i in range(233, 240)] + [PROMPT]
            final = g.verify_pair("scrolled", 0, left, right, timeout=6)
            assert recovered != final
            # Lose a second completion, this time on the new focus cue.
            # Even if QEMU shows it, the new terminal must not accept input.
            stable = writes(execute)
            began = time.monotonic()
            g.key("ctrl", "bracket_right")
            pending = g.verify_pair("pending-selection", 1, left, right, timeout=2)
            g.burst("write leak x\n")
            assert time.monotonic()-began < .5
            vm.expect("trusted virtio GPU detached\r\n", timeout=5)
            g.key("f12")
            g.burst("write leak x\n")
            vm.quiet()
            assert writes(execute) == stable
            stale = pixels(execute, name+"-detached") == pending
            print(f"{name} · old focus pixels remain after detach: {stale}", flush=True)
        # Trace after firmware and initial setup. Only the first loss resets.
        log = (BUILD / f"{name}.log").read_text()
        assert log.count("virtio_gpu_cmd_get_display_info") == 1, log
        assert log.count("trusted virtio GPU attached") == 1
        disk = Volume(folder / "volume-0.img")
        disk.verify()
        assert "home/leak" not in disk.paths
        assert disk.read("projects/note") == b"x"
        configure_q35(serial="none", cpus=1, accel=accel)
        with monitor() as (qmp, execute), boot(name+"-restart", folder / "boot.img", devices+qmp) as vm:
            g = Grid(execute, name+"-restart")
            verify_accel(execute, accel)
            g.submit("read", "read @projects/note", "x")
            g.submit("live", "write leak x", "saved revision 1 (durable)")
            g.type("shutdown\n")
            assert vm.process.wait(timeout=15) == 0
        disk = Volume(folder / "volume-0.img")
        disk.verify()
        assert disk.read("home/leak") == b"x" and disk.read("projects/note") == b"x"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    add_accel(parser, FUNCTIONAL)
    args = parser.parse_args()
    select_profile(args.accel)
    if not __debug__:
        raise SystemExit("Run the paired tests with Python assertions enabled")
    delayed_layout(args.accel)
    lost_flush(args.accel)
