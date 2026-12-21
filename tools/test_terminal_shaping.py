"""Compare the guest's positioned text with a separate host hb-shape run."""
import json
import subprocess
import time

from test_display import BUILD, boot, capture, configure_q35, monitor

INK = [bytes((14 + 210*a//255, 21 + 213*a//255, 32 + 213*a//255)) for a in range(256)]


def expected_line(text, face, flow, columns):
    # The host chooses the expected face explicitly. It never consults
    # the guest's selection, glyph IDs, advances or coverage results.
    args = ["hb-shape", "--no-glyph-names", "--output-format=json",
            "--font-size=1280" if face == "grid" else "--font-size=1024"]
    if not flow:
        args.append("--features=liga=0,clig=0")
    glyphs = json.loads(subprocess.check_output([*args, BUILD / f"{face}.ttf", text]))
    if not glyphs or any(g["g"] == 0 for g in glyphs):
        raise AssertionError(f"host fixture missing glyphs for {text}")
    total = sum(g["ax"] for g in glyphs)
    natural = (total+32)//64
    width = natural if flow else columns*13
    mask = (BUILD / f"{face}.mask").read_bytes()
    rows = [bytearray(572) for _ in range(28)]
    pen = 0
    for glyph in glyphs:
        left = pen + glyph["dx"]
        if face == "grid":
            left = left*width*64//total
        left = (left+32)//64 - 8
        top = -3 - int(glyph["dy"]/64)
        index = glyph["g"]*1024
        for i, a in enumerate(mask[index:index+1024]):
            x, y = left+i%32, top+i//32
            if face in ("arab", "indic") and not flow:
                if not 0 <= x < natural:
                    continue
                x = x*width//natural if natural > width else x+(width-natural)//2
            if 0 <= x < width and 0 <= y < len(rows):
                rows[y][x] = max(rows[y][x], a)
        pen += glyph["ax"]
    if not any(any(row) for row in rows):
        raise AssertionError("empty host reference")
    return [b"".join(INK[v] for v in row) for row in rows]


def check_shaping():
    device = "bochs-display,addr=04.0,xres=1920,yres=1080,vgamem=67108864"
    with monitor() as (flags, execute), boot("shaping", BUILD / "shaped-terminal.img", ["-device", device, *flags]) as serial:
        serial.expect("terminal ready\r\n")
        execute("qmp_capabilities")

        def send(data, marker):
            serial.process.stdin.write(data)
            serial.process.stdin.flush()
            serial.expect(marker + "\r\n")

        def verify(name, flow):
            primary = "flow" if flow else "grid"
            expected = []
            for row, (text, face, cols) in enumerate([
                    ("file.ini", primary, 8), ("WAVE.png", primary, 8),
                    ("office", primary, 6), ("سلام", "arab", 4), ("क्षि", "indic", 1)], 2):
                expected.append((row, text, expected_line(text, face, flow, cols)))
            deadline = time.monotonic() + 8
            while True:
                pixels = capture(execute, "shaping-" + name, 1920, 1080, first=False)
                failed = []
                # Scanout is updated in rows. Wait for the last row's
                # cursor too, even once the text above it already matches.
                cursor = ((460 + 7*28 + (3 if flow else 24))*1920 + 674)*3
                accent = bytes((91, 228, 197)) * (2 if flow else 12)
                if pixels[cursor:cursor+len(accent)] != accent:
                    failed.append(("cursor", 7))
                for row, text, scans in expected:
                    for i, scan in enumerate(scans):
                        at = ((460 + row*28 + i)*1920 + 674)*3
                        if pixels[at:at+len(scan)] != scan:
                            failed.append((text, i))
                            break
                if not failed:
                    return pixels
                if time.monotonic() > deadline:
                    raise AssertionError(f"{name} mismatched lines and scans: {failed}")
                time.sleep(0.05)

        send(b"\x07", "font sample sent")
        grid = verify("grid", False)
        send(b"\x06", "flow inactive")
        send(b"\x1d", "terminal focused")
        send(b"\x07", "font sample sent")
        verify("flow", True)
        send(b"\x06", "grid inactive")
        send(b"\x1d", "terminal focused")
        if verify("restored", False) != grid:
            raise AssertionError("replacement changed shaped grid pixels")
        serial.quiet()


if __name__ == "__main__":
    configure_q35()
    check_shaping()
