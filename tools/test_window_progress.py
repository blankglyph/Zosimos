"""Interactive publication in the installed direct client on a normal paired desktop."""
import struct

from test_window_continuity import (
    BUILD, FIRST, FUNCTIONAL, LEFT, RIGHT, PROMPT, Volume, choose, drafts, expect,
    finish, launch, observed, owners, progress, register, registration,
    scene, select_app, select_profile, settled, stable, throttle, trace_plan,
    visit, workspace, writes,
)
from test_boot import symbols
from test_window_recovery import stopped_counts
from test_window_scene import panel
from test_grid import move_pointer
from test_system import button
from test_cursor import NW_SE
from test_selection import wait


def prepare(g, lines):
    launch(g)
    expect(g, "loaded", lines, None)
    choose(g, "tide", True, "edit")
    expect(g, "file", lines, 2, content="Low tide", notice="Ctrl+S saves")
    g.key("a")
    expect(g, "dirty", lines, 2, content=FIRST, notice="Modified")


def busy(g, lines, restore, trace=None):
    start = writes(g)
    if not trace:
        throttle(g, 1)
    try:
        g.key("ctrl", "s")
        if trace:
            wait(trace/"delayed")
            issued = writes(g)
            assert issued == start+23
        else:
            issued = progress(g, start)
        expect(g, "saving", lines, 2, content=FIRST, notice="Saving...")
        g.key("b")
        later = FIRST+"b"
        expect(g, "editable", lines, 2, content=later, notice="Saving...")
        g.key("ctrl", "s")
        expect(g, "no-repeat", lines, 2, content=later, notice="Already saving. Keep editing")
        g.key("ctrl", "w")
        expect(g, "pending-close", lines, 2, content=later, closing="Saving. Esc stay")
        g.key("esc")
        expect(g, "stay", lines, 2, content=later, notice="Already saving. Keep editing")
        g.key("c")
        later += "c"
        expect(g, "after-escape", lines, 2, content=later, notice="Saving...")
        g.key("ctrl", "bracket_right")
        expect(g, "peer", lines, 1, order=(1,2,0), content=later, notice="Saving...")
        g.key("r")
        lines[1][-1] += "r"
        expect(g, "right", lines, 1, order=(1,2,0), content=later, notice="Saving...")
        g.key("ctrl", "bracket_right")
        expect(g, "left", lines, 0, order=(0,1,2), content=later, notice="Saving...")
        g.key("l")
        lines[0][-1] += "l"
        expect(g, "left-typing", lines, 0, order=(0,1,2), content=later, notice="Saving...")
        g.key("ctrl", "bracket_right")
        expect(g, "both", lines, 1, order=(1,0,2), content=later, notice="Saving...")
        select_app(g, step="return")
        expect(g, "active", lines, 2, content=later, notice="Saving...")
        if trace:
            mid = writes(g)
            assert mid == issued
        else:
            mid = progress(g, issued)
            assert start < issued < mid < start+23
    finally:
        if not trace:
            throttle(g, 0)
    expect(g, "ack", lines, 2, content=later, notice="Saved. Later edits unsaved")
    print("One publication, edits and cancellation before completion", start, issued, mid, writes(g))
    assert writes(g) == start+23
    g.key("ctrl", "w")
    expect(g, "dirty-close", lines, 2, content=later, closing=True)
    g.key("y")
    scene(g, "closed", lines, [LEFT, RIGHT], None)
    restore()
    for i in (1, 0):
        g.key("ctrl", "bracket_right")
        scene(g, "return-"+str(i), lines, [LEFT, RIGHT], i)
        g.key("backspace")
        lines[i][-1] = lines[i][-1][:-1]
        g.key("ret")
        lines[i].extend(["right" if i else "left", PROMPT])
        scene(g, "run-"+str(i), lines, [LEFT, RIGHT], i)


def pressure(plan,*,private=None,receipt=None):
    # Previously six complete but uncollected ordinary requests excluded
    # all other ordinary borrowers. Occupy six idle records, without
    # touching live clients, from Begin_Save through the final reply.
    table = plan.images["kernel"]["kernel::request_pool"]
    plan.stop("window", "$rdi == 38 && *(char*)0x401fe011 == 43")
    for i in range(6):
        at = table+584*i
        plan.commands.extend([f"if *(long long*){at} || *(long long*){at+568}", "quit 6", "end",
                              f"set {{long long}}{at+568} = 1"])
    plan.stop("window", "$rdi == 17 && $rsi == 2")
    check = stopped_counts(plan, "two", private=private)
    # With an actual slow disk, arm the receipt stops separately just
    # before releasing the disk. Keep all six records occupied across it.
    if receipt is not None:
        plan = receipt
    plan.stop("filesystem", "$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 12", "persistent")
    # Discard just the successful reply payload. Require a value-only
    # check carrying the pre-write receipt on the existing document.
    plan.commands.extend(["dump binary memory published 0x401fe010 0x401fe048",
                          "set {long long}0x401fe008 = 0"])
    if receipt is None:
        plan.delay(6)
    plan.stop("filesystem", "$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 44", "persistent")
    plan.commands.append("dump binary memory check 0x401fe010 0x401fe048")
    for i in range(6):
        at = table+584*i
        plan.commands.extend([f"if *(long long*){at} || *(long long*){at+568} != 1", "quit 7", "end",
                              f"set {{long long}}{at+568} = 0"])
    return check


def verify(trace, check):
    [handles] = [t[2] for t in check(trace)["tasks"].values() if t[0] == "window"]
    assert sum(h[0] == 8 for h in handles.values()) == 2
    def header(name):
        return struct.unpack("<5B3x6Q", (trace/name).read_bytes())
    ack, query = header("published"), header("check")
    assert ack[:5] == (11,12,1,0,1) and query[:6] == (11,44,1,0,1,3)
    assert ack[6:8] == (len(FIRST),2) and query[6:8] == (len(FIRST),2)
    assert ack[8:] == query[8:] and ack[10] >> 63
    print("Two tickets under pressure, confirmed same publication", ack, query)


def frame(g, lines, folder, plan, restore):
    kernel = plan.images["kernel"]
    live = owners(g, folder, kernel, "live", ready=settled)
    [body] = [o for o in live["objects"].values() if o["owner"]=="window"]
    [slot] = [i for i,t in live["tasks"].items() if t[0]=="scene"]
    reader = kernel["kernel::loans"]+96*body["slot"]+32
    scene_task = kernel["kernel::tasks"]+3424*slot
    plan.stop("window", "$rdi == 0x425506")
    # A withdrawn proposal. Let the real scene refuse and release it.
    plan.commands.append("set {long long}0x401fe02a = 0")
    plan.stop("grid", "$rdi == 4 && (long long)$rsi == -12", "scene")
    plan.commands.append("shell touch refused")
    plan.stop("grid", f"$rdi == 4 && *(long long*){reader} == {scene_task}", "scene")
    seen = stopped_counts(plan, "reading")
    plan.delay(3)
    with trace_plan(folder, plan, "writer") as (trace, done):
        g.key("b")
        wait(trace/"refused")
        g.key("c")
        wait(trace/"delayed")
        done()
    data = seen(trace)
    assert any(o["owner"]=="window" and o["reading"] and o["writer"] for o in data["objects"].values())
    g.key("d")
    expect(g, "still-old", lines, 2, content=FIRST, notice="Modified")
    later = FIRST+"bcd"
    expect(g, "returned", lines, 2, content=later, notice="Modified")
    assert writes(g) == 0
    g.key("ctrl", "w")
    expect(g, "question", lines, 2, content=later, closing=True)
    g.key("y")
    scene(g, "close", lines, [LEFT,RIGHT], None)
    restore()
    finish(g, lines)
    print("PASS refused frame, held reader, retained typing and released writer")


UNKNOWN = "Check file. Save unconfirmed"
REVIEW = "Save unconfirmed. Y discard/Esc"


def closing(g, lines, restore, later):
    start = writes(g)
    throttle(g, 1)
    try:
        g.key("ctrl", "s")
        issued = progress(g, start)
        expect(g, "saving", lines, 2, content=FIRST, notice="Saving...")
        if later:
            g.key("b")
        text = FIRST+"b" if later else FIRST
        g.key("ctrl", "w")
        expect(g, "pending-close", lines, 2, content=text, closing="Saving. Esc stay")
        assert start < issued <= writes(g) < start+23
    finally:
        throttle(g, 0)
    label = "Saved. Discard edits? Y / Esc" if later else "Saved. Y close / Esc stay"
    expect(g, "confirmed-close", lines, 2, content=text, closing=label)
    g.key("esc")
    expect(g, "stayed", lines, 2, content=text,
           notice="Saved. Later edits unsaved" if later else "Saved (durable)")
    g.key("ctrl", "w")
    if later:
        expect(g, "fresh-question", lines, 2, content=text, closing=True)
        g.key("y")
    scene(g, "closed", lines, [LEFT, RIGHT], None)
    restore()
    finish(g, lines)
    assert writes(g) == start+23


def interruption(g, lines, folder, plan, restore, case):
    # Interrupt only after the real device has published revision two.
    # Either lose the provider, or retire Field while the reply is pending.
    plan.images["filesystem"] = symbols(folder, "filesystem")
    plan.stop("filesystem", "$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 12", "persistent")
    if case == "provider":
        plan.commands.extend(["set $rdi = 1", "set $rsi = 77"])
    if case in ("timeout", "close-timeout"):
        plan.commands.append("set {long long}0x401fe008 = 0")
        plan.stop("filesystem", "$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 44", "persistent")
    plan.delay(5)
    with trace_plan(folder, plan, case) as (trace, done):
        g.key("ctrl", "s")
        wait(trace/"delayed")
        done()
    assert writes(g) == 23
    g.key("b")
    notice = "Checking save..." if case in ("timeout", "close-timeout") else "Saving..."
    expect(g, "later", lines, 2, content=FIRST+"b", notice=notice)
    if case != "replace":
        text = FIRST+"b"
        if case == "close-timeout":
            g.key("ctrl", "w")
            expect(g, "pending-close", lines, 2, content=text, closing="Saving. Esc stay")
            g.edge(True, "y")
            try:
                expect(g, "uncertain-close", lines, 2, content=text, closing=REVIEW)
            finally:
                g.edge(False, "y")
            g.key("ctrl", "y")
            expect(g, "no-chord", lines, 2, content=text, closing=REVIEW)
            g.key("esc")
        expect(g, "unknown", lines, 2, content=text, notice=UNKNOWN)
        g.key("c")
        text += "c"
        expect(g, "still-unknown", lines, 2, content=text, notice=UNKNOWN)
        g.key("ctrl", "s")
        expect(g, "no-authority", lines, 2, content=text, notice="No write. Save unconfirmed")
        small = {}
        if case == "close-timeout":
            move_pointer(g, 1366, 782)
            expect(g, "resize", lines, 2, content=text, notice="No write. Save unconfirmed",
                   tip=(1366, 782), resize=NW_SE)
            button(g, True)
            move_pointer(g, 1206, 654)
            small = dict(area=(552, 224, 656, 432), tip=(1206, 654), resize=NW_SE)
            expect(g, "minimum", lines, 2, content=text, notice="No write. Save unconfirmed", **small)
            button(g, False)
            move_pointer(g, 100, 100)
            small = dict(area=small["area"], tip=(100, 100))
            expect(g, "released", lines, 2, content=text, notice="No write. Save unconfirmed", **small)
        g.key("ctrl", "w")
        expect(g, "stay-dirty", lines, 2, content=text, closing=REVIEW, **small)
        g.key("y")
    else:
        g.key("f5")
        panel(g, "status", "Enter focus/X stop/Esc  field", third=True)
        g.key("x")
        panel(g, "stop", "Force quit? Unsaved work will be lost. Y yes / Esc stay", third=True)
        g.key("y")
        panel(g, "ended", "App ended unexpectedly. F5 to reopen.")
        g.key("esc")
    cursor = (100, 100) if case == "close-timeout" else None
    scene(g, "returned", lines, [LEFT,RIGHT], None, cursor=cursor)
    if case in ("timeout", "close-timeout"):
        restore()
    if case == "replace":
        restore()
        launch(g, step="reuse")
        expect(g, "new", lines, None)
        choose(g, "tide", True, "fresh")
        expect(g, "submitted", lines, 2, content=FIRST, notice="Ctrl+S saves")
        g.key("ctrl", "w")
        scene(g, "returned-again", lines, [LEFT,RIGHT], None)
        restore()
    finish(g, lines, cursor=cursor)
    assert writes(g) == 23
    print("PASS interrupted", case, "without replay")


def conflict(g, lines, folder, plan):
    # A peer moves the selected file. Delay the actual refusal so Close
    # can overlap a known failure as well as the unknown-commit case.
    g.key("ctrl", "bracket_right")
    def peer(step):
        expect(g, step, lines, 1, order=(1,2,0), content=FIRST, notice="Modified")
    peer("right")
    g.key("ret")
    lines[1].extend(["right", PROMPT])
    peer("right-ran")
    for i, cmd in enumerate(("cd @projects", "move tide ebb")):
        g.type(cmd+"\n")
        lines[1][-1] += cmd
        lines[1].append(PROMPT)
        peer("move-"+str(i))
    select_app(g, step="back")
    expect(g, "stale", lines, 2, content=FIRST, notice="Modified")
    before = writes(g)
    plan.images["filesystem"] = symbols(folder, "filesystem")
    plan.stop("filesystem", "$rdi == 4 && (long long)$rsi == -20", "persistent")
    plan.delay(4)
    with trace_plan(folder, plan, "conflict") as (trace, done):
        g.key("ctrl", "s")
        wait(trace/"delayed")
        done()
    g.key("ctrl", "w")
    expect(g, "pending", lines, 2, content=FIRST, closing="Saving. Esc stay")
    expect(g, "failed", lines, 2, content=FIRST, closing="Save failed. Y discard/Esc stay")
    g.key("esc")
    expect(g, "reason", lines, 2, content=FIRST, notice="File changed. Draft kept")
    g.key("ctrl", "w")
    expect(g, "again", lines, 2, content=FIRST, closing="Save failed. Y discard/Esc stay")
    g.key("y")
    scene(g, "returned", lines, [LEFT,RIGHT], None)
    finish(g, lines, ran_right=True)
    assert writes(g) == before


def exercise(case):
    package = (BUILD/"field-progress.pkg").read_bytes()
    with workspace({"one":package}) as folder:
        with visit(folder, "install-progress-"+case) as g:
            register(g, package)
        first = registration(folder, package)
        with observed(folder, case, package) as (g, plan):
            lines = drafts(g)
            def baseline(name):
                return stable(owners(g, folder, plan.images["kernel"], name, ready=settled))
            before = baseline("two-shells")
            def restore():
                assert baseline("retired") == before
            prepare(g, lines)
            if case == "pressure":
                plan.images["filesystem"] = symbols(folder, "filesystem")
                check = pressure(plan)
                with trace_plan(folder, plan, case) as (trace, done):
                    busy(g, lines, restore, trace)
                    done()
                verify(trace, check)
            elif case in ("close-clean", "close-later"):
                closing(g, lines, restore, case == "close-later")
            elif case in ("provider", "timeout", "replace", "close-timeout"):
                interruption(g, lines, folder, plan, restore, case)
            elif case == "conflict":
                conflict(g, lines, folder, plan)
            elif case == "writer":
                frame(g, lines, folder, plan, restore)
            else:
                busy(g, lines, restore)
        assert registration(folder, package) == first
        disk = Volume(folder/"volume-0.img")
        disk.verify()
        if case == "writer":
            assert disk.read("projects/tide") == b"Low tide"
            assert disk.read("projects/other") == b"Keep me"
            return
        if case == "conflict":
            assert "projects/tide" not in disk.paths and disk.read("projects/ebb") == b"Low tide"
            with visit(folder, "cold-conflict") as g:
                g.submit("moved", "read @projects/ebb", "Low tide")
                g.submit("other", "read @projects/other", "Keep me")
            print("PASS conflict preserves peer move and both files")
            return
        assert disk.read("projects/tide") == FIRST.encode()
        assert disk.read("projects/other") == b"Keep me"
        with visit(folder, "cold-progress-"+case) as g:
            g.submit("submitted-only", "read @projects/tide", FIRST)
            g.submit("other", "read @projects/other", "Keep me")
    print("PASS", case, "exact cold snapshot and sibling")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    for case in ("ordinary", "pressure", "writer", "replace", "provider", "timeout",
                 "close-clean", "close-later", "close-timeout", "conflict"):
        exercise(case)
