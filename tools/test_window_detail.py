"""Exercise the optional input stream through an installed direct window client."""
import struct

from test_selection import wait
from test_window_continuity import finish, observed, picture, trace_plan
from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_grid import PROMPT, move_pointer
from test_registration_versions import visit
from test_system import button
from test_tasks import LEFT, RIGHT, scene
from test_window_app import workspace, register, registration
from test_window_document import choose
from test_window_scene import drafts, launch, select_app
from volume import Volume
from window_pixels import START, expect


def exercise(g):
    lines = drafts(g)
    launch(g)
    expect(g, "ordinary-launch", lines, None)
    select_app(g)
    expect(g, "ordinary-focus", lines, 2)
    choose(g, "tide", False, "read")
    text = "Low tide"
    expect(g, "read-only", lines, 2, content=text, notice="Read only")
    g.key("ctrl", "s")
    expect(g, "refused", lines, 2, content=text, notice="Read only. File unchanged")
    choose(g, "tide", True, "edit")
    expect(g, "edit", lines, 2, content=text, notice="Ctrl+S saves")
    tip = None

    def show(name, caret, anchor=None, notice=""):
        expect(g, name, lines, 2, content=text, notice=notice, tip=tip, caret=caret, anchor=anchor)

    g.key("shift", "left")
    show("extend", 7, 8)
    g.key("shift", "home")
    show("extend-home", 0, 8)
    g.key("esc")
    show("collapse", 0)
    tip = (606,304)
    move_pointer(g,*tip)
    show("aim", 0)
    # A second down during the change of view can legitimately have
    # no confirmed target. Exercise two shown views here and one batch
    # in paired_clicks. Both must select within Field's double-click time.
    button(g, True)
    button(g, False)
    show("first-click", 2)
    button(g, True)
    button(g, False)
    show("word", 3, 0)
    g.key("ctrl", "c")
    show("local-copy", 3, 0, "Copied")
    g.key("end")
    show("end", 8)
    g.key("spc")
    g.key("ctrl", "v")
    text += " Low"
    show("paste", 12, notice="Modified")
    g.key("ret")
    g.type("pier")
    text += "\npier"
    show("second-line", 17, notice="Modified")
    button(g, True, "wheel-up")
    button(g, False, "wheel-up")
    show("wheel-up", 4, notice="Modified")
    button(g, True, "wheel-down")
    button(g, False, "wheel-down")
    show("wheel-down", 17, notice="Modified")
    button(g, True)
    show("held", 2, notice="Modified")
    tip = (1400,304)
    move_pointer(g,*tip)
    show("beyond-edge", 12, 2, "Modified")
    g.key("esc")
    show("cancel-hold", 17, notice="Modified")
    button(g, False)
    tip = (593,304)
    move_pointer(g,*tip)
    show("no-replay", 17, notice="Modified")
    button(g, True)
    show("held-again", 1, notice="Modified")
    tip = (1400,304)
    move_pointer(g,*tip)
    show("across", 12, 1, "Modified")
    button(g, False)
    tip = (632,304)
    move_pointer(g,*tip)
    show("release-outside", 12, 1, "Modified")
    g.key("esc")
    show("released", 12, notice="Modified")
    button(g, True)
    show("before-transfer", 4, notice="Modified")
    g.key("ctrl", "bracket_right")
    expect(g, "transfer", lines, 1, order=(1,2,0), content=text, notice="Modified", tip=tip)
    button(g, False)
    g.key("ret")
    lines[1].extend(["right", PROMPT])
    expect(g, "right-progress", lines, 1, order=(1,2,0), content=text, notice="Modified", tip=tip)
    select_app(g, step="return")
    show("old-hold-retired", 12, notice="Modified")
    g.key("shift","left")
    show("fresh-selection", 11, 12, "Modified")
    g.key("g")
    text = "Low tide Log\npier"
    show("fresh-edit", 12, notice="Modified")
    g.key("ctrl","s")
    show("published", 12, notice="Saved (durable)")
    g.key("ctrl","w")
    scene(g,"closed",lines,[LEFT,RIGHT],None,cursor=tip)
    for slot in (1,0):
        g.key("ctrl","bracket_right")
        scene(g,"back-"+str(slot),lines,[LEFT,RIGHT],slot,cursor=tip)
    g.key("ret")
    lines[0].extend(["left", PROMPT])
    scene(g,"left-progress",lines,[LEFT,RIGHT],0,cursor=tip)


def delayed_answer(g, folder, plan, lines, text, detailed):
    # Hold the actual prompt submission, after delivery of the close.
    size = 497 if detailed else 142
    reply = f"$rdi == 4 && $rsi == 0 && *(long long*)0x401fe008 == {size}"
    plan.stop("grid", reply+" && *(long long*)0x401fe041 == 1", "scene")
    plan.stop("window", "$rdi == 0x425506")
    plan.commands.append("dump binary memory submit 0x401fe010 0x401fe056")
    plan.delay(2)
    plan.stop("grid", reply+" && *(unsigned char*)0x401fe053 == 1", "scene")
    plan.commands.append(f"dump binary memory answer 0x401fe010 {hex(0x401fe010+size)}")
    with trace_plan(folder, plan, "early-answer") as (path, done):
        g.key("ctrl", "w")
        wait(path/"delayed")
        before = expect(g, "title", lines, 2, content=text, closing="Modified")
        g.key("y")
        assert picture(g, "before-question") == before
        done()
        event = (path/"answer").read_bytes()
        seq, = struct.unpack_from("<Q", (path/"submit").read_bytes(), 18)
        shown, close = struct.unpack_from("<QQ", event, 41)
        print("Early y", size, "question", seq, "shown at pickup", shown, "close", close)
        assert close == 1 and seq and event[70] == ord("y")
        if detailed:
            sampled, = struct.unpack_from("<Q", event, 145)
            assert sampled != seq and event[153] == 0


def confirmation(g, folder, plan, lines, case):
    choose(g, "tide", True, "edit")
    expect(g, "bound", lines, 2, content="Low tide", notice="Ctrl+S saves")
    g.key("x")
    text = "Low tidex"
    before = expect(g, "dirty", lines, 2, content=text, notice="Modified")
    if case == "chord":
        g.key("ctrl", "w")
    else:
        delayed_answer(g, folder, plan, lines, text, case != "ordinary")
    expect(g, "question", lines, 2, content=text, closing=True)
    g.key("ctrl", "y")
    g.key("ctrl", "shift", "y")
    g.key("esc")
    assert expect(g, "kept", lines, 2, content=text, notice="Modified") == before
    g.key("z")
    text += "z"
    expect(g, "added", lines, 2, content=text, notice="Modified")
    g.key("ctrl", "s")
    expect(g, "stored", lines, 2, content=text, notice="Saved (durable)")
    g.key("a")
    expect(g, "another", lines, 2, content=text+"a", notice="Modified")
    g.key("ctrl", "w")
    expect(g, "new-prompt", lines, 2, content=text+"a", closing=True)
    if case == "early":
        g.key("shift", "y")
    else:
        g.key("y")
    scene(g, "closed", lines, [LEFT, RIGHT], None)
    finish(g, lines)


def reversal(g, folder, plan, lines):
    tip = (606,304)
    move_pointer(g, *tip)
    expect(g, "aim", lines, 2, tip=tip)
    plan.stop("window", "$rdi == 2 && *(unsigned short*)0x401fe010 == 0x701")
    plan.delay(.25)
    plan.stop("grid", "$rdi == 4 && $rsi == 0 && *(long long*)0x401fe008 == 497 && "
              "*(unsigned char*)0x401fe09f > 0", "scene")
    plan.commands.append("dump binary memory packet 0x401fe010 0x401fe201")
    with trace_plan(folder, plan, "return-drag") as (path, done):
        button(g, True)
        wait(path/"delayed")
        move_pointer(g, 706, 304)
        expect(g, "away", lines, 2, tip=(706,304))
        move_pointer(g, *tip)
        button(g, False)
        done()
        raw = (path/"packet").read_bytes()
        points = [struct.unpack_from("<QQHHBBBBi", raw, 217+28*i) for i in range(raw[143])]
        print("Captured drag", points)
        assert [(p[6], p[2]) for p in points] == [(0,46),(1,146),(1,46),(2,46)]
    expect(g, "returned", lines, 2, tip=tip, caret=2)
    button(g, True)
    button(g, False)
    # An edit distinguishes a caret from an accidental word selection,
    # even if the display has not yet caught up with the second click.
    g.key("x")
    text = START[:2]+"x"+START[2:]
    expect(g, "inserted", lines, 2, tip=tip, caret=3, content=text, notice="Modified")
    g.key("ctrl", "w")
    expect(g, "discard", lines, 2, tip=tip, caret=3, content=text, closing=True)
    g.key("y")
    scene(g, "closed", lines, [LEFT, RIGHT], None, cursor=tip)
    finish(g, lines, cursor=tip)


def paired_clicks(g, folder, plan, lines):
    choose(g, "tide", True, "edit")
    expect(g, "bound", lines, 2, content="Low tide", notice="Ctrl+S saves")
    g.key("home")
    tip = (606, 304)
    move_pointer(g, *tip)
    expect(g, "aim", lines, 2, content="Low tide", caret=0, tip=tip)
    plan.stop("window", "$rdi == 2 && *(unsigned short*)0x401fe010 == 0x701")
    plan.delay(.25)
    plan.stop("grid", "$rdi == 4 && $rsi == 0 && *(long long*)0x401fe008 == 497 && "
              "*(unsigned char*)0x401fe09f > 0", "scene")
    plan.commands.append("dump binary memory pair 0x401fe010 0x401fe201")
    with trace_plan(folder, plan, "field-word") as (path, done):
        button(g, True)
        wait(path/"delayed")
        button(g, False)
        button(g, True)
        button(g, False)
        done()
        raw = (path/"pair").read_bytes()
        points = [struct.unpack_from("<QQHHBBBBi", raw, 217+28*i) for i in range(raw[143])]
        shown, = struct.unpack_from("<Q", raw, 41)
        print("Shown", shown, "clicks", points)
        assert [p[6] for p in points] == [0, 2, 0, 2]
        assert all(p[0] == shown != 0 and p[2:4] == (46, 40) for p in points)
        assert 0 <= points[2][1]-points[0][1] <= 500_000_000
    expect(g, "word", lines, 2, content="Low tide", caret=3, anchor=0, tip=tip)
    g.key("z")
    expect(g, "replaced", lines, 2, content="z tide", caret=1, notice="Modified", tip=tip)
    g.key("ctrl", "s")
    expect(g, "saved", lines, 2, content="z tide", caret=1, notice="Saved (durable)", tip=tip)
    move_pointer(g, 100, 100)
    g.key("ctrl", "w")
    scene(g, "closed", lines, [LEFT, RIGHT], None, cursor=(100, 100))
    finish(g, lines, cursor=(100, 100))


def regression(case):
    package = (BUILD/("field.pkg" if case == "ordinary" else "field-input.pkg")).read_bytes()
    with workspace({"one":package}) as folder:
        with visit(folder, "install-"+case) as g:
            register(g, package)
        first = registration(folder, package)
        with observed(folder, case, package) as (g, plan):
            lines = drafts(g)
            launch(g)
            expect(g, "loaded", lines, None)
            select_app(g)
            expect(g, "focused", lines, 2)
            if case == "drag":
                reversal(g, folder, plan, lines)
            elif case == "pair":
                paired_clicks(g, folder, plan, lines)
            else:
                confirmation(g, folder, plan, lines, case)
        assert registration(folder, package) == first
        disk = Volume(folder/"volume-0.img")
        disk.verify()
        expected = {"drag": b"Low tide", "pair": b"z tide"}.get(case, b"Low tidexz")
        assert disk.read("projects/tide") == expected
        assert disk.read("projects/other") == b"Keep me"
    print("PASS installed input", case, flush=True)


def main():
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    for case in ("chord", "early", "ordinary", "drag", "pair"):
        regression(case)
    package = (BUILD/"field-input.pkg").read_bytes()
    with workspace({"one":package}) as folder:
        with visit(folder, "install-detail") as g:
            register(g, package)
        first = registration(folder, package)
        with visit(folder, "input-detail") as g:
            exercise(g)
        assert registration(folder, package) == first
        disk = Volume(folder/"volume-0.img")
        assert disk.read("projects/tide") == b"Low tide Log\npier"
        assert disk.read("projects/other") == b"Keep me"
        with visit(folder, "cold-detail") as g:
            g.submit("edited", "read @projects/tide", "Low tide Log", "pier")
            g.submit("unchanged", "read @projects/other", "Keep me")
    print("PASS installed window input, two terminal drafts, exact saved and sibling files after restart",flush=True)


if __name__ == "__main__":
    main()
