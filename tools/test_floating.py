"""Check complete overlapping desktop images on the ordinary paired kit."""
from hashlib import sha256
from pathlib import Path
import struct
import tempfile
import time
import zipfile

from mvp import ARCHIVE
from mvp_vm import FUNCTIONAL, select_profile
from test_cursor import DESKTOP, EW, NS, NW_SE, NE_SW, overlay
from test_display import FOCUSED_TITLE, terminal_grid
from desktop_pixels import strip, title_icons, window_edges
from test_grid import BANNER, PROMPT, editor_caret, editor_rows, move_pointer
from test_hardware_move import A, profile
from test_boot import symbols
from test_input_recovery import exit_on_reply, window_guest
from test_input_selection import MESSAGE, PAYLOAD
from test_recovery import Schedule
from test_offline import machine
from test_mvp import extract_kit, report_kit
from test_system import guest, button
from volume import Volume

LEFT = (270, 368, 660, 344)
RIGHT = (990, 368, 660, 344)
BG = bytes((14, 21, 32))
BORDER = bytes((55, 72, 92))
MARK = (".##.           .##.", " ##.           .## ", " ###           ### ",
        " .##.         .##. ", "  ###.       .###  ", "  .###.     .###.  ",
        "   .###########.   ", "    .#########.    ", "    .#########.    ",
        "   .###########.   ", "  .###.     .###.  ", " .###         ###. ",
        " ###           ### ", ".##.           .##.", ".##             ##.",
        *("###             ###",)*3, ".##             ##.", ".##.           .##.",
        " ###           ### ", " .###         ###. ", "  .###.     .###.  ",
        "   .###########.   ", "    .#########.    ", "      ..###..      ",
        *("        ###        ",)*2, *("   #############   ",)*3, *("        ###        ",)*4)


def redraw(panes, title="Zosimos  /  Terminal", *, slots=None, maximized=(), floating=True, pressed=None):
    """Full reference independent of the damage list, renderer job and viewport."""
    frame = bytearray(DESKTOP*(1920*1080))

    def paint(x, y, run):
        start = 3*(1920*y+x)
        frame[start:start+len(run)] = run

    for index, (area, lines, active, caret) in enumerate(panes):
        x, y, w, h = area
        cols = (w-80)//13
        assert all(len(line) <= cols for line in lines)
        margin = (w-cols*13)//2
        accent = bytes((91, 228, 197) if active else (119, 140, 158))
        paper = bytes(FOCUSED_TITLE) if active else BG
        edge = bytes((a+b)//2 for a, b in zip(paper, accent))
        header = BORDER + paper*(w-2) + BORDER
        body = BORDER + BG*(w-2) + BORDER
        for row in range(h):
            paint(x, y+row, header if row < 47 else body)
        paint(x, y+1, accent*w)
        paint(x, y+47, bytes((41, 55, 72))*w)
        paint(x, y+h-1, BORDER*w)
        for j, row in enumerate(MARK):
            paint(x+margin+2, y+6+j, b"".join({"#": accent, ".": edge, " ": paper}[c] for c in row))
        label = title[index] if isinstance(title, tuple) else title
        for at, run in terminal_grid(lines, active, caret=caret, area=area, title=label):
            frame[at:at+len(run)] = run
        if floating:
            window_edges(frame, area, tuple(paper), terminal=True)
            button = pressed[1] if pressed and index == pressed[0] else None
            title_icons(frame, area, index in maximized, button)
    # Older journeys leave the first slot on the left. Tests that
    # cross, coincide or start with only slot two supply explicit IDs.
    if slots is None:
        slots = sorted(range(len(panes)), key=lambda i: panes[i][0][0])
    if slots:
        assert len(slots) == len(panes)
        active = next((i for i, pane in zip(slots, panes) if pane[2]), None)
        warning = title if title in ("Release buttons", "F11 resume pointer", "F11 spare pointer") else None
        strip(frame, slots, active, warning=warning)
    return frame


def check(g, step, panes, pos=None, *, resize=None, text=False, slots=None, title="Zosimos  /  Terminal"):
    expected = redraw(panes, title, slots=slots, floating=slots != ())
    if pos is not None:
        expected = overlay(expected, *pos, text=text, resize=resize)
    frame = g.verify_pixels(step, [(0, expected)], timeout=6)
    print("Frame", step, sha256(frame).hexdigest(), flush=True)


def wrap(line, area):
    columns = (area[2]-80)//13
    return [BANNER]+[line[i:i+columns] for i in range(0, len(line), columns)]


def journey(g):
    left = [BANNER, PROMPT+"echo kept"]
    draft = PROMPT+"echo first second third fourth fifth sixth seventh eighth"
    g.type(left[-1][len(PROMPT):])
    g.lines = left
    g.verify("kept")
    g.key("ctrl", "ret")
    g.verify_pair("pair", 1, left, [BANNER, PROMPT])
    g.type(draft[len(PROMPT):])
    g.verify_pair("wrapped", 1, left, wrap(draft, RIGHT))
    g.key("ctrl", "bracket_right")
    before = [(RIGHT, wrap(draft, RIGHT), False, None), (LEFT, left, True, None)]
    check(g, "initial", before)
    # The last row of the shared 48-pixel title still starts a move.
    move_pointer(g, 1160, 415)
    check(g, "grip", before, (1160, 415))
    button(g, True)
    move_pointer(g, 860, 425)
    area = (690, 378, 660, 344)

    def panes(rect):
        return [(LEFT, left, False, None), (rect, wrap(draft, rect), True, None)]

    check(g, "held", panes(area), (860, 425))
    button(g, False)
    g.type("s")
    draft += "s"
    check(g, "raised", panes(area), (860, 425))
    print("PASS inactive title selects, raises and overlaps in one gesture", flush=True)

    normal = "Zosimos  /  Terminal"
    limit = (normal, "Window too large")
    label = normal

    def grip(step, edge, dx, dy, mask, *, cancel=False, refuse=False):
        nonlocal area, label
        x, y, w, h = area
        a = x+(2 if "w" in edge else w-3 if "e" in edge else w//2)
        b = y+(2 if "n" in edge else h-3 if "s" in edge else h//2)
        move_pointer(g, a, b)
        check(g, step+"-aim", panes(area), (a, b), resize=mask, title=label)
        button(g, True)
        move_pointer(g, a+dx, b+dy)
        rect = (x+dx*("w" in edge), y+dy*("n" in edge),
                w+dx*(-1 if "w" in edge else 1), h+dy*(-1 if "n" in edge else 1))
        label = limit if refuse else normal
        if refuse:
            check(g, step+"-refused", panes(area), (a+dx, b+dy), title=label)
        else:
            check(g, step+"-held", panes(rect), (a+dx, b+dy), resize=mask)
        if cancel:
            g.key("esc")
        elif not refuse:
            area = rect
        button(g, False)
        move_pointer(g, 50, 50)
        check(g, step, panes(area), (50, 50), title=label)

    for edge, dx, dy, shape in (("e", 130, 0, EW), ("s", 0, 56, NS), ("w", -39, 0, EW),
                                ("n", 0, -28, NS), ("ne", 13, -28, NE_SW),
                                ("se", -26, 28, NW_SE), ("sw", 13, -28, NE_SW),
                                ("nw", 26, 28, NW_SE)):
        grip(edge, edge, dx, dy, shape)
    print("PASS all eight grips, wrapping, exposed pixels, draft and caret", flush=True)
    grip("escape", "se", 55, 47, NW_SE, cancel=True)
    g.type("z")
    draft += "z"
    check(g, "after-escape", panes(area), (50, 50))
    print("PASS Escape restores origin and preserves editing", flush=True)
    # Reach the widest supported size, then exhaust the fixed pixel pool.
    # Both dimensions of the second offer are otherwise legal.
    grip("wide", "e", 1152-area[2], 0, EW)
    grip("budget", "s", 0, 720-area[3], NS, refuse=True)
    grip("recovered", "s", 0, 476-area[3], NS)
    g.type("x")
    draft += "x"
    check(g, "usable", panes(area), (50, 50))
    print("PASS rejected over-budget allocation, next legal request and continued editing", flush=True)
    # The same patch of overlapping text must follow stacking in both directions.
    move_pointer(g, 810, 505)
    check(g, "overlap", panes(area), (810, 505), text=True)
    button(g, True)
    button(g, False)
    g.type("r")
    draft += "r"
    check(g, "top-only", panes(area), (810, 505), text=True)
    move_pointer(g, 380, 505)
    check(g, "exposed", panes(area), (380, 505), text=True)
    button(g, True)
    button(g, False)
    front = [(area, wrap(draft, area), False, None), (LEFT, left, True, None)]
    check(g, "front", front, (380, 505), text=True)
    move_pointer(g, 810, 505)
    check(g, "overlap-again", front, (810, 505), text=True)
    button(g, True)
    button(g, False)
    g.type("l")
    left[-1] += "l"
    check(g, "other-only", front, (810, 505), text=True)
    print("PASS same overlap pixel selects only its current front client", flush=True)


class Replacement:
    """Observe both worker jobs. Exit only after staging the first resized frame."""
    def __init__(self, target):
        self.target = target

    @staticmethod
    def capture(plan, name):
        plan.commands.append(f"dump binary memory {name} {PAYLOAD:#x} {PAYLOAD+504:#x}")

    def control(self, plan):
        # At BUFFER_READ the worker still has the original COMPOSE packet.
        # The focused right terminal is layer 1. Ignore intervening cue paints.
        plan.stop("grid", f"$rdi == 0x425503 && *(unsigned int*){PAYLOAD+152:#x} == {self.target}", "renderer")
        self.capture(plan, "first.job")

    def retirement(self, plan):
        self.capture(plan, "first.receipt")
        plan.stop("grid", "$rdi == 0x425503", "renderer")
        self.capture(plan, "retry.job")
        plan.stop("grid", "$rdi == 4", "renderer")
        self.capture(plan, "retry.receipt")

    @staticmethod
    def verify(folder, area):
        def job(name):
            packet = (folder/(name+".job")).read_bytes()
            assert (folder/(name+".receipt")).read_bytes()[:104] == packet[:104]
            generation, serial, owner, allocation, sequence, read = struct.unpack_from("<6Q", packet)
            assert (owner, allocation, sequence, read) == (generation, 2, serial, serial)
            assert generation and serial
            assert struct.unpack_from("<4I", packet, 120) == LEFT
            assert struct.unpack_from("<4I", packet, 144) == area
            return generation, serial, packet[104:]
        first, seq, layers = job("first")
        second, new_seq, retry = job("retry")
        assert second > first and new_seq > seq and layers == retry
        print(f"Renderer exit after staging {first}/{seq}, retry {second}/{new_seq}, identical layout", flush=True)


def replacement(folder):
    images = {"grid": symbols(folder, "grid")}
    with machine(folder, "resize-worker", profile(A), debug=True) as (g, vm):
        left, right = [BANNER, PROMPT+"echo left"], [BANNER, PROMPT+"echo right"]
        g.type("echo left")
        g.lines = left
        g.verify("left")
        g.key("ctrl", "ret")
        g.verify_pair("open", 1, left, [BANNER, PROMPT])
        g.type("echo right")
        g.verify_pair("right", 1, left, right)
        move_pointer(g, 1647, 560)
        before = [(LEFT, left, False, None), (RIGHT, right, True, None)]
        check(g, "resize-start", before, (1647, 560), resize=EW)
        button(g, True)
        area = (990, 368, 790, 344)
        exit_on_reply(folder, images, "grid", lambda: move_pointer(g, 1777, 560),
                      label="renderer", observation=Replacement(area[2]))
        Replacement.verify(folder, area)
        after = [(LEFT, left, False, None), (area, right, True, None)]
        check(g, "restored", after, (1777, 560), resize=EW)
        button(g, False)
        move_pointer(g, 50, 50)
        g.type("z")
        right[-1] += "z"
        check(g, "right-edit", after, (50, 50))
        g.key("ctrl", "bracket_right")
        switched = [(area, right, False, None), (LEFT, left, True, None)]
        check(g, "fresh-focus", switched, (50, 50))
        g.type("y")
        left[-1] += "y"
        check(g, "left-edit", switched, (50, 50))
        print("PASS resized worker replacement, focus, both live drafts and continued editing", flush=True)


def save(folder):
    path = "projects/float"
    with guest(folder, "resize-save", A) as (g, vm):
        def throttle(rate):
            g.execute("block_set_io_throttle", device="data0", bps=0, bps_rd=0, bps_wr=0,
                      iops=0, iops_rd=0, iops_wr=rate)

        def writes():
            disk, = [b for b in g.execute("query-blockstats") if b["device"] == "data0"]
            return disk["stats"]["wr_operations"]

        g.submit("write", f"write @{path} base", "saved revision 1 (durable)")
        g.clear("empty")
        g.edit("edit", f"edit @{path}", "base")
        g.type("my ")
        left, right = g.lines, [BANNER, PROMPT]
        left[-6:] = editor_rows("my base", column=3)
        g.verify("draft")
        g.key("ctrl", "ret")
        g.verify_pair("second", 1, left, right)
        g.type("echo sibling")
        right[-1] += "echo sibling"
        g.verify_pair("sibling", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("back", 0, left, right)
        move_pointer(g, 927, 500)
        check(g, "own-grip", [(RIGHT, right, False, None), (LEFT, left, True, editor_caret(left))],
              (927, 500), resize=EW)
        button(g, True)
        move_pointer(g, 1057, 500)
        area = (270, 368, 790, 344)

        def editor():
            return [(RIGHT, right, False, None), (area, left, True, editor_caret(left))]

        check(g, "wider", editor(), (1057, 500), resize=EW)
        g.type("new ")
        left[-6:] = editor_rows("my new base", column=7)
        check(g, "edit-held", editor(), (1057, 500), resize=EW)
        button(g, False)
        move_pointer(g, 1210, 400)
        check(g, "ready", editor(), (1210, 400))
        start = writes()
        throttle(3)
        g.key("ctrl", "s")
        left[-6:] = editor_rows("my new base", column=7, status="Saving... You can keep editing.")
        check(g, "saving", editor(), (1210, 400))
        button(g, True)
        move_pointer(g, 1080, 430)
        peer = (860, 398, 660, 344)

        def raised():
            return [(area, left, False, None), (peer, right, True, None)]

        check(g, "over", raised(), (1080, 430))
        button(g, False)
        move_pointer(g, 1517, 739)
        check(g, "peer-grip", raised(), (1517, 739), resize=NW_SE)
        button(g, True)
        move_pointer(g, 1543, 767)
        peer = (860, 398, 686, 372)
        check(g, "resize-over", raised(), (1543, 767), resize=NW_SE)
        button(g, False)
        # The sibling has keyboard focus. Move it, then undo the preview
        # without ending or retargeting the editor's publication.
        move_pointer(g, 40, 40)
        check(g, "keys-ready", raised(), (40, 40))
        g.key("f7")
        g.key("left")
        peer = (852, 398, 686, 372)
        check(g, "keys-during-save", raised(), (40, 40),
              title=("Zosimos  /  Terminal", "Move   Arrows  Enter OK  Esc"))
        g.key("esc")
        peer = (860, 398, 686, 372)
        check(g, "cancel-during-save", raised(), (40, 40))
        middle = writes()
        throttle(0)
        left[-6:] = ["saved revision 2 (durable)", PROMPT]
        move_pointer(g, 40, 40)
        check(g, "published", raised(), (40, 40))
        end = writes()
        assert start < middle < end, (start, middle, end)
        print(f"Move and resize confirmed after {middle-start} of {end-start} save writes", flush=True)
        g.type("z")
        right[-1] += "z"
        check(g, "sibling-edit", raised(), (40, 40))
        g.key("ctrl", "bracket_right")
        check(g, "revealed", [(peer, right, False, None), (area, left, True, None)], (40, 40))
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    disk = Volume(folder/"volume-0.img")
    disk.verify()
    assert disk.read(path) == b"my new base"
    with guest(folder, "resize-cold", A) as (g, vm):
        g.submit("reopen", f"read @{path}", "my new base")
    print("PASS wider editor, sibling move and resize during publication, durable cold reopen", flush=True)


def interrupted(folder):
    with window_guest(folder, "resize-withdraw", profile(A), enabled=True) as (g, vm, link):
        left = [BANNER, PROMPT+"echo left"]
        right = [BANNER, PROMPT+"echo right"]
        g.type("echo left")
        g.lines = left
        g.verify("left")
        g.key("ctrl", "ret")
        g.verify_pair("pair", 1, left, [BANNER, PROMPT])
        g.type("echo right")
        g.verify_pair("right", 1, left, right)
        area = RIGHT

        def panes():
            return [(LEFT, left, False, None), (area, right, True, None)]

        for reason, code in (("leave", 1), ("blur", 2), ("restart", 3)):
            x, y, w, h = area
            move_pointer(g, x+w-3, 530, console=True)
            check(g, reason+"-aim", panes(), (x+w-3, 530), resize=EW)
            button(g, True)
            move_pointer(g, x+w+36, 530, console=True)
            area = (x, y, w+39, h)
            check(g, reason+"-live", panes(), (x+w+36, 530), resize=EW)
            assert link.cancel(code) == 0
            check(g, reason+"-withdraw", panes(), title="Release buttons")
            button(g, False)
            move_pointer(g, 63, 51, console=True)
            check(g, reason+"-neutral", panes(), (63, 51))
            g.type("x")
            right[-1] += "x"
            check(g, reason+"-typed", panes(), (63, 51))
        print("PASS leave, focus loss and restart cancel each held resize, fresh gestures and typing", flush=True)


def delayed(folder):
    """A prepared frame arrives after Escape and a new draft have superseded it."""
    images = {k: symbols(folder, k) for k in ("kernel", "grid-view")}
    with machine(folder, "resize-slow", profile(A), debug=True) as (g, vm):
        left = [BANNER, PROMPT+"echo first"]
        right = [BANNER, PROMPT+"echo other"]
        g.type("echo first")
        g.lines = left
        g.verify("draft")
        g.key("ctrl", "ret")
        g.verify_pair("pair", 1, left, [BANNER, PROMPT])
        g.type("echo other")
        g.verify_pair("other", 1, left, right)
        panes = [(LEFT, left, False, None), (RIGHT, right, True, None)]
        move_pointer(g, 1647, 530)
        check(g, "aim", panes, (1647, 530), resize=EW)
        button(g, True)
        # Sleep only the view, after reflow and before the ordinary PAINT.
        # Require the actual offer and an amber outline over the old content.
        plan = Schedule(images)
        plan.stop("grid-view", f"$rdi == 2 && *(long long*){MESSAGE:#x} == 13 && "
                  f"*(unsigned int*){PAYLOAD+24:#x} == 790", "reader2")
        plan.delay(1.5)
        with plan.run(folder) as finish:
            move_pointer(g, 1777, 530)
            finish()
        for path in ("armed", "delayed"):
            (folder/path).unlink()
        old = redraw(panes)
        amber = bytes((255, 180, 72))
        for row in range(368, 712):
            start = (row*1920+990)*3
            if row in (368, 711):
                old[start:start+790*3] = amber*790
            else:
                for column in (0, 789):
                    at = start+3*column
                    old[at:at+3] = amber
        g.verify_pixels("outline", [(0, overlay(old, 1777, 530))], timeout=2)
        g.key("esc")
        button(g, False)
        move_pointer(g, 46, 42)
        check(g, "cleared", panes, (46, 42))
        g.type("x")
        right[-1] += "x"
        check(g, "after-late", panes, (46, 42))
        print("PASS actual delayed old-size paint, outline, Escape and corrective edit", flush=True)


def small_guest(folder):
    # The full backing set cannot be admitted here. The fallback must
    # keep the fixed grid usable, including both prompts and a cold save.
    args = profile(A)
    args[args.index("-m")+1] = "88M"
    path = "projects/compact"
    with machine(folder, "resize-small", args) as (g, vm):
        g.type(f"write @{path} intact")
        left, right = [BANNER, PROMPT+f"write @{path} intact"], [BANNER, PROMPT]
        g.lines = left
        g.verify("prepared")
        g.key("ctrl", "ret")
        g.verify_pair("pair", 1, left, right)
        g.key("ctrl", "ret")
        time.sleep(.3)  # Refusal starts a new input interval with the same pixels.
        g.key("x")
        g.verify_pair("third-refused", 1, left, [BANNER, PROMPT+"x"])
        g.key("backspace")
        g.verify_pair("both-intact", 1, left, right)
        move_pointer(g, 1647, 531)
        panes = [(LEFT, left, False, None), (RIGHT, right, True, None)]
        check(g, "no-grip", panes, (1647, 531), slots=())
        button(g, True)
        move_pointer(g, 1777, 531)
        button(g, False)
        check(g, "unchanged", panes, (1777, 531), slots=())
        g.key("f8")
        g.key("right")
        check(g, "fixed", panes, (1777, 531), slots=(),
              title=("Zosimos  /  Terminal", "Cannot adjust  Esc to leave"))
        g.key("esc")
        check(g, "dismissed", panes, (1777, 531), slots=())
        g.type("echo ok\n")
        right = [BANNER, PROMPT+"echo ok", "ok", PROMPT]
        g.verify_pair("usable", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("return", 0, left, right)
        g.key("ret")
        g.verify_pair("saved", 0, left+["saved revision 1 (durable)", PROMPT], right)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    assert Volume(folder/"volume-0.img").read(path) == b"intact"
    with machine(folder, "resize-small-cold", args) as (g, vm):
        g.submit("read", f"read @{path}", "intact")
    print("PASS optional backing reservation refused at 88 MiB, two prompts, save and cold read", flush=True)


def before_switch(folder):
    # Exit the owning controller after the worker replied but before
    # the switch. A fresh controller must not publish the hidden image.
    plan = Schedule({"grid": symbols(folder, "grid")})
    plan.stop("grid", f"$rdi == 38 && *(long long*){MESSAGE:#x} == 5 && "
              f"*(long long*){PAYLOAD:#x} == 0x46524102", "scene")
    plan.commands.append("set $rdi = 1")  # Cooperative exit at the same boundary as owner_loss.
    return plan


def abandoned(folder):
    plan = before_switch(folder)
    with machine(folder, "staged-scene", profile(A), debug=True) as (g, vm):
        left, right = [BANNER, PROMPT+"echo here"], [BANNER, PROMPT+"echo there"]
        g.type("echo here")
        g.lines = left
        g.verify("prepared")
        g.key("ctrl", "ret")
        g.verify_pair("pair", 1, left, [BANNER, PROMPT])
        g.type("echo there")
        g.verify_pair("drafts", 1, left, right)
        with plan.run(folder):
            g.type("z")
        (folder/"armed").unlink()
        right[-1] += "z"
        g.verify_pair("reconstructed", None, left, right)
        g.type("old")
        g.key("ctrl", "bracket_right")
        g.verify_pair("deliberate", 1, left, right)
        g.type("q")
        right[-1] += "q"
        g.verify_pair("editing", 1, left, right)
    print("PASS abandoned staging, new controller, deliberate focus and fresh edits", flush=True)


def covered_press(g, folder, position, *, closing=False):
    """Press at an old title before the scene confirms its disappearance."""
    plan = Schedule({name: symbols(folder, name) for name in ("kernel", "grid")})
    if closing:
        # Ctrl+W leaves one wide survivor at x=860 followed by its strip slot.
        plan.stop("grid", "$rdi == 0x425506 && *(unsigned int*)0x401fe088 == 860"
                  " && *(unsigned int*)0x401fe090 == 790 && *(unsigned int*)0x401fe0a0 == 966"
                  " && *(unsigned int*)0x401fe0a8 == 364", "scene")
    else:
        # Escape returns the front terminal to x=990.
        plan.stop("grid", "$rdi == 0x425506 && *(unsigned int*)0x401fe0a0 == 990", "scene")
    plan.commands.append("set $seq = *(long long*)0x401fe018")
    switch = ("$rdi == 38 && *(long long*)0x401fe000 == 5 && *(long long*)0x401fe010 == 0x46524102"
              " && *(long long*)0x401fe028 == $seq")
    plan.stop("grid", switch, "scene")
    # Hold a close at submission. For Escape also test the gap between
    # the display switch and the scene collecting its exact receipt.
    boundary = switch if closing else "$rdi == 39"
    if not closing:
        plan.stop("grid", boundary, "scene")
    plan.delay(.045)
    plan.stop("grid", "$rdi == 18 && $rdx == 23 && $rcx != 0", "input")
    plan.stop("grid", boundary, "scene")
    plan.stop("grid", "$rdi == 4 && $rsi == 0 && *(long long*)0x401fe008 == 144"
              " && (*(long long*)0x401fe038 == 0x101100001 ||"
              " (*(unsigned int*)0x401fe014 == 2 && *(long long*)0x401fe048 == 0x101100001))", "input")
    plan.commands.append("set $ticket = *(long long*)0x401fe020")
    plan.commands.append("dump binary memory question 0x401fe010 0x401fe0a0")
    plan.stop("grid", "$rdi == 38 && *(long long*)0x401fe000 == 23 && *(long long*)0x401fe008 == 424"
              " && *(long long*)0x401fe018 == $ticket", "scene")
    plan.commands.append("dump binary memory answer 0x401fe010 0x401fe1b8")
    with plan.run(folder):
        g.send_key(*(("ctrl", "w") if closing else ("esc",)))
        end = time.monotonic()+5
        while not (folder/"delayed").exists():
            assert time.monotonic() < end
            time.sleep(.001)
        if not closing:
            button(g, False)
        button(g, True)
    for marker in ("armed", "delayed"):
        (folder/marker).unlink()
    question, answer = (folder/"question").read_bytes(), (folder/"answer").read_bytes()
    version, count, _, reset, ticket = struct.unpack_from("<4IQ", question)
    assert version == 11 and count in (1, 2) and reset == 0 and ticket
    assert struct.unpack_from("<IIQ", answer) == (version, count, ticket)
    assert struct.unpack_from("<HHi", question, 40+16*(count-1)) == (1, 0x110, 1)
    at = 88+48*(count-1)
    x, y, hit = struct.unpack_from("<IIQ", answer, at)
    slot, = struct.unpack_from("<I", answer, at+40)
    print("Uncovered press", ticket, x, y, hit, slot, flush=True)
    assert (x, y, hit, slot) == (*position, 0, 0)


def uncovered(folder):
    """An action received before a move is confirmed cannot select the revealed title."""
    with machine(folder, "uncovered", profile(A), debug=True) as (g, vm):
        left, right = [BANNER, PROMPT+"echo left"], [BANNER, PROMPT+"echo right"]
        g.type("echo left")
        g.lines = left
        g.verify("draft")
        g.key("ctrl", "ret")
        g.verify_pair("next", 1, left, [BANNER, PROMPT])
        g.type("echo right")
        g.verify_pair("both", 1, left, right)
        before = [(LEFT, left, False, None), (RIGHT, right, True, None)]
        move_pointer(g, 1160, 400)
        check(g, "aim", before, (1160, 400))
        button(g, True)
        move_pointer(g, 760, 400)
        cover = [(LEFT, left, False, None), ((590, 368, 660, 344), right, True, None)]
        check(g, "covered", cover, (760, 400))
        covered_press(g, folder, (760, 400))
        move_pointer(g, 790, 420)
        check(g, "ignored", before, (790, 420))
        button(g, False)
        move_pointer(g, 760, 400)
        check(g, "returned", before, (760, 400))
        button(g, True)
        button(g, False)
        after = [(RIGHT, right, False, None), (LEFT, left, True, None)]
        check(g, "accepted", after, (760, 400))
        g.type("y")
        left[-1] += "y"
        check(g, "new-edit", after, (760, 400))
    print("PASS refused pre-confirmation press on exposed title, fresh press accepted at identical point", flush=True)


def close_over_sibling(folder):
    """A resized survivor can be uncovered without changing its own bounds."""
    with machine(folder, "covered-close", profile(A), debug=True) as (g, vm):
        left, right = [BANNER, PROMPT+"echo left"], [BANNER, PROMPT+"echo right"]
        g.type("echo left")
        g.lines = left
        g.verify("left")
        g.key("ctrl", "ret")
        g.verify_pair("pair", 1, left, [BANNER, PROMPT])
        g.type("echo right")
        g.verify_pair("right", 1, left, right)
        move_pointer(g, 993, 530)
        check(g, "aim", [(LEFT, left, False, None), (RIGHT, right, True, None)], (993, 530), resize=EW)
        button(g, True)
        move_pointer(g, 863, 530)
        box = (860, 368, 790, 344)
        check(g, "grown", [(LEFT, left, False, None), (box, right, True, None)], (863, 530), resize=EW)
        button(g, False)
        g.key("ctrl", "bracket_right")
        move_pointer(g, 890, 400)
        check(g, "covered", [(box, right, False, None), (LEFT, left, True, None)], (890, 400))
        covered_press(g, folder, (890, 400), closing=True)
        move_pointer(g, 910, 430)
        check(g, "still", [(box, right, True, None)], (910, 430), slots=(1,))
        button(g, False)
        move_pointer(g, 890, 400)
        check(g, "reaim", [(box, right, True, None)], (890, 400), slots=(1,))
        button(g, True)
        move_pointer(g, 910, 430)
        box = (880, 398, 790, 344)
        check(g, "fresh", [(box, right, True, None)], (910, 430), slots=(1,))
        button(g, False)
        g.type("y")
        right[-1] += "y"
        check(g, "edit", [(box, right, True, None)], (910, 430), slots=(1,))
    print("PASS close above enlarged sibling, covered press refused, fresh drag and live draft", flush=True)


def run():
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory() as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp).resolve()
        extract_kit(kit, folder)
        report_kit(folder)
        replacement(folder)
        delayed(folder)
        abandoned(folder)
        uncovered(folder)
        close_over_sibling(folder)
        small_guest(folder)
        interrupted(folder)
        save(folder)
        with guest(folder, "floating", A) as (g, vm):
            journey(g)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with assertions enabled")
    run()
