"""Ordinary paired grid. An unwrapped draft must leave all three history controls usable."""
from hashlib import sha256
from pathlib import Path
import tempfile

from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_grid import BANNER, PROMPT
from test_hardware_move import A
from test_input_selection import shutdown
from test_offline import NOTE, stored
from test_offline_functional import install
from test_system import button, guest, point_at


def exercise(folder):
    before, _, digest = install(folder, name="shortened-install")
    left = [BANNER, PROMPT+"echo ct"]
    history = []
    with guest(folder, "shortened", A) as (g, vm):
        def check(step, rows, caret, track, active=1):
            frame = g.verify_pair(step, active, left, rows, caret=caret)
            # The upper arrow's apex. Keep the pointer clear of this pixel.
            off = (473*1920+1626)*3
            color = (183, 203, 220) if track else (14, 21, 32)
            assert frame[off:off+3] == bytes(color), step
            print("View", step, "active", active, "caret", caret, "track", track, flush=True)

        g.type("echo ct")
        g.key("left")
        g.lines = left
        g.verify("before", caret=(1, 15))
        g.key("ctrl", "ret")
        g.verify_pair("both", 1, left, [BANNER, PROMPT])
        g.type("clear\n")
        g.verify_pair("clean", 1, left, [PROMPT])
        for i in range(9):
            label = f"r{i:02d}"
            g.type("echo "+label+"\n")
            history.extend([PROMPT+"echo "+label, label])
            g.verify_pair("output-"+label, 1, left, (history+[PROMPT])[-8:])
        point_at(g, "aim", 1020, 505)
        draft = "echo "+"0123456789"*25
        line = PROMPT+draft
        rows = [line[i:i+44] for i in range(0, len(line), 44)]
        assert len(draft) == 255 and len(rows) == 6
        marker = ["-- earlier output / live below --"]
        g.type(draft)
        check("six", history[-2:]+rows, (7, 43), True)
        g.key("shift", "pgup")
        check("previous", history[15:16]+marker+rows, (7, 43), True)
        g.type("a")
        seven = history[-1:]+rows+["a"]
        check("seven", seven, (7, 1), False)
        g.key("shift", "pgup")
        g.key("backspace")
        live = history[-1:]+rows+[""]
        earlier = history[16:17]+marker+rows
        check("shortened", live, (6, 43), True)
        g.key("shift", "pgup")
        check("page", earlier, (7, 43), True)
        g.key("home")
        check("home", earlier, (2, 9), True)
        g.key("shift", "pgdn")
        check("live", live, (1, 9), True)
        point_at(g, "arrow", 1626, 476)
        button(g, True)
        button(g, False)
        point_at(g, "away", 1020, 505)
        check("margin", earlier, (2, 9), True)
        g.key("shift", "pgdn")
        g.key("end")
        check("end", live, (6, 43), True)

        # A held drag must end when its control disappears, even if a
        # second edit makes the control return before button release.
        point_at(g, "grip", 1626, 640)
        button(g, True)
        point_at(g, "oldest", 1626, 495)
        check("drag", history[:1]+marker+rows, (7, 43), True)
        g.type("a")
        check("no-room", seven, (7, 1), False)
        g.key("backspace")
        check("again", live, (6, 43), True)
        point_at(g, "old-motion", 1626, 560)
        button(g, False)
        point_at(g, "wheel", 1020, 505)
        g.key("home")
        check("cancelled", live, (1, 9), True)
        g.key("ctrl", "bracket_right")
        check("left", live, (1, 15), True, 0)
        button(g, True, "wheel-up")
        button(g, False, "wheel-up")
        check("inactive", earlier, (1, 15), True, 0)
        g.type("a")
        left[-1] = PROMPT+"echo cat"
        check("insert", earlier, (1, 16), True, 0)
        button(g, True, "wheel-down")
        button(g, False, "wheel-down")
        check("return", live, (1, 16), True, 0)
        g.key("ret")
        left.extend(["cat", PROMPT])
        g.verify_pair("one-result", 0, left, live)
        cmd = f'write @{NOTE} "my base"'
        g.type(cmd+"\n")
        left[-1] += cmd
        left.extend(["saved revision 2 (durable)", PROMPT])
        g.verify_pair("saved", 0, left, live)
        shutdown(g, vm)

    disk = folder/"volume-0.img"
    after = stored(disk)
    assert after == dict(before, revision=2, generation=before["generation"]+1, text=b"my base")
    with guest(folder, "shortened-cold", A) as (g, vm):
        g.submit("read", "read @"+NOTE, "my base")
        g.submit("installed", "greet", "Hello from a local application!")
        shutdown(g, vm)
    assert stored(disk) == after and sha256((folder/"boot.img").read_bytes()).digest() == digest
    print("PASS shortened draft, three controls, cancelled drag, sibling command and cold revision 2")


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Scrollback checks require Python assertions")
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        exercise(Path(tmp).resolve())
