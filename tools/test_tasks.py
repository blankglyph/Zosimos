"""Two retained terminal sessions on the normal Q35 desktop."""
import argparse
from hashlib import file_digest, sha256
from pathlib import Path
import tempfile
import time
import zipfile

from bundle import BUILD
from desktop_pixels import strip, title_point
from mvp import ARCHIVE
from mvp_vm import FUNCTIONAL, flags, select_profile
from test_cursor import EW, NW_SE, overlay
from test_display import terminal_grid
from test_boot import symbols
from test_input_recovery import exit_on_reply, window_guest
from volume import Volume
from test_floating import LEFT, RIGHT, Replacement, before_switch, check, redraw
from test_grid import BANNER, PROMPT, empty_desktop, move_pointer, editor_caret, editor_rows, picker_rows
from test_hardware_move import A, profile
from test_mvp import extract_kit, report_kit
from test_offline import machine
from test_system import button, guest
from test_recovery import Schedule

SINGLE = (630, 368, 660, 344)
LARGE = (448, 136, 1024, 768)
TITLE = "Zosimos Terminal"
CLOSE_CASES = ("tap-during", "tap-after", "held-during", "held-after", "typing")


def scene(g, name, lines, areas, focus, *, parked=(), enlarged=(), highlight=None,
          guide=False, cursor=None, front=None, title=TITLE, caret=None, pressed=None):
    """Require the strip, all visible content, caret and exposure in one frame."""
    slots = [i for i, area in enumerate(areas) if area]
    assert focus is None or focus in slots and focus not in parked
    stack = sorted((i for i in slots if i not in parked),
                   key=lambda i: i == (focus if front is None else front))
    panes = [(areas[i], lines[i], i == focus, caret if i == focus else None) for i in stack]
    maximum = [j for j, i in enumerate(stack) if i in enlarged]
    held = (stack.index(pressed[0]), pressed[1]) if pressed else None
    image = redraw(panes, title, slots=(), maximized=maximum, pressed=held) if slots else empty_desktop()
    strip(image, slots, focus, parked=parked, highlight=highlight, guide=guide)
    if cursor is not None:
        image = overlay(image, *cursor)
    pixels = g.verify_pixels(name, [(0, image)], timeout=7)
    print("Frame", name, sha256(pixels).hexdigest(), flush=True)
    return pixels


def drafts(g):
    lines = [[BANNER, PROMPT+"echo first"], [BANNER, PROMPT+"echo second"]]
    g.type("echo first")
    g.lines = lines[0]
    g.verify("one")
    g.key("ctrl", "ret")
    g.verify_pair("pair", 1, lines[0], [BANNER, PROMPT])
    g.type("echo second")
    g.verify_pair("drafts", 1, *lines)
    return lines


def menu(g, letter):
    g.key("ctrl", "spc")
    g.key(letter)


def click(g, x, y, aim):
    move_pointer(g, x, y)
    aim((x, y))
    button(g, True)
    button(g, False)
    move_pointer(g, 34, 32)


def switching(g):
    lines = drafts(g)
    pair = LEFT, RIGHT
    no_pointer = "Pointer offline"
    def check(tag, focus, *, areas=pair, **kw):
        scene(g, tag, lines, areas, focus, title=no_pointer, **kw)

    check("initial", 1)
    g.edge(True, "alt")
    g.key("tab")
    check("holding", 1, highlight=0)
    g.key("shift", "tab")
    check("reverse", 1, highlight=1)
    g.key("tab")
    check("again", 1, highlight=0)
    g.key("esc")
    g.key("tab")
    g.key("ret")
    g.edge(False, "alt")
    g.type("b")
    lines[1][-1] += "b"
    check("cancel", 1)
    g.key("alt", "tab")
    check("quick", 0)
    g.type("a")
    lines[0][-1] += "a"
    check("recipient", 0)
    print("PASS held forward and reverse, Escape drains Enter, quick switch and fresh edit")
    g.key("f7")
    g.key("left")
    g.key("ret")
    old = (262, 368, 660, 344)
    check("moved", 0, areas=(old, RIGHT))
    menu(g, "x")
    check("large", 0, areas=(LARGE, RIGHT), enlarged=(0,))
    menu(g, "n")
    check("park", 1, areas=(LARGE, RIGHT), enlarged=(0,), parked=(0,))
    menu(g, "n")
    both = dict(areas=(LARGE, RIGHT), enlarged=(0,), parked=(0, 1))
    check("only-strip", None, **both)
    g.type("lost")
    g.edge(True, "alt")
    g.key("tab")
    check("latest", None, highlight=0, **both)
    g.key("esc")
    g.edge(False, "alt")
    check("still-parked", None, **both)
    g.edge(True, "alt")
    g.key("shift", "tab")
    check("oldest", None, highlight=1, **both)
    g.key("tab")
    check("deliberate", None, highlight=0, **both)
    g.edge(False, "alt")
    check("enlarged", 0, areas=(LARGE, RIGHT), enlarged=(0,), parked=(1,))
    menu(g, "x")
    check("original", 0, areas=(old, RIGHT), parked=(1,))
    g.key("alt", "tab")
    check("both", 1, areas=(old, RIGHT))
    g.type("y")
    lines[1][-1] += "y"
    check("no-leak", 1, areas=(old, RIGHT))
    print("PASS keyboard only, both minimized, history from no origin, enlarged retrieval and exact restore")


def pointing(g):
    lines = drafts(g)
    pair = LEFT, RIGHT
    pos = 34, 32

    def press(tag, point, focus, *, areas=pair, **kw):
        click(g, *point, lambda point: scene(g, tag, lines, areas, focus, cursor=point, **kw))

    # Leave the close button and return while held. Neither this nor an
    # escaped press should reach a draft, move the window or act on release.
    for name, which in (("leave", 2), ("escape", 0), ("neighbor", 1)):
        cx, cy = title_point(RIGHT, which)
        # First and last painted rows must press the button, even beside the resize grip.
        point = cx, cy-15 if name == "leave" else cy+14
        if name == "neighbor":
            point = cx+14, cy
        move_pointer(g, *point)
        scene(g, name+"-raised", lines, pair, 1, cursor=point)
        button(g, True)
        scene(g, name+"-pressed", lines, pair, 1, cursor=point, pressed=(1, which))
        if name == "leave":
            move_pointer(g, *pos)
            scene(g, "off-button", lines, pair, 1, cursor=pos)
            move_pointer(g, *point)
        elif name == "neighbor":
            # Cross the narrow gap and release on Close. Neither button acts.
            point = title_point(RIGHT, 2)[0]-15, cy
            move_pointer(g, *point)
        else:
            g.key("esc")
        scene(g, name+"-cancelled", lines, pair, 1, cursor=point)
        button(g, False)
        move_pointer(g, *pos)
        scene(g, name+"-released", lines, pair, 1, cursor=pos)

    press("max", title_point(RIGHT, 1), 1)
    press("hide", title_point(LARGE, 0), 1, areas=(LEFT, LARGE), enlarged=(1,))
    press("last", title_point(LEFT, 0), 0, areas=(LEFT, LARGE), parked=(1,), enlarged=(1,))
    press("all", (1308, 1062), None, areas=(LEFT, LARGE), parked=(0, 1), enlarged=(1,))
    press("back", title_point(LARGE, 1), 1, areas=(LEFT, LARGE), parked=(0,), enlarged=(1,))
    press("reveal", (930, 1062), 1, parked=(0,))
    scene(g, "visible", lines, pair, 0, cursor=pos)
    g.type("x")
    lines[0][-1] += "x"
    scene(g, "recipient", lines, pair, 0, cursor=pos)
    print("PASS title buttons maximize, minimize both, retrieve via former strip X, restore and edit")
    press("active-entry", (930, 1062), 0)
    press("raise-and-maximize", title_point(RIGHT, 1), 0)
    press("restore-peer", title_point(LARGE, 1), 1, areas=(LEFT, LARGE), enlarged=(1,))
    press("refocus", (640, 1062), 1)
    press("hide-peer", title_point(RIGHT, 0), 0)
    press("retrieve-peer", (1230, 1062), 0, parked=(1,))
    press("return", (800, 1062), 1)
    # Cover terminal two completely, retrieve it, then close the visible title.
    move_pointer(g, 440, 400)
    scene(g, "grip", lines, pair, 0, cursor=(440, 400))
    button(g, True)
    move_pointer(g, 1160, 400)
    covered = RIGHT, RIGHT
    scene(g, "cover", lines, covered, 0, cursor=(1160, 400))
    button(g, False)
    press("covered", (1308, 1062), 0, areas=covered)
    press("close-visible", title_point(RIGHT, 2), 1, areas=covered)
    scene(g, "hole", lines, (RIGHT, None), 0, cursor=pos)
    g.type("s")
    lines[0][-1] += "s"
    scene(g, "survived", lines, (RIGHT, None), 0, cursor=pos)
    print("PASS strip retrieves covered window and only the exposed title closes")
    g.key("ctrl", "ret")
    # Slot two was detached. It can only appear inactive.
    joined = RIGHT, (990, 24, 660, 344)
    scene(g, "inactive", lines, joined, None, cursor=pos)
    g.type("bad")
    press("choose", (620, 1062), None, areas=joined)
    scene(g, "chosen", lines, joined, 0, cursor=pos)
    g.edge(True, "alt")
    g.key("tab")
    press("close-origin", title_point(RIGHT, 2), 0, areas=joined, highlight=1)
    # Require withdrawal while Alt is still down. The separate device
    # queues do not define an order for two undelivered reports.
    scene(g, "withdrawn", lines, (None, SINGLE), 1, cursor=pos)
    g.edge(False, "alt")
    scene(g, "peer", lines, (None, SINGLE), 1, cursor=pos)
    press("last-close", title_point(SINGLE, 2), 1, areas=(None, SINGLE))
    scene(g, "empty", lines, (None, None), None, cursor=pos)
    g.key("ctrl", "ret")
    scene(g, "reopened", lines, (None, SINGLE), None, cursor=pos)
    g.type("no")
    g.key("alt", "tab")
    scene(g, "fresh", lines, (None, SINGLE), 1, cursor=pos)
    g.type("y")
    lines[1][-1] += "y"
    scene(g, "private", lines, (None, SINGLE), 1, cursor=pos)
    print("PASS close origin during switch, focus survivor, last close, fresh relaunch and both drafts")


def hold_survivor(folder, g, case):
    """Detach after delaying only the first right-only renderer reply."""
    plan = Schedule({name: symbols(folder, name) for name in ("kernel", "grid")})
    # The desktop has taken the title close. Match the Draw with four
    # layers (right body, caret, right strip entry and Start button). The scene
    # publishes the changed membership only after this image switches.
    plan.stop("grid", "$rdi == 0x425506 && *(unsigned int*)0x401fe084 == 4 && "
              "*(unsigned int*)0x401fe088 == 990 && *(unsigned int*)0x401fe090 == 660 && "
              "*(unsigned int*)0x401fe0b8 == 966", "scene")
    plan.stop("grid", "$rdi == 4", "renderer")
    plan.delay(.35)
    trace = Path(tempfile.mkdtemp(prefix=f"selection-close-{case}-", dir=BUILD))
    print("Renderer schedule", trace, flush=True)
    (trace/"debug").symlink_to(folder/"debug")
    try:
        with plan.run(trace):
            button(g, False)
        assert (trace/"delayed").is_file()
    finally:
        (trace/"debug").unlink()


def switch_during_close(folder, g, case):
    lines = drafts(g)
    held = case.startswith("held-")
    after = case.endswith("-after")
    pos = title_point(LEFT, 2)
    pair = LEFT, RIGHT
    execute = g.execute

    def record(command, **args):
        if command == "input-send-event":
            print("Close input", args["events"], flush=True)
        return execute(command, **args)

    g.execute = record
    if held:
        g.edge(True, "alt")
        g.key("tab")
        scene(g, "highlight", lines, pair, 1, highlight=0)
    move_pointer(g, *pos)
    previous = scene(g, "aim", lines, pair, 1, highlight=0 if held else None, cursor=pos)
    button(g, True)
    down = scene(g, "held", lines, pair, 1, highlight=0 if held else None, cursor=pos, pressed=(0, 2))
    hold_survivor(folder, g, case)

    def only(name, focus=1):
        scene(g, name, lines, (None, RIGHT), focus, cursor=pos)

    if after:
        only("only")
    if held:
        g.edge(False, "alt")
    elif case == "typing":
        g.type("x")
    else:
        g.key("alt", "tab")
    if not after:
        # One capture after sending, without polling. Missing this order
        # must not silently turn an early gesture into the late control.
        # The release can repaint the button before the right-only draw.
        # Both exact frames still have the old membership and keyboard cue.
        g.verify_pixels("withheld", [(0, previous)], timeout=0, alternative=[(0, down)])
        if case != "typing":
            only("only")

    # No further motion, click or focus change before either fresh edit.
    # On failure retain both observations and check deliberate recovery,
    # then fail the visit even if that recovery succeeds.
    failure = None
    for key in "xb":
        if key != "x" or case != "typing":
            g.type(key)
        lines[1][-1] += key
        try:
            only("added-"+key)
        except AssertionError as error:
            failure = error
            lines[1][-1] = lines[1][-1][:-1]
            only("unchanged-"+key)
    if failure:
        g.key("ctrl", "bracket_right")
        only("off", None)
        g.key("ctrl", "bracket_right")
        only("on")
        g.type("y")
        lines[1][-1] += "y"
        only("resumed")
    g.key("ctrl", "ret")
    scene(g, "both", lines, pair, None, cursor=pos)
    g.type("z")
    g.key("ctrl", "bracket_right")
    scene(g, "selected", lines, pair, 0, cursor=pos)
    g.key("alt", "tab")
    scene(g, "switched", lines, pair, 1, cursor=pos)
    print("Verified both drafts after reopening", lines)
    if failure:
        raise failure


def close_case(folder, case):
    def media():
        hashes = {}
        for name in ("boot.img", "volume-0.img"):
            with (folder/name).open("rb") as source:
                hashes[name] = file_digest(source, "sha256").hexdigest()
        return hashes

    before = media()
    try:
        with machine(folder, "close-"+case, profile(A), debug=True) as (g, vm):
            switch_during_close(folder, g, case)
    finally:
        after = media()
        print("Close media", case, before, after)
        assert before == after
    print(f"PASS close-{case} focused survivor edits, both drafts and unchanged media")


def delayed_minimize(folder):
    """Hold a real renderer reply. Motion must survive the visibility change."""
    with machine(folder, "parking-worker", profile(A), debug=True) as (g, vm):
        lines = drafts(g)
        menu(g, "x")
        scene(g, "large", lines, (LEFT, LARGE), 1, enlarged=(1,))
        move_pointer(g, *title_point(LARGE, 0))
        scene(g, "aim", lines, (LEFT, LARGE), 1, cursor=title_point(LARGE, 0), enlarged=(1,))
        plan = Schedule({name: symbols(folder, name) for name in ("kernel", "grid")})
        # Same checked job layout as covered_press. One body at the left,
        # optional caret, then the first strip entry in place of the peer.
        plan.stop("grid", "$rdi == 0x425506 && *(unsigned int*)0x401fe088 == 270 && "
                  "(*(unsigned int*)0x401fe0a0 == 590 || *(unsigned int*)0x401fe0b8 == 590)", "scene")
        plan.stop("grid", "$rdi == 4", "renderer")
        plan.delay(.35)
        with plan.run(folder):
            button(g, True)
            button(g, False)
            until = time.monotonic()+5
            while not (folder/"delayed").exists():
                assert time.monotonic() < until
                time.sleep(.01)
            print("Minimize reached the worker. Moving while the reply is withheld.")
            move_pointer(g, *title_point(LEFT, 0))
        for marker in ("armed", "delayed"):
            (folder/marker).unlink()
        scene(g, "last", lines, (LEFT, LARGE), 0, parked=(1,), enlarged=(1,), cursor=title_point(LEFT, 0))
        button(g, True)
        button(g, False)
        scene(g, "all", lines, (LEFT, LARGE), None, parked=(0, 1), enlarged=(1,), cursor=title_point(LEFT, 0))
        print("PASS motion during delayed minimizing worker, both drafts retained, next press parks survivor")


def interrupt(folder):
    with window_guest(folder, "switch-cancel", profile(A), enabled=True) as (g, vm, link):
        lines = drafts(g)
        g.edge(True, "alt")
        g.key("tab")
        scene(g, "highlight", lines, (LEFT, RIGHT), 1, highlight=0)
        assert link.cancel(2) == 0
        scene(g, "cancelled", lines, (LEFT, RIGHT), 1)
        g.edge(False, "alt")
        g.type("x")
        lines[1][-1] += "x"
        scene(g, "origin", lines, (LEFT, RIGHT), 1)
        g.key("alt", "tab")
        scene(g, "fresh", lines, (LEFT, RIGHT), 0)
        print("PASS host focus loss withdrew highlight, no stale release, fresh switching")


def refit(folder):
    with machine(folder, "smaller", profile(A), debug=True) as (g, vm):
        lines = drafts(g)
        # The parked terminal retains its enlarged state. The survivor
        # reaches the old bottom edge before a second row is reserved.
        menu(g, "x")
        scene(g, "maximize", lines, (LEFT, LARGE), 1, enlarged=(1,))
        menu(g, "n")
        hidden = dict(parked=(1,), enlarged=(1,))
        scene(g, "park", lines, (LEFT, LARGE), 0, **hidden)
        move_pointer(g, 490, 400)
        scene(g, "grab", lines, (LEFT, LARGE), 0, cursor=(490, 400), **hidden)
        button(g, True)
        move_pointer(g, 490, 740)
        bottom = (270, 696, 660, 344)
        scene(g, "bottom", lines, (bottom, LARGE), 0, cursor=(490, 740), **hidden)
        button(g, False)
        # Observe a later mouse report before starting the independent
        # keyboard chord. The held drag itself rejects menu activation.
        move_pointer(g, 470, 740)
        scene(g, "released", lines, (bottom, LARGE), 0, cursor=(470, 740), **hidden)
        menu(g, "h")
        smaller = (270, 668, 660, 344), (448, 122, 1024, 768)
        move_pointer(g, 490, 688)
        scene(g, "refit", lines, smaller, 0, cursor=(490, 688), guide=True, **hidden)
        button(g, True)
        move_pointer(g, 530, 636)
        held = (310, 616, 660, 344), smaller[1]
        scene(g, "confirmed", lines, held, 0, cursor=(530, 636), guide=True, **hidden)
        # A further move is staged but cannot be displayed. Replacement
        # must use the real confirmed arrangement and discard the hold.
        plan = before_switch(folder)
        with plan.run(folder):
            move_pointer(g, 760, 520)
        (folder/"armed").unlink()
        scene(g, "rebound", lines, held, None, guide=True, **hidden)
        g.type("old")
        button(g, False)
        move_pointer(g, 34, 32)
        scene(g, "detached", lines, held, None, cursor=(34, 32), guide=True, **hidden)
        # Automatic transfer after minimizing terminal two did not put
        # terminal one first. Confirm the restored order before refocus.
        g.edge(True, "alt")
        g.key("tab")
        scene(g, "last-deliberate", lines, held, None, cursor=(34, 32), guide=True, highlight=1, **hidden)
        g.key("shift", "tab")
        g.edge(False, "alt")
        scene(g, "confirmed-again", lines, held, 0, cursor=(34, 32), guide=True, **hidden)
        g.type("x")
        lines[0][-1] += "x"
        scene(g, "edit", lines, held, 0, cursor=(34, 32), guide=True, **hidden)
        g.key("alt", "tab")
        scene(g, "retrieve", lines, held, 1, enlarged=(1,), cursor=(34, 32), guide=True)
        menu(g, "x")
        scene(g, "original", lines, (held[0], RIGHT), 1, cursor=(34, 32), guide=True)
        menu(g, "h")
        g.type("y")
        lines[1][-1] += "y"
        scene(g, "peer-edit", lines, (held[0], RIGHT), 1, cursor=(34, 32))
        print("PASS smaller work area, controller exit during drag, last confirmed position, hidden maximum and both edits")


def publication(folder):
    """A real pending save, a later edit and a second client's unsent command."""
    path, peer = "projects/anchor", "projects/survivor"
    boot = sha256((folder/"boot.img").read_bytes()).digest()
    with machine(folder, "tasks-pending", profile(A), debug=True) as (g, vm):
        def pause_writes(rate):
            g.execute("block_set_io_throttle", device="data0", bps=0, bps_rd=0, bps_wr=0,
                      iops=0, iops_rd=0, iops_wr=rate)

        def writes():
            disk, = [b for b in g.execute("query-blockstats") if b["device"] == "data0"]
            return disk["stats"]["wr_operations"]

        g.submit("write", f"write @{path} base", "saved revision 1 (durable)")
        g.clear("empty")
        g.edit("edit", f"edit @{path}", "base")
        g.type("my ")
        a, b = g.lines, [BANNER, PROMPT]
        a[-6:] = editor_rows("my base", column=3)
        g.verify("draft")
        g.key("ctrl", "ret")
        g.verify_pair("second", 1, a, b)
        command = f"write @{peer} kept"
        g.type(command)
        b[-1] += command
        g.verify_pair("both", 1, a, b)
        g.key("alt", "tab")
        g.verify_pair("select", 0, a, b)
        start = writes()
        # As in the shared baseline, hold the disk only to establish overlap.
        pause_writes(1)
        g.key("ctrl", "s")
        saving = "Saving... You can keep editing."
        a[-6:] = editor_rows("my base", column=3, status=saving)
        g.verify_pair("busy", 0, a, b)
        g.type("new ")
        a[-6:] = editor_rows("my new base", column=7, status=saving)
        g.verify_pair("newer", 0, a, b)
        menu(g, "n")
        scene(g, "saving-parked", (a, b), (LEFT, RIGHT), 1, parked=(0,))
        g.key("alt", "tab")
        g.verify_pair("still-saving", 0, a, b)
        g.key("alt", "tab")
        pair = [(LEFT, a, False, None), (RIGHT, b, True, None)]
        check(g, "other", pair)
        # Grow upward so the bar cannot clamp the height. Both dimensions
        # fit individually, but 1152 x 685 exceeds the pixel budget.
        move_pointer(g, 992, 370)
        check(g, "limit", pair, (992, 370), resize=NW_SE)
        button(g, True)
        move_pointer(g, 500, 29)
        notice = (TITLE, "Window too large")
        check(g, "refusal", pair, (500, 29), title=notice)
        button(g, False)
        move_pointer(g, 1647, 560)
        check(g, "resize", pair, (1647, 560), title=notice, resize=EW)
        button(g, True)
        box = (990, 368, 790, 344)
        images = {"grid": symbols(folder, "grid")}
        held = writes()
        exit_on_reply(folder, images, "grid", lambda: move_pointer(g, 1777, 560),
                      label="renderer", observation=Replacement(box[2]))
        Replacement.verify(folder, box)
        saved = a[:-6]+editor_rows("my new base", column=7, status="Saved r2 durable. Unsaved edits.")
        def during(tag, focused, point=None, resize=None):
            # The guest can finish publishing at either service boundary.
            # Require one whole image, never a mixture of old and new pixels.
            def frame(left):
                image = redraw([(LEFT, left, False, None), (box, b, focused, None)])
                return overlay(image, *point, resize=resize) if point else image
            final = frame(saved)
            pixels = g.verify_pixels(tag, [(0, frame(a))], alternative=[(0, final)], timeout=7)
            print("Frame", tag, sha256(pixels).hexdigest(), "saved" if pixels == final else "pending",
                  "writes", writes()-start, flush=True)
            if pixels == final:
                a[:] = saved

        during("replacement", True, (1777, 560), EW)
        # Another motion loses its controller before display confirmation.
        with before_switch(folder).run(folder):
            move_pointer(g, 1700, 560)
        (folder/"armed").unlink()
        during("recovered-save", False)
        button(g, False)
        move_pointer(g, 34, 32)
        g.type("wrong")
        g.key("alt", "tab")
        during("reactivate", True, (34, 32))
        pause_writes(0)
        a[:] = saved
        scene(g, "newer-unsaved", (a, b), (LEFT, box), 1, cursor=(34, 32))
        end = writes()
        assert start < held < end, (start, held, end)
        print(f"Refusal and start of replacement after {held-start} of {end-start} writes")
        g.key("ret")
        b += ["saved revision 1 (durable)", PROMPT]
        scene(g, "second-save", (a, b), (LEFT, box), 1, cursor=(34, 32))
        g.key("alt", "tab")
        scene(g, "edit-survived", (a, b), (LEFT, box), 0, cursor=(34, 32), caret=editor_caret(a))
        g.key("ctrl", "k")
        a[-6:] = picker_rows("@projects/anchor-copy")
        g.verify_pixels("picker", terminal_grid(a, True, area=LEFT, caret=editor_caret(a)))
        g.type("@projects/newer\n")
        g.quit_copy("newer", a, "@projects/newer", "my new base", 7, pane=0)
        a[-2:] = ["Save As > @projects/newer", "saved revision 1 (durable)", PROMPT]
        g.verify_pixels("save-as", terminal_grid(a[-8:], True, area=LEFT))
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    disk = Volume(folder/"volume-0.img")
    disk.verify()
    expected = {path: b"my base", peer: b"kept", "projects/newer": b"my new base"}
    assert {p: disk.read(p) for p in expected} == expected
    with guest(folder, "task-cold", A) as (g, vm):
        for p, data in expected.items():
            g.submit(p.split("/")[-1], "read @"+p, data.decode())
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    assert sha256((folder/"boot.img").read_bytes()).digest() == boot
    print("PASS pending save, refusal, renderer and controller recovery, three exact files, cold reads and shutdown")


def main():
    assert __debug__
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--close", choices=CLOSE_CASES, help="run just one background close case")
    args = parser.parse_args()
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory() as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp).resolve()
        extract_kit(kit, folder)
        report_kit(folder)
        if args.close:
            close_case(folder, args.close)
            return
        with machine(folder, "switch-keys", flags("tcg", paired=True, headless=True, pointing=False)) as (g, vm):
            switching(g)
        with guest(folder, "switch-pointer", A) as (g, vm):
            pointing(g)
        for case in CLOSE_CASES:
            close_case(folder, case)
        delayed_minimize(folder)
        interrupt(folder)
        refit(folder)
        publication(folder)


if __name__ == "__main__":
    main()
