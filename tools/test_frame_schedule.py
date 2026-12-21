"""Exercise the nominal 60 Hz redraw clock, independently of host refresh."""
import os
import shlex

from test_grid import BANNER, DEVICES, PROMPT, Grid, boot, configure_q35, monitor, service_image


def check():
    name = "grid-frame-schedule"
    image = service_image(name, "shell", grid="grid", **{"grid-view": "paced-view"})
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        grid.burst("echo left")
        grid.lines[-1] += "echo left"
        grid.verify("left")
        left, right = grid.lines, [BANNER, PROMPT]
        grid.key("ctrl", "ret")
        grid.verify_pair("opened", 1, left, right)
        # Preserve every edit and the command boundary even when several
        # revisions arrive before another ordinary redraw is admitted.
        for i in range(6):
            word = "abcdefghijkl"[i:i+6]
            grid.burst("echo " + word)
            right[-1] += "echo " + word
            grid.verify_pair(f"typed-{i}", 1, left, right)
            grid.key("ret")
            right = (right + [word, PROMPT])[-8:]
            grid.verify_pair(f"echo-{i}", 1, left, right)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("selected", 0, left, right)
        grid.key("ret")
        left.extend(["left", PROMPT])
        grid.verify_pair("left-command", 0, left, right)
        grid.key("ctrl", "t")
        grid.verify_pair("replaced", None, left, right)
        # The replacement starts inactive. The first deliberate selection
        # returns to that slot. Further toggles switch between open views.
        grid.type("bad\n")
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("refocused", 0, left, right)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("sibling", 1, left, right)


if __name__ == "__main__":
    configure_q35(serial="none")
    flags = shlex.split(os.environ["QEMU_FLAGS"])
    flags[flags.index("-smp") + 1] = "1"
    os.environ["QEMU_FLAGS"] = shlex.join(flags)
    check()
