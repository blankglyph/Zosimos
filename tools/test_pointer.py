"""Exercise independent Q35 keyboard and pointer drivers with one session reader."""
from bundle import BUILD, make_image
from test import boot
from test_display import capture, configure_q35, monitor


KEYBOARD = ["-device", "virtio-keyboard-pci,disable-legacy=on,addr=09.0"]


def key(execute, serial, code, number, down):
    event = dict(type="key", data=dict(down=down, key=dict(type="qcode", data=code)))
    execute("input-send-event", events=[event])
    line = serial.expect("\r\n", timeout=5)
    if line != f"key {number:016x} {down:016x}".encode():
        raise AssertionError(f"unexpected input while checking {code} {down}: {line!r}")


def check_pixels(execute, name, center=None, shot=None, held=False):
    width, height = 1920, 1080
    expected = bytearray(bytes((14, 21, 32)) * (width * height))

    def mark(point, rx, ry, color):
        x, y = point
        for row in range(y - ry, y + ry + 1):
            for col in range(x - rx, x + rx + 1):
                if 0 <= col < width and 0 <= row < height:
                    offset = (row * width + col) * 3
                    expected[offset:offset + 3] = color

    if shot is not None:
        mark(shot, 4, 4, (255, 140, 48))
    if center is not None:
        color = (255, 255, 255) if held else (66, 232, 216)
        mark(center, 10, 1, color)
        mark(center, 1, 10, color)
    pixels = capture(execute, f"pointer-{name}", width, height, first=False)
    if pixels != expected:
        i = next(i for i, (a, b) in enumerate(zip(pixels, expected)) if a != b)
        raise AssertionError(f"{name} mismatch at ({i // 3 % width}, {i // 3 // width})")


def visible_trace(execute, name, report, absolute):
    # Specify expected pixels first. Encode the same path in each device's units.
    previous = (0, 0)

    def move(x, y):
        nonlocal previous
        if absolute:
            return (x * 32767 + 959) // 1919, (y * 32767 + 539) // 1079
        dx, dy = x - previous[0], y - previous[1]
        previous = x, y
        return dx, dy

    report(move(960, 540))
    check_pixels(execute, f"{name}-start", (960, 540))
    report(move(1420, 360), True, move(810, 650))
    check_pixels(execute, f"{name}-shot", (810, 650), (1420, 360), True)
    report(False)
    check_pixels(execute, f"{name}-release", (810, 650), (1420, 360))
    report(move(0, 1079), True, move(1919, 0))
    check_pixels(execute, f"{name}-edge", (1919, 0), (0, 1079), True)
    report(False)
    if not absolute:
        # Turn through multiple screen widths and ring wraps. Every report
        # still has its full, signed position checked on the serial path.
        for step in range(1, 25):
            report(move(1919 - 220 * step, 90 * step))
        check_pixels(execute, f"{name}-sweep", (479, 0), (0, 1079))
        report(move(-3900, 2200), True, move(4200, -1200))
        check_pixels(execute, f"{name}-turn", (360, 960), (1860, 40), True)
        report(False)
        report(move(1860, 40))
        check_pixels(execute, f"{name}-overlap", (1860, 40), (1860, 40))
        report(move(960, 540))
        check_pixels(execute, f"{name}-reveal", (960, 540), (1860, 40))


def check(image, absolute, failure=False, keyboard_stall=False, visible=False):
    mode, device = ("absolute", "tablet") if absolute else ("relative", "mouse")
    devices = KEYBOARD + ["-device", f"virtio-{device}-pci,disable-legacy=on,addr=0b.0"]
    name = ("stall" if absolute else "fault") if failure else mode
    if keyboard_stall:
        name = "both-stalled" if failure else "keyboard-stall"
    if visible or failure:
        devices += ["-device", "bochs-display,addr=04.0,xres=1920,yres=1080,vgamem=67108864"]
        name = f"visible-{name}"
    with monitor() as (flags, execute), boot(f"pointer-{name}", image, devices + flags) as serial:
        execute("qmp_capabilities")
        serial.expect(f"pointer {mode}\r\n")
        key(execute, serial, "w", 17, True)
        x = y = presses = 0
        click = (0, 0)
        held = False

        def report(*changes):
            nonlocal x, y, presses, click, held
            events = []
            for change in changes:
                if isinstance(change, str):
                    events.extend(dict(type="btn", data=dict(button=change, down=down))
                                  for down in (True, False))
                    continue
                if isinstance(change, bool):
                    held = change
                    if held:
                        click = (x, y)
                        presses += 1
                    events.append(dict(type="btn", data=dict(button="left", down=held)))
                    continue
                dx, dy = change
                x, y = (dx, dy) if absolute else (x + dx, y + dy)
                for axis, value in zip("xy", change):
                    events.append(dict(type="abs" if absolute else "rel",
                                       data=dict(axis=axis, value=value)))
            execute("input-send-event", events=events)
            line = serial.expect("\r\n", timeout=5)
            expected = "aim" + "".join(f" {v % (1 << 64):016x}" for v in (x, y, *click, presses, held))
            if absolute:
                for point in ((x, y), click):
                    for sample, last in zip(point, (1919, 1079)):
                        pixel = (sample * last + 16383) // 32767
                        expected += f" {pixel:016x}"
            if line != expected.encode():
                raise AssertionError(f"{mode} {changes}: expected {expected}, got {line!r}")

        if visible:
            visible_trace(execute, name, report, absolute)
            key(execute, serial, "w", 17, False)
            return

        report((2000, 900) if absolute else (3000, -200))
        report(True)
        if failure:
            center = (117, 30) if absolute else (1080, 880)
            check_pixels(execute, f"{name}-held", center, center, True)
            # The third read is accepted with W and the left button held.
            axis = dict(type="abs" if absolute else "rel", data=dict(axis="x", value=42))
            execute("input-send-event", events=[axis])
            if absolute:
                serial.expect("pointer stalled\r\n", timeout=5)
                if keyboard_stall:
                    release = dict(type="key", data=dict(down=False, key=dict(type="qcode", data="w")))
                    execute("input-send-event", events=[release])
                    # Both reads must have been accepted before either is cancelled.
                    if serial.expect("\r\n", timeout=5) != b"keyboard stalled":
                        raise AssertionError("the reads did not overlap")
                    lost = {serial.expect("\r\n", timeout=5) for _ in range(2)}
                    if lost != {b"keyboard lost", b"pointer cancelled"}:
                        raise AssertionError(f"overlapping timeouts delivered {lost!r}")
                    check_pixels(execute, f"{name}-cleared")
                    execute("input-send-event", events=[dict(type="btn", data=dict(button="left", down=False))])
                    if serial.expect("\r\n", timeout=5) != b"late reply rejected":
                        raise AssertionError("late pointer reply survived overlapping timeouts")
                    return
                # Both keyboard edges must arrive before the pointer watchdog.
                for down in (True, False):
                    key(execute, serial, "esc", 1, down)
            status = b"pointer cancelled" if absolute else b"pointer lost"
            if serial.expect("\r\n", timeout=5) != status:
                raise AssertionError("pointer failure did not invalidate the stream")
            check_pixels(execute, f"{name}-cleared")
            key(execute, serial, "w", 17, False)
            for down in (True, False):
                key(execute, serial, "esc", 1, down)
            execute("input-send-event", events=[dict(type="btn", data=dict(button="left", down=False))])
            if absolute and serial.expect("\r\n", timeout=5) != b"late reply rejected":
                raise AssertionError("accepted pointer read survived cancellation")
            for down in (True, False):
                key(execute, serial, "a", 30, down)
            return
        if keyboard_stall:
            release = dict(type="key", data=dict(down=False, key=dict(type="qcode", data="w")))
            execute("input-send-event", events=[release])
            serial.expect("keyboard stalled\r\n", timeout=5)
            # Consume real pointer movement before the keyboard watchdog.
            report((3000, 1000))
            if serial.expect("\r\n", timeout=5) != b"keyboard lost":
                raise AssertionError("keyboard timeout missed")
        else:
            key(execute, serial, "w", 17, False)
        report((0, 32767) if absolute else (-5100, 300))
        report(False)
        report("wheel-up")
        report("wheel-down")
        if absolute:
            # The two middle samples land on opposite sides of the divider.
            report((16383, 16384), True, (16384, 16383))
            report(False)
        # Wrap the split ring and reverse direction repeatedly.
        forward, reverse = ((32767, 0), (0, 32767)) if absolute else ((4096, -4), (-4096, 4))
        for _ in range(12):
            report(forward)
            report(reverse)
        # The click belongs to the first movement even within a single report.
        report(forward, True, reverse)
        report(False)


if __name__ == "__main__":
    configure_q35(cpus=1)
    image = BUILD / "pointer.img"
    programs = {"init": "pointer-init", "keyboard": "keyboard", "grid": "pointer", "pointer": "pointer"}
    make_image(image, programs)
    check(image, True)
    check(image, False)
    aim_image = BUILD / "pointer-aim.img"
    make_image(aim_image, dict(programs, display="display"))
    for absolute in (True, False):
        check(aim_image, absolute, visible=True)
    pressure = BUILD / "pointer-pressure.img"
    make_image(pressure, dict(programs, init="pressure-pointer-init"))
    tablet = ["-device", "virtio-tablet-pci,disable-legacy=on,addr=0b.0"]
    for name, disk, extra in [("absent", image, []), ("pressure", pressure, tablet)]:
        with monitor() as (flags, execute), boot(f"pointer-{name}", disk, KEYBOARD + extra + flags) as serial:
            execute("qmp_capabilities")
            serial.expect("pointer absent\r\n")
            for down in (True, False):
                key(execute, serial, "a", 30, down)
    fault_image = BUILD / "pointer-failure.img"
    make_image(fault_image, dict(programs, pointer="fault-pointer", display="display"))
    check(fault_image, True, failure=True)
    check(fault_image, False, failure=True)
    key_image = BUILD / "pointer-keyboard-stall.img"
    make_image(key_image, dict(programs, keyboard="stall-keyboard"))
    check(key_image, True, keyboard_stall=True)
    both = BUILD / "pointer-both-stalled.img"
    make_image(both, dict(programs, pointer="fault-pointer", keyboard="stall-keyboard", display="display"))
    check(both, True, failure=True, keyboard_stall=True)
