"""Build or exercise the opt-in graphical Virtio-GPU grid with volatile storage."""
import argparse
import os
import subprocess
import time
from unittest.mock import patch

from bundle import BUILD, make_image
from mvp_vm import FUNCTIONAL, GPU, GRAPHICAL, add_accel, graphical_flags, select_profile

IMAGE = BUILD / "virtio-grid.img"


def build(path, programs, *, kernel="gpu-kernel.elf", **overrides):
    roles = {key: key for key in programs}
    roles.update(init="gpu-init", display="gpu-display", grid="gpu-grid")
    roles["grid-view"] = "gpu-view"
    roles.update(overrides)
    make_image(path, roles, kernel=kernel)


def run(accel):
    from storage import GRID_DEVICES

    cmd = [os.environ.get("QEMU", "qemu-system-x86_64"), *graphical_flags(accel),
           "-device", GPU, *GRID_DEVICES[2:],
           "-drive", f"format=raw,readonly=on,if=virtio,file={IMAGE}"]
    subprocess.run(cmd, check=True)


def check_device_loss(programs, devices, accel, *, paced=False):
    from test_display import boot, capture, configure_q35, monitor, verify_accel
    from test_grid import Grid

    name = "gpu-paced-device-loss" if paced else "gpu-device-loss"
    image = BUILD / f"{name}.img"
    overrides = dict(kernel="cadence-kernel.elf", grid="cadence-paced-grid") if paced else {}
    build(image, programs, display="gpu-fault-display", **overrides)
    # COM1 observes kernel detach only. All input travels over Virtio.
    configure_q35(cpus=1, accel=accel)
    with monitor() as (flags, execute), boot(name, image, devices + flags) as vm:
        g = Grid(execute, name)
        verify_accel(execute, accel)
        vm.expect("trusted virtio GPU attached")
        before = g.verify("ready")
        started = time.monotonic()
        g.key("a")
        time.sleep(0.1)
        assert capture(execute, name, 1920, 1080, first=False) == before
        for key in "abc":
            if key != "a":
                g.key(key)
            g.lines[-1] += key
            last = g.verify(key)
            if key == "a":
                assert time.monotonic() - started >= 0.45
        g.key("d")
        vm.expect("trusted virtio GPU detached\r\n", timeout=5)
        assert capture(execute, name, 1920, 1080, first=False) == last
        vm.quiet()


def check_reset_stall(programs, devices, accel):
    from test_display import boot, configure_q35, monitor, verify_accel
    from test_grid import Grid

    name = "gpu-reset-stall"
    image = BUILD / f"{name}.img"
    build(image, programs, display="gpu-reset-stall")
    configure_q35(cpus=1, accel=accel)
    with monitor() as (flags, execute), boot(name, image, devices + flags) as vm:
        grid = Grid(execute, name)
        verify_accel(execute, accel)
        vm.expect("trusted virtio GPU attached")
        grid.verify("ready")
        # Drop the first switch, then hide the reset acknowledgement.
        # The driver must time out and detach on this very first edit.
        started = time.monotonic()
        grid.key("a")
        vm.expect("trusted virtio GPU detached\r\n", timeout=6)
        if time.monotonic() - started < 1.35:
            raise AssertionError("driver exited before the switch and reset waits")
        vm.quiet()


def check_output_delay(programs, devices, *, paced=False):
    from cadence import read_markers
    from test_display import boot, capture, monitor
    from test_grid import BANNER, PROMPT, Grid

    name = "gpu-paced-output-delay" if paced else "gpu-output-delay"
    image = BUILD / f"{name}.img"
    build(image, programs, kernel="cadence-kernel.elf", display="gpu-delay-display",
          grid="cadence-paced-grid" if paced else "cadence-grid")

    def focus_markers(execute):
        markers = [m[1:4] for m in read_markers(execute, name) if m[0] == 0]
        # All right-hand edits here are focused or change a trusted cue.
        assert all(phase == 5 and due == 0 for phase, _, due in markers if phase > 4), markers
        return [m for m in markers if m[0] <= 4]

    with monitor() as (flags, execute), boot(name, image, devices + flags):
        grid = Grid(execute, name)
        grid.key("ctrl", "ret")
        lines = [[BANNER, PROMPT], [BANNER, PROMPT]]
        before = grid.verify_pair("open", 1, *lines)
        for i, key in enumerate("ab"):
            grid.key(key)
            lines[1-i][-1] += key
            time.sleep(0.1)
            grid.key("ctrl", "bracket_right")
            grid.type("bad")  # Neither interval can consume these keys.
            assert capture(execute, name, 1920, 1080, first=False) == before
            before = grid.verify_pair(key, i, *lines, timeout=3)
        marks = focus_markers(execute)
        # Stage still holds the scene buffer. Commit has released it.
        assert marks[-2:] == [(1, 1, 0), (2, 0, 0)], marks
        grid.key("x")
        lines[1][-1] += "x"
        grid.verify_pair("fresh", 1, *lines)
        # Supersede an actual tagged selection after it has reached the
        # device phase. Its eventual success must never arm the old target.
        grid.key("ctrl", "bracket_right")
        time.sleep(0.12)
        grid.key("ctrl", "bracket_right")
        grid.type("bad")
        time.sleep(0.7)
        grid.key("y")
        lines[1][-1] += "y"
        grid.verify_pair("superseded", 1, *lines)
        marks = focus_markers(execute)
        assert marks[-1] == (4, 0, 0), marks


def check_scroll(name, image, devices):
    from test_display import boot, monitor, terminal_grid
    from test_grid import BANNER, PROMPT, Grid

    with monitor() as (flags, execute), boot(name, image, devices + flags):
        grid = Grid(execute, name)
        left = [BANNER, PROMPT]
        grid.key("ctrl", "ret")
        grid.verify_pair("opened", 1, left, [BANNER, PROMPT])
        grid.type("test-grid-scroll\n")
        time.sleep(0.35)
        grid.key("ctrl", "bracket_right")

        def active(step):
            frame = grid.verify_pixels(step, terminal_grid(left, True, area=(270, 368, 660, 344)), timeout=2)
            # Exclude the sibling's trusted header and caret.
            return b"".join(frame[(1920*y+990)*3:(1920*y+1650)*3] for y in range(460, 656))

        before = active("switched")
        grid.type("echo typing\n")
        left = [BANNER, PROMPT+"echo typing", "typing", PROMPT]
        after = active("echo")
        if before == after:
            time.sleep(0.1)
            if before == active("progress"):
                raise AssertionError("scroll did not progress while typing")
        right = ["".join(chr(65+(i+j) % 26) for j in range(42)) for i in range(233, 240)] + [PROMPT]
        grid.verify_pair("scrolled", 0, left, right)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("selected", 1, left, right)


def check(programs, accel, *, paced=False):
    import test_grid as grid
    from test_lifecycle import check_restart_limit
    from test_display import configure_q35

    devices = ["-device", GPU, *grid.DEVICES[2:]]
    check_device_loss(programs, devices, accel, paced=paced)
    if not paced:
        check_reset_stall(programs, devices, accel)
    configure_q35(serial="none", cpus=1, accel=accel)
    check_output_delay(programs, devices, paced=paced)
    if paced:
        check_scroll("gpu-paced-scroll", BUILD / "cadence-paced.img", devices)
        return
    limit = BUILD / "gpu-limit.img"
    build(limit, programs, grid="gpu-limit-grid")
    check_restart_limit("ret", "Compositor stopped", witness=False, image=limit, devices=devices)
    with patch.object(grid, "DEVICES", devices):
        focus = BUILD / "gpu-focus.img"
        build(focus, programs, grid="gpu-focus-grid")
        grid.check_focus_commit("gpu-focus", image=focus)
        grid.check_sessions("gpu-sessions", IMAGE)
        scroll = BUILD / "gpu-scroll.img"
        build(scroll, programs, shell="gpu-recovery-shell")
        check_scroll("gpu-scroll", scroll, devices)
        stalled = BUILD / "gpu-stalled-view.img"
        build(stalled, programs, **{"grid-view": "gpu-stalled-view"})
        grid.check_stalled_view("gpu-stalled-view", stalled)
        services = BUILD / "gpu-services.img"
        build(services, programs, grid="gpu-service-grid", shell="gpu-recovery-shell")
        grid.check_services("gpu-services", image=services)
        grid.check("gpu-edit", IMAGE)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--test", action="store_true")
    mode.add_argument("--test-paced", action="store_true")
    mode.add_argument("--cadence", action="store_true")
    mode.add_argument("--cadence-paced", action="store_true")
    mode.add_argument("--run", action="store_true")
    add_accel(parser)
    parser.add_argument("programs", nargs="*")
    args = parser.parse_args()
    if args.run:
        accel = args.accel or GRAPHICAL
        select_profile(accel)
        try:
            run(accel)
        except (OSError, subprocess.CalledProcessError) as error:
            parser.error(f"Cannot start Zosimos. {error}")
    elif not args.programs:
        parser.error("building or testing requires programs")
    elif args.test or args.test_paced:
        accel = args.accel or FUNCTIONAL
        select_profile(accel)
        check(args.programs, accel, paced=args.test_paced)
    elif args.cadence or args.cadence_paced:
        name = "cadence-paced" if args.cadence_paced else "cadence"
        build(BUILD / f"{name}.img", args.programs, kernel="cadence-kernel.elf",
              shell="gpu-recovery-shell", grid=f"{name}-grid", **{"grid-view": "cadence-view"})
    else:
        build(IMAGE, args.programs)
