"""Exercise independent Q35 keyboard and pointer drivers with one session reader."""
from bundle import BUILD, make_image
from test import boot
from test_display import configure_q35, monitor


KEYBOARD = ["-device", "virtio-keyboard-pci,disable-legacy=on,addr=09.0"]


def key(execute, serial, code, number, down):
    event = dict(type="key", data=dict(down=down, key=dict(type="qcode", data=code)))
    execute("input-send-event", events=[event])
    line = serial.expect("\r\n", timeout=5)
    if line != f"key {number:016x} {down:016x}".encode():
        raise AssertionError(f"unexpected input while checking {code} {down}: {line!r}")


def check(image, absolute, failure=False, keyboard_stall=False):
    mode, device = ("absolute", "tablet") if absolute else ("relative", "mouse")
    devices = KEYBOARD + ["-device", f"virtio-{device}-pci,disable-legacy=on,addr=0b.0"]
    name = ("stall" if absolute else "fault") if failure else mode
    if keyboard_stall:
        name = "keyboard-stall"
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

        report((2000, 900) if absolute else (3000, -200))
        report(True)
        if failure:
            # The third read is accepted with W and the left button held.
            axis = dict(type="abs" if absolute else "rel", data=dict(axis="x", value=42))
            execute("input-send-event", events=[axis])
            status = b"pointer cancelled" if absolute else b"pointer lost"
            if serial.expect("\r\n", timeout=5) != status:
                raise AssertionError("pointer failure did not invalidate the stream")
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
            if serial.expect("\r\n", timeout=5) != b"keyboard lost":
                raise AssertionError("keyboard timeout missed")
        else:
            key(execute, serial, "w", 17, False)
        report((0, 32767) if absolute else (-5100, 300))
        report(False)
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
    make_image(fault_image, dict(programs, pointer="fault-pointer"))
    check(fault_image, True, failure=True)
    check(fault_image, False, failure=True)
    key_image = BUILD / "pointer-keyboard-stall.img"
    make_image(key_image, dict(programs, keyboard="stall-keyboard"))
    check(key_image, True, keyboard_stall=True)
