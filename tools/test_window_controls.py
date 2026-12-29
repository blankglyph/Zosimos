"""Whole-screen checks for the installed paired desktop and its two private drafts."""
import argparse
from hashlib import sha256
from pathlib import Path
import struct
import tempfile
import time
import zipfile

from desktop_pixels import start_button
from mvp import ARCHIVE
from mvp_vm import FUNCTIONAL, flags, select_profile
from test_boot import memory, symbols, tasks
from test_cursor import NE_SW, NW_SE, overlay
from test_display import terminal_grid
from test_floating import LEFT, RIGHT, check, redraw
from test_input_recovery import reopen_after_remap, save_after_remap, scroll_drafts, window_guest
from test_grid import BANNER, PROMPT, empty_desktop, move_pointer
from test_hardware_move import A, profile
from test_mvp import extract_kit, report_kit
from test_offline import machine
from test_recovery import Schedule
from test_startup_memory import spare
from test_system import guest, button, point_at
from volume import Volume

TITLE = "Zosimos  /  Terminal"
MOVE = "Move   Arrows  Enter OK  Esc"
MENU = "Move  Size  Open  Other Close"
SINGLE = (630, 368, 660, 344)
CLOSE_CASES = ("still-menu", "still-drag", "delayed-menu", "delayed-drag", "outgoing-drag")


def expect(g, step, panes, pos=None, *, item=None, text=False, slots=None):
    """Include every pixel of the selected menu item and the stationary pointer."""
    if not panes:
        frame = start_button(empty_desktop())
    elif item is None:
        check(g, step, panes, pos, text=text, slots=slots)
        return
    else:
        frame = redraw(panes, (TITLE,)*(len(panes)-1)+(MENU,), slots=slots)
        (x, y, w, _), _, active, _ = panes[-1]
        assert active
        x += (w-(w-80)//13*13)//2+40+78*item
        for row in range(3):
            at = 3*((y+40+row)*1920+x)
            frame[at:at+195] = bytes((91, 228, 197))*65
    if pos:
        frame = overlay(frame, *pos, text=text)
    pixels = g.verify_pixels(step, [(0, frame)], timeout=6)
    print("Frame", step, sha256(pixels).hexdigest())


def click(g, label, panes, pos, *, menu=False, slots=None):
    move_pointer(g, *pos)
    expect(g, label, panes, pos, item=0 if menu else None, slots=slots)
    button(g, True)
    button(g, False)


def left_menu(g):
    a, b = [BANNER, PROMPT+"echo left"], [BANNER, PROMPT+"echo right"]
    g.type("echo left")
    one = [(SINGLE, a, True, None)]
    click(g, "mark", one, (685, 400))
    click(g, "open", one, (890, 400), menu=True)
    left = (LEFT, a, False, None)
    expect(g, "opened", [left, (RIGHT, [BANNER, PROMPT], True, None)], (890, 400))
    g.type("echo right")
    pair = [left, (RIGHT, b, True, None)]
    click(g, "second", pair, (1045, 400))
    click(g, "other", pair, (1330, 400), menu=True)
    back = [(RIGHT, b, False, None), (LEFT, a, True, None)]
    click(g, "first", back, (325, 400))
    return a, b, back


def controls(g):
    a, b, back = left_menu(g)
    click(g, "close", back, (685, 400), menu=True)
    second = [(SINGLE, b, True, None)]
    click(g, "alone", second, (685, 400), slots=(1,))
    click(g, "close-b", second, (1048, 400), menu=True, slots=(1,))
    click(g, "empty", [], (960, 540))
    expect(g, "reopened", [(SINGLE, b, False, None)], (960, 540), text=True, slots=(1,))
    # Reopening a detached view never grants input by itself.
    g.type("no")
    click(g, "select", [(SINGLE, b, False, None)], (685, 400), slots=(1,))
    expect(g, "selected", second, (685, 400), slots=(1,))
    g.type("y")
    b[-1] += "y"
    expect(g, "typed", second, (685, 400), slots=(1,))
    print("PASS trusted pointer menu, named peer and close, empty desktop and deliberate return")


def held_close(folder, g, close, pos, outgoing):
    """Hold the old pair's last read or the centered survivor's first redraw."""
    plan = Schedule({name: symbols(folder, name) for name in ("kernel", "grid")})
    x = LEFT[0] if outgoing else SINGLE[0]
    plan.stop("grid", f"$rdi == 0x425506 && *(unsigned int*)0x401fe088 == {x} && "
              "*(unsigned int*)0x401fe090 == 660", "scene")
    plan.stop("grid", "$rdi == 4", "renderer")
    plan.delay(.35)
    # Record the first point question and whether collection really happened
    # while the renderer was asleep. A fresh report after the delay cannot pass.
    plan.stop("grid", "$rdi == 4 && $rsi == 0 && *(long long*)0x401fe008 == 144", "input")
    plan.commands.extend(["dump binary memory question 0x401fe010 0x401fe0a0",
                          "if *(long long*)($task+728) == 6", "shell touch collected", "end"])
    with plan.run(folder):
        close()
        until = time.monotonic()+5
        while not (folder/"delayed").exists():
            assert time.monotonic() < until
            time.sleep(.01)
        print("Renderer held at x", x, "sending one position", pos)
        move_pointer(g, *pos)
    raw = (folder/"question").read_bytes()
    header = struct.unpack_from("<4IQ", raw)
    held = (folder/"collected").exists()
    print("Point question (version, count, absolute, reset, ticket)", header,
          "while renderer asleep", held, raw.hex())
    return header, held


def close_survivor(folder, g, menu, delayed, lines, outgoing):
    """Check every pixel, then exercise the same aim without another axis event."""
    def close():
        if menu:
            button(g, True)
            button(g, False)
        else:
            g.key("ctrl", "w")

    pos = (685, 400) if menu else (1730, 505) if delayed else (1626, 495)
    pane = [(SINGLE, lines, True, None)]
    slots = (int(menu),)
    if delayed:
        header, held = held_close(folder, g, close, pos, outgoing)
    else:
        close()
    expect(g, "alone" if menu else "vacant", pane, pos, slots=slots)
    if delayed:
        version, count, absolute, reset, ticket = header
        assert held and version == 11 and 0 < count <= 6 and absolute == 1 and reset == 0 and ticket
    if menu:
        # This press belongs to the surviving window. One click opens one
        # menu. One Escape must return to the focused command line.
        button(g, True)
        button(g, False)
        expect(g, "stationary-click", pane, pos, item=0, slots=slots)
        g.key("esc")
        expect(g, "returned", pane, pos, slots=slots)
    g.type("x")
    lines[-1] += "x"
    expect(g, "typed", pane, pos, slots=slots)


def close_case(folder, name):
    menu = name.endswith("-menu")
    delayed = not name.startswith("still-")
    path = "projects/remap"
    disk = folder/"volume-0.img"
    identity = Volume(disk).identity
    visit = machine(folder, name, profile(A), debug=True) if delayed else guest(folder, name, A)
    with visit as (g, vm):
        execute = g.execute
        positions = []

        def record(command, **args):
            if command == "input-send-event":
                events = args["events"]
                print("Close input", events)
                if any(e["type"] in ("abs", "rel") for e in events):
                    positions.append(events)
            return execute(command, **args)

        g.execute = record
        if menu:
            left, right, back = left_menu(g)
            move_pointer(g, 685, 400)
            expect(g, "close", back, (685, 400), item=0)
        else:
            left, history = scroll_drafts(g, path)
            oldest = history[:6]+["-- earlier output / live below --", history[-1]]
            point_at(g, "thumb", 1626, 640)
            button(g, True)
            point_at(g, "drag", 1626, 495)
            g.verify_pair("applied", 1, left, oldest)
        before = len(positions)
        close_survivor(folder, g, menu, delayed, right if menu else left, name == "outgoing-drag")
        assert len(positions) == before + int(delayed)
        if menu:
            g.key("ctrl", "ret")
            pair = [(LEFT, left, False, None), (RIGHT, right, False, None)]
            expect(g, "reopened", pair, (685, 400))
            g.key("ctrl", "bracket_right")
            expect(g, "fresh", [pair[1], (LEFT, left, True, None)], (685, 400))
            g.type("y")
            left[-1] += "y"
            expect(g, "left-only", [pair[1], (LEFT, left, True, None)], (685, 400))
            assert len(positions) == before + int(delayed)
        else:
            # Only after the full stationary edit may we aim at the old
            # track. Keep the original button down until the peer reopens.
            point_at(g, "old-track", 1626, 640)
            g.key("ctrl", "ret")
            g.verify_pair("reopened", None, left, oldest)
            point_at(g, "return", 1626, 495)
            point_at(g, "bottom", 1626, 640)
            button(g, False)
            g.verify_pair("no-drop", None, left, oldest)
            button(g, True)
            button(g, False)
            g.verify_pair("select", 1, left, oldest)
            g.type("z")
            oldest[-1] += "z"
            history[-1] += "z"
            g.verify_pair("right-only", 1, left, oldest)
            point_at(g, "fresh", 1626, 505)
            button(g, True)
            point_at(g, "restored", 1626, 646)
            button(g, False)
            g.verify_pair("live", 1, left, history[-8:])
            g.key("ret")
            right = history[-6:]+["rightz", PROMPT]
            g.verify_pair("once", 1, left, right)
            g.key("ctrl", "bracket_right")
            save_after_remap(g, vm, left, right)
    if not menu:
        reopen_after_remap(folder, path, name, identity)
    print("PASS", name, "stationary menu, both edits" if menu else "inert old release, fresh drag and cold save")


def resize_refusal(g, *, text):
    """Check the visible corner before any arrow can reveal what Tab selected."""
    a, b = [BANNER, PROMPT], [BANNER, PROMPT+"echo sibling"]
    g.key("ctrl", "ret")
    g.verify_pair("second", 1, a, [BANNER, PROMPT])
    g.type("echo sibling")
    g.verify_pair("draft", 1, a, b)
    g.key("ctrl", "bracket_right")

    def seen(step, rect, title=TITLE, first=True):
        if not text:
            panes = [(RIGHT, b, False, None), (rect, a, True, None)]
            if not first:
                panes = [(rect, a, False, None), (RIGHT, b, True, None)]
            check(g, step, panes, title=(TITLE, title))
            return
        # The full scrollback has a thumb in the margin. Compare both
        # grids, titles, selection and caret independently of that thumb.
        expected = terminal_grid(a[-8:], first, area=rect, title=title)
        expected += terminal_grid(b, not first, area=RIGHT, title=TITLE)
        frame = g.verify_pixels(step, expected, timeout=6)
        print("Frame", step, sha256(frame).hexdigest(), flush=True)

    se = "Size SE   Tab edge  Enter Esc"
    origin = LEFT
    seen("selected", origin)
    if not text:
        # Keep the original 1124 x 696 admission and 1132 x 696 refusal
        # above the strip. The other draft remains at its initial origin.
        g.key("f7")
        for _ in range(3):
            g.key("up")
        g.key("ret")
        origin = (270, 344, 660, 344)
        seen("room", origin)
    if text:
        # 45 columns. Banner, 31 commands with one output row each and
        # the live prompt fill all 64 retained rows. Narrowing to 44 would
        # wrap the first command and silently evict the banner.
        g.key("f8")
        seen("start", LEFT, se)
        g.key("right")
        origin = (270, 368, 668, 344)
        seen("wider", origin, se)
        g.key("ret")
        seen("committed", origin)
        for i in range(31):
            word = "a"*31 if not i else str(i)
            g.type("echo "+word+"\n")
            a[-1] += "echo "+word
            a.extend([word, PROMPT])
            seen("history-"+str(i), origin)
        assert len(a) == 64 and len(a[1]) == 45
    g.type("echo editor")
    a[-1] += "echo editor"
    seen("editing", origin)
    g.key("f8")
    seen("size", origin, se)
    x, y, w, h = origin
    if text:
        reason, key, dx = "Text will not fit  Esc", "left", -8
    else:
        for direction, steps in (("right", 58), ("down", 44)):
            for n in range(1, steps+1):
                g.key(direction)
                if direction == "right":
                    w += 8
                else:
                    h += 8
                if n % 4 == 0 or n == steps:
                    seen(direction+str(n), (x, y, w, h), se)
        assert w*h <= 1024*768 < (w+8)*h
        reason, key, dx = "Too large  Arrows/Esc", "right", 8
    g.key(key)
    for i, edge in enumerate(("SE", "SW", "NW", "NE", "SE", "SW")):
        if i:
            g.key("tab")
        seen("refused-"+str(i)+"-"+edge, (x, y, w, h), "Size "+edge+"  "+reason)
    g.key(key)
    seen("accepted-sw", (x+dx, y, w-dx, h), "Size SW   Tab edge  Enter Esc")
    g.key("esc")
    seen("restored", origin)
    g.type("z")
    a[-1] += "z"
    seen("edited", origin)
    g.key("ctrl", "bracket_right")
    seen("peer", origin, first=False)
    g.type("y")
    b[-1] += "y"
    seen("peer-edited", origin, first=False)
    print("PASS", "text-fit" if text else "capacity", "refusal, four visible corners, SW step, Escape and both edits")


def keyboard(g):
    a, b = [BANNER, PROMPT+"echo left"], [BANNER, PROMPT+"echo right"]
    g.type("echo left")
    g.key("ctrl", "ret")
    g.verify_pair("second", 1, a, [BANNER, PROMPT])
    g.type("echo right")
    first = (LEFT, a, False, None)

    def panes(area):
        return [first, (area, b, True, None)]

    def active(step, area, title=TITLE):
        check(g, step, panes(area), title=(TITLE, title))

    active("right", RIGHT)
    g.key("ctrl", "spc")
    expect(g, "menu", panes(RIGHT), item=0)
    g.key("right")
    expect(g, "choose", panes(RIGHT), item=1)
    g.key("ret")
    se, sw = ("Size "+edge+"   Tab edge  Enter Esc" for edge in ("SE", "SW"))
    active("resize", RIGHT, se)
    g.key("tab")
    active("edge", RIGHT, sw)
    g.key("left")
    g.key("shift", "up")
    active("opposite", (982, 368, 668, 343), sw)
    g.key("esc")
    active("origin", RIGHT)
    g.key("f8")
    for direction in ("left", "left", "up", "up", "up", "up", "up"):
        g.key(direction)
    small = (990, 368, 652, 316)
    active("minimum", small, se)
    g.key("ret")
    active("commit", small)
    g.key("f7")
    g.key("down")
    g.key("shift", "right")
    moved = (991, 376, 652, 316)
    active("move", moved, MOVE)
    g.key("ret")
    active("placed", moved)
    g.key("f6")
    g.key("m")
    g.key("left")
    active("temporary", (983, 376, 652, 316), MOVE)
    g.key("ctrl", "bracket_right")
    check(g, "withdraw", [(moved, b, False, None), (LEFT, a, True, None)])
    g.type("a")
    a[-1] += "a"
    check(g, "first-draft", [(moved, b, False, None), (LEFT, a, True, None)])
    g.key("ctrl", "bracket_right")
    active("returned", moved)
    g.type("b")
    b[-1] += "b"
    active("second-draft", moved)
    print("PASS keyboard-only menu, two corners, minimum, fine step, commit and cancel on switch")
    g.key("ctrl", "w")
    check(g, "last", [(SINGLE, a, True, None)])
    g.key("ctrl", "ret")
    reopened = (990, 368, 652, 316)
    check(g, "unselected", [first, (reopened, b, False, None)])
    g.key("ctrl", "bracket_right")
    active("fresh", reopened)
    g.key("ctrl", "bracket_right")
    check(g, "peer", [(reopened, b, False, None), (LEFT, a, True, None)])
    print("PASS keyboard-only detach, both drafts recovered with fresh focus")


def keyboard_only(folder):
    args = flags("tcg", paired=True, headless=True, pointing=False)
    with machine(folder, "window-keys", args) as (g, vm):
        a, b = [BANNER, PROMPT+"echo one"], [BANNER, PROMPT+"echo two"]
        offline = "Pointer offline"
        g.type("echo one")
        check(g, "one", [(SINGLE, a, True, None)], title=offline)
        g.key("ctrl", "ret")
        check(g, "two", [(LEFT, a, False, None), (RIGHT, [BANNER, PROMPT], True, None)], title=offline)
        g.type("echo two")
        g.key("f7")
        g.key("left")
        box = (982, 368, 660, 344)
        both = [(LEFT, a, False, None), (box, b, True, None)]
        check(g, "step", both, title=(offline, MOVE))
        g.key("ret")
        check(g, "committed", both, title=offline)
        g.key("ctrl", "bracket_right")
        check(g, "back", [(box, b, False, None), (LEFT, a, True, None)], title=offline)
        g.key("ctrl", "bracket_right")
        check(g, "again", both, title=offline)
        print("PASS keyboard navigation and both drafts with no pointing devices")


def withdrawal(folder):
    with window_guest(folder, "adjust-withdraw", profile(A), enabled=True) as (g, vm, link):
        lines = [BANNER, PROMPT+"echo private"]
        g.type("echo private")
        one = [(SINGLE, lines, True, None)]
        check(g, "before", one)
        g.key("f8")
        g.key("right")
        check(g, "preview", [((630, 368, 668, 344), lines, True, None)], title="Size SE   Tab edge  Enter Esc")
        assert link.cancel(2) == 0
        check(g, "cancelled", one)
        g.type("x")
        lines[-1] += "x"
        check(g, "resumed", one)
        print("PASS host focus loss revoked keyboard resize and kept the draft")


def edges(g):
    lines = [BANNER, PROMPT+"echo edge"]
    g.type("echo edge")
    move_pointer(g, 800, 400)
    check(g, "grab", [(SINGLE, lines, True, None)], (800, 400))
    button(g, True)
    move_pointer(g, 0, 0)
    corner = [((0, 0, 660, 344), lines, True, None)]
    check(g, "corner", corner, (0, 0), resize=NW_SE)
    button(g, False)
    move_pointer(g, 900, 720)
    check(g, "visible", corner, (900, 720))
    g.key("f7")
    g.key("left")
    g.key("up")
    check(g, "clamped", corner, (900, 720), title=MOVE)
    g.key("right")
    g.key("shift", "down")
    g.key("ret")
    placed = [((8, 1, 660, 344), lines, True, None)]
    check(g, "back", placed, (900, 720))
    click(g, "mark", placed, (60, 35))
    move_pointer(g, 426, 35)
    expect(g, "holding", placed, (426, 35), item=0)
    button(g, True)
    expect(g, "gone", [], (426, 35))
    g.key("ctrl", "ret")
    fresh = [(SINGLE, lines, False, None)]
    check(g, "new-life", fresh, (426, 35))
    move_pointer(g, 685, 400)
    button(g, False)
    check(g, "release", fresh, (685, 400))
    g.key("ctrl", "bracket_right")
    check(g, "deliberate", [(SINGLE, lines, True, None)], (685, 400))
    print("PASS drag beyond screen, guarded keyboard return and held close across slot reuse")


def inventory(g, folder, kernel):
    # Read only the task and capacity fields already checked by boot_layout.
    # Ignore short-lived requests by comparing stable samples at equal scenes.
    def read(address, n):
        return memory(g, folder, address, n)

    g.execute("stop")
    try:
        counts = sorted((name, sum(t[736+40*i] != 0 for i in range(32))) for name, t in tasks(read, kernel))
        frames = spare(read, kernel)
    finally:
        g.execute("cont")
    print("Free and held frames", frames, "occupied handles", counts)
    return frames, counts


def reuse(g, folder):
    k = symbols(folder, "kernel")
    a, b = [BANNER, PROMPT+"echo front"], [BANNER, PROMPT+"echo back"]
    g.type("echo front")
    one = (637, 368, 660, 344)
    survivor = [(one, a, True, None)]
    check(g, "before", [(SINGLE, a, True, None)])
    g.key("f7")
    g.key("right")
    g.key("shift", "left")
    g.key("ret")
    check(g, "moved", survivor)
    # Neither side has room. The gap directly above fits the full sibling.
    far = (990, 24, 660, 344)
    back = (one, a, False, None)
    away = (32, 32)
    for n in range(3):
        def frame(label, panes, pos=away, **kwargs):
            check(g, f"{n}-{label}", panes, pos, **kwargs)

        g.key("ctrl", "ret")
        if not n:
            frame("pair", [back, (far, [BANNER, PROMPT], True, None)], None)
            g.type("echo back")
        else:
            frame("inactive", [back, (far, b, False, None)])
            g.key("ctrl", "bracket_right")
        pair = [back, (far, b, True, None)]
        frame("restored", pair, away if n else None)
        move_pointer(g, 1150, 56)
        frame("aim", pair, (1150, 56))
        button(g, True)
        move_pointer(g, 797, 400)
        full = [back, (one, b, True, None)]
        frame("cover", full, (797, 400))
        button(g, False)
        # The rear window has no exposed pixel. Its own menu is unnecessary.
        click(g, f"{n}-menu", full, (690, 400))
        click(g, f"{n}-raise", full, (975, 400), menu=True)
        move_pointer(g, *away)
        frame("raised", [(one, b, False, None), (one, a, True, None)], slots=(1, 0))
        # Raise a partly exposed peer while its cover is still adjusting.
        # Closing the peer below must expose the exact pre-gesture bounds.
        g.key("f7")
        g.key("right")
        frame("adjust", [(one, b, False, None), ((645, 368, 660, 344), a, True, None)], title=(TITLE, MOVE), slots=(1, 0))
        g.key("ctrl", "bracket_right")
        frame("return", full)
        # The upper grip can exceed the pixel budget without hitting the bar.
        move_pointer(g, 1294, 370)
        frame("corner", full, (1294, 370), resize=NE_SW)
        button(g, True)
        move_pointer(g, 1786, 2)
        refused = (TITLE, "Window too large")
        frame("refused", full, (1786, 2), title=refused)
        button(g, False)
        move_pointer(g, *away)
        frame("released", full, title=refused)
        current = inventory(g, folder, k)
        if n:
            assert current == opened
        else:
            opened = current
        g.key("ctrl", "w")
        frame("survivor", survivor)
        current = inventory(g, folder, k)
        if n:
            assert current == closed
        else:
            closed = current
    assert opened[0][0] < closed[0][0] and len(opened[1]) == len(closed[1])+1
    g.type("z")
    a[-1] += "z"
    check(g, "still-live", survivor, away)
    print("PASS three complete overlaps, pointer retrieval, refusal, retirement and identical resource counts")


def window_controls():
    with tempfile.TemporaryDirectory() as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp).resolve()
        extract_kit(kit, folder)
        report_kit(folder)
        keyboard_only(folder)
        withdrawal(folder)
        for reason in ("capacity", "text"):
            with guest(folder, "workspace-refusal-"+reason, A) as (g, vm):
                resize_refusal(g, text=reason == "text")
        for test in (edges, keyboard, controls, reuse):
            with guest(folder, "workspace-"+test.__name__, A) as (g, vm):
                if test == reuse:
                    test(g, folder)
                else:
                    test(g)


def main():
    assert __debug__
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--close", choices=CLOSE_CASES, help="run just one survivor case")
    args = parser.parse_args()
    select_profile(FUNCTIONAL)
    if not args.close:
        window_controls()
    for name in (args.close,) if args.close else CLOSE_CASES:
        with tempfile.TemporaryDirectory() as tmp, zipfile.ZipFile(ARCHIVE) as kit:
            folder = Path(tmp).resolve()
            extract_kit(kit, folder)
            report_kit(folder)
            close_case(folder, name)


if __name__ == "__main__":
    main()
