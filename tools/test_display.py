"""Check the optional Q35 display and the guest pixels independently of serial output."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import select
import shlex
import tempfile
import time

import regression_frames as frames
from bundle import make_image
from desktop_pixels import FOCUSED_TITLE, INACTIVE_TITLE, label as header_text
from fixture_io import scratch
from mvp_vm import FUNCTIONAL, cpu_flags
from test import BUILD, boot


@contextmanager
def monitor(*, events=None):
    # QMP uses its own pipes whether or not a UART is present.
    with tempfile.TemporaryDirectory(dir=BUILD) as directory:
        path = (Path(directory) / "monitor").resolve()
        for suffix in (".in", ".out"):
            os.mkfifo(path.with_suffix(suffix))
        with path.with_suffix(".in").open("r+b", buffering=0) as tx, \
                path.with_suffix(".out").open("r+b", buffering=0) as rx:
            pending = b""

            def execute(command, **args):
                nonlocal pending
                tx.write(json.dumps({"execute": command, "arguments": args}).encode() + b"\n")
                deadline = time.monotonic() + 10
                while True:
                    while b"\n" not in pending:
                        wait = deadline - time.monotonic()
                        if wait <= 0 or not select.select([rx], [], [], wait)[0]:
                            raise AssertionError(f"timeout waiting for QMP {command}")
                        pending += rx.read(4096)
                    line, _, pending = pending.partition(b"\n")
                    response = json.loads(line)
                    if events is not None and "event" in response:
                        events.append(response)
                    if "error" in response:
                        raise AssertionError(response)
                    if "return" in response:
                        return response["return"]

            yield ["-chardev", f"pipe,id=qmp,path={path}", "-mon", "chardev=qmp,mode=control"], execute
            # A guest shutdown can be the last packet, after the final
            # command reply. The acceptance caller has already reaped QEMU.
            if events is not None:
                while select.select([rx], [], [], 0)[0]:
                    chunk = rx.read(4096)
                    if not chunk:
                        break
                    pending += chunk
                for line in pending.splitlines():
                    response = json.loads(line)
                    if "event" in response:
                        events.append(response)


def capture(execute, name, width, height, *, first=True):
    path = BUILD / f"display-{name}.ppm"
    if first:
        execute("qmp_capabilities")
    # QEMU writes the picture in the thread that also delivers the guest's timer. A busy disk can hold that
    # thread for longer than the kernel waits for its first alarm, so QEMU writes to memory and we keep the file.
    with scratch(BUILD, width*height*3 + 128) as shot:
        execute("screendump", filename=str(shot))
        picture = shot.read_bytes()
    frames.save(path, picture)
    magic, dimensions, maximum, pixels = picture.split(b"\n", 3)
    if (magic, dimensions, maximum, len(pixels)) != (
        b"P6", f"{width} {height}".encode(), b"255", width * height * 3
    ):
        raise AssertionError(f"bad screendump header: {magic} {dimensions} {maximum}")
    return pixels


def mercury_pixels(width, left, top, accent, background=bytes((14, 21, 32))):
    # Sample the horns, hollow ring, crossbar and stem of ☿.
    yield ((top + 16) * width + left + 3) * 3, accent * 3 + background * 11 + accent * 3
    yield ((top + 30) * width + left + 2) * 3, accent * 3 + background * 13 + accent * 3
    yield ((top + 43) * width + left + 5) * 3, accent * 13
    yield ((top + 47) * width + left + 5) * 3, background * 5 + accent * 3 + background * 5


def verify_screen(execute, name, width, height, *, first=True):
    pixels = capture(execute, name, width, height, first=first)
    # Independently compare every channel of the banner, input, reply and new prompt.
    font = Path("user/console/ascii.bin").read_bytes()
    left = (width - min(200, (width - 80) // 13) * 13) // 2
    for at, row in mercury_pixels(width, left, 0, bytes((91, 228, 197))):
        if pixels[at:at+len(row)] != row:
            raise AssertionError(f"Mercury symbol mismatch in {name}")
    top = 64 + (height - 64 - min(64, (height - 120) // 28) * 28) // 2
    colors = [bytes((14 + 210*a//255, 21 + 213*a//255, 32 + 213*a//255)) for a in range(256)]
    for row, line in enumerate(("Zosimos v0.1", "zosimos> echo hello", "hello", "zosimos> ")):
        for col, char in enumerate(line):
            for y in range(28):
                mask = ((ord(char) - 32) * 28 + y) * 13
                expected = b"".join(colors[a] for a in font[mask:mask+13])
                offset = ((top + row * 28 + y) * width + left + col * 13) * 3
                if pixels[offset:offset+39] != expected:
                    raise AssertionError(f"pixel mismatch in {name}, row {row}, column {col}, scanline {y}")


def scroll(serial, execute, name):
    serial.command("echo helo\x7flo", "hello\r\n", echoed="echo helo\b \blo")
    for i in range(20):
        serial.command(f"echo line {i}", f"line {i}\r\n")
    serial.command("echo " + "x"*251, "x"*251 + "\r\n")
    serial.command("echo success", "success\r\n")
    capture(execute, name + "-scroll", 1920, 1080, first=False)


def check(name, device=None, expected=None, *, allow_missing=False, draw=False):
    devices = ["-device", device] if device else []
    image = BUILD / ("display-test.img" if draw else "zosimos.img")
    with monitor() as (flags, execute), boot("display-" + name, image, devices + flags) as serial:
        serial.expect("Zosimos kernel: firmware exited\r\n")
        serial.expect("Zosimos kernel: ")
        result = serial.expect("\r\n").decode("ascii")
        if result == "no linear framebuffer":
            if device and not allow_missing:
                raise AssertionError(f"missing linear framebuffer for {name}")
        else:
            match = re.fullmatch(r"framebuffer (\d+)x(\d+) stride (\d+) (RGBX|BGRX)", result)
            if not device or not match:
                raise AssertionError(f"unexpected handoff: {result}")
            width, height, stride = map(int, match.groups()[:3])
            if not 0 < width <= stride or not height or (expected and (width, height) != expected):
                raise AssertionError(f"expected {expected}, got {result}")
        print(f"{name}: {result}", flush=True)
        startup = serial.expect("Zosimos v0.1\r\nzosimos> ")
        if b"trusted virtio GPU attached" in startup or (b"boot display attached" in startup) != draw:
            raise AssertionError(f"unexpected display grant: {startup!r}")
        reference = draw and expected == (1920, 1080)
        if reference:
            serial.process.stdin.write(b"echo h")
            serial.process.stdin.flush()
            if serial.expect("echo h"):
                raise AssertionError("unexpected output before partial command")
            capture(execute, "partial", *expected)
            serial.command("ello", "hello\r\n")
        else:
            serial.command("echo hello", "hello\r\n")
        if draw:
            verify_screen(execute, name, *expected, first=not reference)
            if expected == (1920, 1080):
                scroll(serial, execute, name)
            serial.command("display", "Unknown command. Type help for a list.\r\n")
            serial.command("probe", "access checks passed\r\n")
            serial.command("fault display", "Command faulted. Check for changes.\r\n")
            serial.command("echo alive", "alive\r\n")


def check_serial_display():
    # The normal image must still mirror the serial shell if the VM
    # offers scanout but has no supported keyboard.
    device = "bochs-display,addr=04.0,xres=1920,yres=1080,vgamem=67108864"
    with monitor() as (flags, execute), boot("display-serial", BUILD / "zosimos.img",
                                            ["-device", device, *flags]) as serial:
        serial.expect("Zosimos kernel: boot display attached\r\n")
        serial.prompt()
        serial.command("echo hello", "hello\r\n")
        verify_screen(execute, "serial", 1920, 1080)


def check_virtio():
    image = BUILD / "virtio-display.img"
    device = "virtio-gpu-pci,disable-legacy=on,addr=08.0"
    attached = "Zosimos kernel: trusted virtio GPU attached\r\n"
    with monitor() as (flags, execute), boot("gpu-1080", image, [
        "-device", device + ",xres=1920,yres=1080", *flags
    ]) as serial:
        serial.expect(attached)
        serial.prompt()
        serial.command("echo hello", "hello\r\n")
        verify_screen(execute, "gpu-1080", 1920, 1080)
        scroll(serial, execute, "gpu-1080")
        for suffix in ("", "-scroll"):
            baseline = frames.pixels(BUILD / f"display-1920x1080{suffix}.ppm")
            if frames.pixels(BUILD / f"display-gpu-1080{suffix}.ppm") != baseline:
                raise AssertionError(f"Virtio scanout differs from the reference {suffix}")
    variant = BUILD / "gpu-probe.img"
    make_image(variant, {p: p for p in ("init", "console", "virtio-display", "shell", "echo", "probe", "fault")})
    with monitor() as (flags, execute), boot("gpu-isolation", variant, [
        "-device", device + ",xres=1280,yres=720", *flags
    ]) as serial:
        serial.expect(attached)
        serial.prompt()
        serial.command("echo hello", "hello\r\n")
        verify_screen(execute, "gpu-720", 1280, 720)
        serial.command("virtio-display", "Unknown command. Type help for a list.\r\n")
        serial.command("probe", "access checks passed\r\n")
        for region in ("display", "device"):
            serial.command("fault " + region, "Command faulted. Check for changes.\r\n")
        serial.command("echo alive", "alive\r\n")
    with boot("gpu-absent", image) as serial:
        if attached.encode() in serial.expect("Zosimos v0.1\r\nzosimos> "):
            raise AssertionError("GPU grant with no device")
        serial.command("echo hello", "hello\r\n")
    with boot("gpu-oversize", image, ["-device", device + ",xres=3440,yres=1440"]) as serial:
        serial.expect(attached)
        serial.expect("Zosimos kernel: trusted virtio GPU detached\r\n")
        serial.prompt()
        serial.command("echo hello", "hello\r\n")


def check_service_loss():
    device = "bochs-display,addr=04.0,xres=1920,yres=1080,vgamem=67108864"
    image = BUILD / "display-fallback.img"
    programs = {p: p for p in ("init", "console", "shell", "echo")}
    make_image(image, programs)
    with boot("display-missing", image, ["-device", device]) as serial:
        startup = serial.expect("Zosimos v0.1\r\nzosimos> ")
        if b"boot display attached" in startup:
            raise AssertionError("unexpected mapping without the display service")
        serial.command("echo hello", "hello\r\n")

    make_image(image, dict(programs, display="test-display"))
    attached = "Zosimos kernel: boot display attached\r\n"
    with monitor() as (flags, execute), boot("display-fault", image, ["-device", device] + flags) as serial:
        # The kernel can log an attachment between any two console bytes
        # on the shared UART. Remove exactly four records, then require
        # the intact banner and prompt and no further output.
        console = b"".join(serial.expect(attached) for _ in range(4))
        serial.pending = console + serial.pending
        if attached.encode() in serial.expect("Zosimos v0.1\r\nzosimos> "):
            raise AssertionError("display restart budget exceeded before the prompt")
        serial.quiet()
        serial.command("echo hello", "hello\r\n")
        # Every process faults immediately after its first background fill.
        if capture(execute, "fault", 1920, 1080) != bytes((14, 21, 32)) * (1920 * 1080):
            raise AssertionError("expected only the background after restart exhaustion")
        serial.command("echo alive", "alive\r\n")

    make_image(image, dict(programs, display="edit-fault-display", probe="probe"))
    with monitor() as (flags, execute), boot("display-recover", image, ["-device", device] + flags) as serial:
        serial.expect(attached)
        serial.prompt()
        serial.process.stdin.write(b"echo ")
        serial.process.stdin.flush()
        if serial.expect("echo "):
            raise AssertionError("unexpected output before display failure")
        serial.process.stdin.write(b"h")
        serial.process.stdin.flush()
        before = serial.expect(attached)
        if not before:
            if serial.expect("h"):
                raise AssertionError("unexpected output after display failure")
        elif before != b"h":
            raise AssertionError(f"unexpected output during display failure: {before!r}")
        # Wait for the replacement to repaint without supplying more input.
        reference = frames.pixels(BUILD / "display-partial.ppm")
        execute("qmp_capabilities")
        deadline = time.monotonic() + 10
        while True:
            capture(execute, "recovered", 1920, 1080, first=False)
            if frames.pixels(BUILD / "display-recovered.ppm") == reference:
                break
            if time.monotonic() >= deadline:
                raise AssertionError("the unfinished command and cursor did not return")
            time.sleep(0.05)
        serial.command("ello", "hello\r\n")
        verify_screen(execute, "resumed", 1920, 1080, first=False)
        if frames.pixels(BUILD / "display-resumed.ppm") != frames.pixels(BUILD / "display-1920x1080.ppm"):
            raise AssertionError("recovered display differs after command completion")
        serial.command("probe", "access checks passed\r\n")
        serial.command("echo alive", "alive\r\n")


def scene_pixels(offset, back, front):
    frame = bytearray((14, 21, 32)) * (1920 * 1080)
    for x, y, value in [(400 + offset, 300, back), (472 + offset, 348, front)]:
        for row in range(96):
            start = ((y + row) * 1920 + x) * 3
            color = (32, value, 64) if row < 8 else (value, 80, 160)
            frame[start:start + 144 * 3] = bytes(color) * 144
    return frame


def check_scene_recovery():
    image = BUILD / "display-scene.img"
    make_image(image, dict(init="scene-init", console="console", display="display",
                           shell="compositor", scene="compositor", tile="compositor"))
    device = "bochs-display,addr=04.0,xres=1920,yres=1080,vgamem=67108864"
    with monitor() as (flags, execute), boot("display-scene", image, ["-device", device, *flags]) as serial:
        serial.expect("scene ready\r\n")

        def step(data, state, expected):
            serial.process.stdin.write(data)
            serial.process.stdin.flush()
            serial.expect(f"scene {state}\r\n")
            actual = capture(execute, f"scene-{state}", 1920, 1080, first=state == "live")
            if actual != expected:
                raise AssertionError(f"unexpected scene pixels at {state}")

        # Change geometry and client-owned content at runtime. Supply neither
        # again during replacement. Check all pixels, including the overlap.
        initial = b"7Br"
        expected = scene_pixels(*initial)
        step(initial, "live", expected)
        step(b"x", "lost", bytes(1920 * 1080 * 3))
        step(b"r", "restored", expected)
        step(b"z", "updated", scene_pixels(initial[0], ord("z"), initial[2]))
        step(b"A", "focused", scene_pixels(initial[0], ord("z"), ord("A")))


def terminal_grid(lines, focused, *, flow=False, caret=None, lost=False, waiting=False, stopped=False, area=(630, 368, 660, 344), title=None, standalone=False, historical=False):
    # Build the expected grid independently, including all unused cells,
    # the cursor and the title bar. No guest transcript supplies the text.
    font = Path("user/console/ascii.bin").read_bytes()
    ink = [bytes((14 + 210*a//255, 21 + 213*a//255, 32 + 213*a//255)) for a in range(256)]
    accent = bytes((91, 228, 197) if focused else (119, 140, 158))
    if lost or waiting or stopped and focused:
        accent = bytes((255, 180, 72))
    paper = bytes(FOCUSED_TITLE if focused and not (lost or waiting or stopped) else INACTIVE_TITLE)
    if historical:
        paper = ink[0]
    x, y, width, height = area
    columns, rows = (width-80)//13, (height-120)//28
    margin = (width-columns*13)//2
    top = y+64+(height-64-rows*28)//2
    if caret is None:
        caret = (len(lines)-1, min(columns-1, len(lines[-1])))
    expected = []

    # An integer in a test row represents the first scalar in a cluster
    # without a glyph. Check its six hex digits in a single 13x28 cell.
    def fallback(scalar, scan):
        digits = ("75557", "26227", "71747", "71717", "55711", "74717", "74757", "71111",
                  "75757", "75717", "25755", "65656", "74447", "65556", "74647", "74644")
        cell = bytearray(ink[0] * 13)
        for i, digit in enumerate(f"{scalar:06X}"):
            y = scan - 4 - 7*(i//2)
            if 0 <= y < 5:
                bits = int(digits[int(digit, 16)][y])
                for x in range(3):
                    if bits & (4 >> x):
                        start = (2 + 6*(i%2) + x)*3
                        cell[start:start+3] = ink[255]
        return cell

    def line_at(left, top, text, cursor=False):
        for scan in range(28):
            pixels = bytearray()
            for char in text:
                if isinstance(char, int):
                    pixels.extend(fallback(char, scan))
                    continue
                mask = ((ord(char) - 32) * 28 + scan) * 13
                pixels.extend(b"".join(ink[a] for a in font[mask:mask+13]))
            if cursor and 24 <= scan < 27:
                start = caret[1]*13*3
                pixels[start:start+36] = accent*12
            expected.append((((top+scan)*1920+left)*3, pixels))

    def paragraph_at(top, text, cursor):
        # The caller specifies the expected line breaks. Derive each
        # printable glyph's ink bounds from the original console mask.
        scans = [bytearray(ink[0] * (columns * 13)) for _ in range(28)]
        at = 0
        for char in text:
            if char == " ":
                at += 7
                continue
            base = (ord(char)-32)*28*13
            mask = font[base:base+28*13]
            occupied = {i % 13 for i, alpha in enumerate(mask) if alpha}
            for i, alpha in enumerate(mask):
                if alpha:
                    pixel = 3*(at + i%13 - min(occupied))
                    scans[i//13][pixel:pixel+3] = ink[alpha]
            at += max(occupied) - min(occupied) + 3
        for scan, pixels in enumerate(scans):
            if cursor and 3 <= scan < 25:
                pixels[3*at:3*at+6] = accent*2
            expected.append((((top+scan)*1920+x+44)*3, pixels))

    title_top = y + (19 if historical else 6)

    def header_at(left, top, text):
        for scan, pixels in enumerate(header_text(text, paper, ink[255])):
            expected.append((((top+scan)*1920+left)*3, pixels))

    if flow:
        header_at(x+(84 if historical else 36), title_top, "Zosimos  /  Flow")
    for row in range(rows):
        text = lines[row] if row < len(lines) else ""
        if flow:
            paragraph_at(y+92+row*28, text, focused and row == len(lines)-1)
            continue
        cells = list(text) + [" "] * (columns-len(text))
        line_at(x+margin, top+row*28, cells, focused and not stopped and row == caret[0])
    label = "Waiting - Ctrl+]" if waiting else "Input lost - Ctrl+]" if lost else ""
    if historical:
        label = "Focused" if focused else "Inactive"
    if stopped:
        header_at(x+(margin+40 if historical else 36), title_top, "Zosimos Terminal")
        label = "Retry with Ctrl+R" if focused else "Stopped - Ctrl+]"
    if title is not None:
        header_at(x+(margin+40 if historical else 36), title_top, title.ljust(20))
    if historical:
        header_at(x+width-margin-13*len(label), y+(19 if standalone else 34), label)
    elif label:
        header_at(x+width-110-13*len(label), title_top, label)
    elif standalone:
        # The whole former status area, including its dot, is now clear.
        for scan in range(6, 34):
            expected.append((((y+scan)*1920+x+width-margin-125)*3, paper*125))
    expected.append(((y*1920+x)*3, accent*width))
    if historical:
        expected.append((((y+2)*1920+x+1)*3, paper*(width-2)))
    else:
        expected.append((((y+3)*1920+x+3)*3, paper*(width-6)))
    if historical:
        expected.extend(mercury_pixels(1920, x+margin, y, accent, paper))
    else:
        from desktop_pixels import MERCURY
        for j, row in enumerate(MERCURY, y+8):
            expected.append(((j*1920+x+12)*3, b"".join(accent if c == "#" else paper for c in row)))
    return expected


def check_terminal():
    device = "bochs-display,addr=04.0,xres=1920,yres=1080,vgamem=67108864"
    image = BUILD / "terminal.img"
    with monitor() as (flags, execute), boot("display-terminal", image, ["-device", device, *flags]) as serial:
        serial.expect("terminal ready\r\n")
        execute("qmp_capabilities")

        def verify(name, data, lines, focused=True, marker=None):
            if data:
                serial.process.stdin.write(data)
                serial.process.stdin.flush()
            if marker:
                serial.expect(f"terminal {marker}\r\n")
            expected = terminal_grid(lines, focused, standalone=True)
            deadline = time.monotonic() + 10
            while True:
                pixels = capture(execute, f"terminal-{name}", 1920, 1080, first=False)
                if all(pixels[at:at+len(row)] == row for at, row in expected):
                    return pixels
                if time.monotonic() >= deadline:
                    raise AssertionError(f"terminal grid mismatch at {name}")
                time.sleep(0.04)

        prompt = "zosimos> "
        banner = "Zosimos v0.1"
        verify("prompt", b"", [banner, prompt])
        partial = [banner, prompt + "echo h"]
        before = verify("partial", b"echo h", partial)
        verify("inactive", b"\x12", partial, False, "restored inactive")
        # These keystrokes must be discarded. Re-select the window without
        # replaying the input that produced the partial command.
        restored = verify("restored", b"bad\r\x1d", partial, marker="focused")
        if before != restored:
            raise AssertionError("terminal changed across compositor replacement")
        lines = [banner, prompt + "echo hello", "hello", prompt]
        verify("hello", b"ello\r", lines)
        word = "abcdefghijklmnopqrstuvwxyM"
        verify("edited", b"echo abcdefghijklmnopqrstuvwxyz\x7fM\r",
               lines[:-1] + [prompt + "echo " + word, word, prompt])
        verify("scroll", b"echo next\recho last\r",
               ["hello", prompt + "echo " + word, word, prompt + "echo next", "next",
                prompt + "echo last", "last", prompt])
        serial.quiet()


def verify_accel(execute, accel):
    # Require the running VM to match the requested profile, including
    # when QEMU is a wrapper. Availability alone doesn't prove it is in use.
    active = execute("query-kvm")["enabled"]
    if active is not (accel == "kvm"):
        raise AssertionError(f"requested {accel}, QEMU reported KVM enabled={active}")
    return active


def configure_q35(*, serial="stdio", cpus=4, accel=FUNCTIONAL, display="none"):
    os.environ["QEMU_FLAGS"] = shlex.join([
        "-machine", "q35,pit=off,hpet=off,i8042=off", *cpu_flags(accel),
        "-smp", str(cpus), "-m", "2G", "-bios", os.environ["OVMF"], "-display", display,
        "-vga", "none", "-monitor", "none", "-serial", serial, "-no-reboot", "-net", "none",
    ])


if __name__ == "__main__":
    configure_q35()
    make_image(BUILD / "display-test.img",
               {p: p for p in ("init", "console", "display", "shell", "echo", "probe", "fault")})
    for width, height in [(1920, 1080), (3440, 1440)]:
        check(f"{width}x{height}", f"bochs-display,addr=04.0,xres={width},yres={height},vgamem=67108864",
              (width, height), draw=True)
    check_serial_display()
    check_virtio()
    check_service_loss()
    check_scene_recovery()
    check_terminal()
    check("wrong-slot", "bochs-display,addr=03.0,xres=1920,yres=1080,vgamem=67108864", (1920, 1080))
    check("headless")
    check("ramfb", "ramfb")
    # Some OVMF builds expose only firmware BLT here. Test the shell either way.
    check("virtio", "virtio-gpu-pci,disable-legacy=on,addr=08.0,xres=1920,yres=1080", allow_missing=True)
