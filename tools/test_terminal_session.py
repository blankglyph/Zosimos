"""Replace the terminal view while the original session runs."""
import time

from test_display import BUILD, boot, capture, configure_q35, monitor, terminal_grid


def check_session():
    image = BUILD / "terminal.img"
    device = "bochs-display,addr=04.0,xres=1920,yres=1080,vgamem=67108864"
    with monitor() as (flags, execute), boot("terminal-session", image, ["-device", device, *flags]) as serial:
        serial.expect("terminal ready\r\n")
        execute("qmp_capabilities")

        def send(data, marker):
            serial.process.stdin.write(data)
            serial.process.stdin.flush()
            if marker:
                serial.expect(marker + "\r\n")

        def verify(name, lines, focused, *, flow=False):
            expected = terminal_grid(lines, focused, flow=flow, standalone=True)
            deadline = time.monotonic() + 10
            while True:
                pixels = capture(execute, "session-" + name, 1920, 1080, first=False)
                if all(pixels[at:at+len(row)] == row for at, row in expected):
                    return pixels
                if time.monotonic() > deadline:
                    raise AssertionError(f"terminal session mismatch at {name}")
                time.sleep(0.04)

        def detach(key=b"\x14"):
            send(key, "view detached")
            blank = capture(execute, "session-detached", 1920, 1080, first=False)
            if blank != bytes((27, 40, 57)) * (1920 * 1080):
                raise AssertionError("previous view still visible")

        prompt = "zosimos> "
        banner = "Zosimos v0.1"
        send(b"echo h", None)
        partial = [banner, prompt + "echo h"]
        before = verify("partial", partial, True)
        detach()
        send(b"\x1d", "view inactive")
        verify("inactive", partial, False)
        send(b"bad\r\x1d", "terminal focused")
        if verify("reattached", partial, True) != before:
            raise AssertionError("replacement view changed the partial command")
        send(b"ello\r", None)
        complete = [banner, prompt + "echo hello", "hello", prompt]
        verify("hello", complete, True)
        detach()
        send(b"\x05", "writer finished")
        send(b"\x15", "text checked")
        send(b"\x1d", "view inactive")
        # External echo wrote while no view existed. The prompt was already
        # on screen, so its output continues on the same line.
        # The second writer cannot erase, read, or print a malformed prefix.
        # ASCII cells and hex fallback glyphs. Wide clusters reserve a
        # second column. The accent and joined emoji span several writes.
        sample = ["A", 0xE9, 0x1F680, " ", 0x1B, "[", "2", "J", 8, "X",
                  0x65, 0x4E2D, " ", 0x1F469, " ", "!"]
        after = complete[:-1] + [prompt + "detached", sample, ""]
        inactive = verify("background", after, False)
        # The same session can survive a compositor fault and an ordinary
        # window close after the two forced view failures.
        send(b"\x12", "terminal restored inactive")
        if verify("compositor", after, False) != inactive:
            raise AssertionError("detached output lost across compositor fault")
        detach(b"\x04")
        send(b"\x1d", "view inactive")
        if verify("reopened", after, False) != inactive:
            raise AssertionError("terminal state lost across normal close")
        send(b"\x1d", "terminal focused")
        send(b"echo resumed\r", None)
        grid = after[:-1] + ["echo resumed", "resumed", prompt]
        original = verify("resumed", grid, True)

        # The other session owns a different shell and paragraph history.
        send(b"\x06", "flow inactive")
        verify("flow-start", [banner, prompt], False, flow=True)
        send(b"bad\r\x1d", "terminal focused")
        text = "file.ini WAVE.png printed twice"
        send(b"echo " + text.encode() + b"x\x08\r", None)
        wide = [banner, prompt + "echo " + text, text, prompt]
        flowed = verify("flow-wide", wide, True, flow=True)
        send(b"\x17", "flow rewrapped")
        narrow = [banner, prompt + "echo file.ini ", "WAVE.png printed twice",
                  "file.ini WAVE.png ", "printed twice", prompt]
        verify("flow-narrow", narrow, True, flow=True)
        send(b"\x17", "flow rewrapped")
        if verify("flow-wide-again", wide, True, flow=True) != flowed:
            raise AssertionError("reflow changed the original text")
        detach()
        send(b"\x1d", "view inactive")
        verify("flow-replaced", wide, False, flow=True)
        send(b"\x06", "grid inactive")
        send(b"bad\r\x1d", "terminal focused")
        if verify("grid-return", grid, True) != original:
            raise AssertionError("session switch changed the grid")
        send(b"\x06", "flow inactive")
        send(b"\x1d", "terminal focused")
        if verify("flow-return", wide, True, flow=True) != flowed:
            raise AssertionError("session switch changed the flowing terminal")
        serial.quiet()


if __name__ == "__main__":
    configure_q35()
    check_session()
