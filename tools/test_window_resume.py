"""Check pending input and file choice across real pauses in an installed Field."""
import argparse
import struct

from test_window_continuity import (
    BUILD, FIRST, FUNCTIONAL, LEFT, RIGHT, PROMPT, Volume, choose, chosen, drafts,
    event, expect, finish, launch, observed, original, owners, packet, picture,
    progress, register, registration, scene, select_app, select_profile, settled,
    stable, three, throttle, trace_plan, visit, workspace, writes,
)
from test_window_recovery import stopped_counts
from test_window_input import move_pointer, tap
from test_start_menu import open_menu, press, menu_text

TIP = (606, 304)
MENU_TIP = (400, 984)


def menu_during_save(g, lines, snap):
    g.key("a")
    expect(g, "applied", lines, 2, content=FIRST, notice="Modified")
    original_state = snap("held-grant")
    start = writes(g)
    throttle(g, 1)
    try:
        g.key("ctrl", "s")
        issued = progress(g, start)
        open_menu(g, "save")
        press(g, "shutdown", 96, 1024)
        menu_text(g, "refusal", ("An app is open", "Close it and try again."))
        g.key("esc")
        expect(g, "intact", lines, 2, tip=MENU_TIP, content=FIRST, notice="Modified")
        busy = progress(g, writes(g))
    finally:
        throttle(g, 0)
    expect(g, "saved", lines, 2, tip=MENU_TIP, content=FIRST, notice="Saved (durable)")
    end = writes(g)
    print("Menu refusal during save", start, issued, busy, end)
    assert start < issued < busy < end and end-start == 23
    returned = snap("helper-returned")
    assert stable(original_state) == stable(returned)
    assert original(original_state) == original(returned)
    g.key("ctrl", "w")


def batch(g, lines, plan, folder, case):
    click = case.startswith("click")
    tip = TIP if click else None
    loss = case in ("plain", "interrupt", "click-loss")
    sent = FIRST+"b"
    tail = sent+"\nc"
    g.key("a")
    if click:
        move_pointer(g, *tip)
    before = expect(g, "applied", lines, 2, content=FIRST, notice="Modified", tip=tip)
    start = writes(g)
    throttle(g, 2)
    try:
        g.key("ctrl", "s")
        issued = progress(g, start)
        g.key("b")
        g.key("ctrl", "s")
        if click:
            tap(g)
        else:
            g.key("ret")
            g.key("c")
            g.key("ctrl", "s")
        assert picture(g, "first-write") == before
        early = writes(g)
        while early < start+14:
            early = progress(g, early)
        assert issued <= early < start+23
        if plan:
            event(plan, "pending", 2 if click else 5)
            with trace_plan(folder, plan, case+"-batch") as (path, done):
                done()
                if click:
                    record = (path/"pending").read_bytes()
                    assert record[65:70] == bytes([1, 0, 2, 1, 2])
                    assert record[70:134] == b"b\x13"+bytes(62)
                    assert struct.unpack_from("<II", record, 134) == (46, 32)
                else:
                    packet(path, "pending", "b\x13\rc\x13")
        second = writes(g)
        while second < start+24:
            second = progress(g, second)
        frame = picture(g, "second-write")
        notice = "Modified" if frame == before else "Saved (durable)"
        assert frame == three(lines, 2, content=FIRST, notice=notice, tip=tip)
        if loss:
            g.type("u"*64+"v"*64)
            progress(g, writes(g))
            assert picture(g, "full") == frame
            g.key("q")
            for step in ("warning", "no-return"):
                if step == "no-return":
                    g.key("x")
                    g.key("ret")
                expect(g, step, lines, None, title="Input lost. Waiting for app",
                       content=FIRST, notice=notice, body_active=True, tip=tip)
        elif case == "switch":
            g.key("ctrl", "bracket_right")
            expect(g, "away", lines, 1, order=(1, 2, 0), content=FIRST,
                   notice=notice, body_active=True)
            select_app(g)
            expect(g, "returned", lines, 2, content=FIRST, notice=notice)
        elif case == "close":
            g.key("ctrl", "w")
        busy = progress(g, writes(g))
        print("Before, issued, first held, second issued, still blocked", start, issued, early, second, busy)
        assert start < issued < start+23 < second < busy < start+46
    finally:
        throttle(g, 0)
    wanted = tail if case == "batch" else sent
    result = wanted
    if loss:
        def warning(value):
            return three(lines, None, title="Input lost. F5 then Enter",
                         content=value, notice="Saved (durable)", tip=tip)
        actual = g.verify_pixels("return", [(0, warning(sent))], alternative=[(0, warning(tail))])
        result = sent if actual == warning(sent) else tail
        g.key("x")
        g.key("ret")
        assert g.verify_pixels("unchanged", [(0, actual)]) == actual
        select_app(g)
    if case == "close":
        expect(g, "review", lines, 2, content=result, closing="Key cancelled. Y close/Esc stay")
        g.key("esc")
    caret = 2 if case == "click" else len(result)
    expect(g, "back", lines, 2, content=result, notice="Saved (durable)", caret=caret, tip=tip)
    count = writes(g)-start
    print("Before fresh typing", repr(result), count)
    assert count == {sent: 46, tail: 69}[result]
    g.key("z")
    edited = result[:caret]+"z"+result[caret:]
    expect(g, "new", lines, 2, content=edited, notice="Modified", caret=caret+1, tip=tip)
    g.key("ctrl", "w")
    expect(g, "choice", lines, 2, content=edited, closing=True, caret=caret+1, tip=tip)
    g.key("y")
    return result, wanted, "other"


def move_sibling(g, lines, commands, text, active=False):
    g.key("ctrl", "bracket_right")

    def right(step):
        expect(g, step, lines, 1, order=(1, 2, 0), body_active=active,
               content=text, notice="Ctrl+S saves")

    right("peer")
    g.key("ret")
    lines[1].extend(["right", PROMPT])
    right("ran-peer")
    for i, command in enumerate(commands):
        g.type(command+"\n")
        lines[1][-1] += command
        lines[1].append(PROMPT)
        right("moved-"+str(i))


def after_switch(g, lines, snap):
    prior = original(snap("original"))
    choose(g, "other", True, "switch")
    expect(g, "accepted", lines, 2, content="Keep me", notice="Ctrl+S saves")
    current = original(snap("accepted"))
    assert prior["window"][0][1] != current["window"][0][1]
    move_sibling(g, lines, ["move @projects/other @projects/ebb"], "Keep me")
    select_app(g, step="return")
    expect(g, "selected", lines, 2, content="Keep me", notice="Ctrl+S saves")
    g.key("d")
    expect(g, "edited", lines, 2, content="Keep med", notice="Modified")
    g.key("ctrl", "s")
    expect(g, "conflict", lines, 2, content="Keep med", notice="File changed. Draft kept")
    assert chosen(snap("conflict"))["window"] == []
    g.key("ctrl", "w")
    expect(g, "discard", lines, 2, content="Keep med", closing=True)
    g.key("y")


def rename(g, lines, plan, folder, case, snap, before):
    prior = original(snap("original"))
    # Use the existing guest scheduling fixture just before the second pickup.
    plan.stop("window", "$rdi == 2 && *(long long*)0x401fe000 == 0x57490003 && *(long long*)0x401fe008 == 8")
    plan.commands.append("dump binary memory serial 0x401fe010 0x401fe018")
    plan.delay(8)
    pending = stopped_counts(plan, "uncollected")
    with trace_plan(folder, plan, case) as (trace, done):
        choose(g, "other", True, "candidate")
        done()
        state = pending(trace)
        assert struct.unpack("<Q", (trace/"serial").read_bytes()) == (2,)
        grants = chosen(state)
        assert grants["window"] == prior["window"]
        for name in ("desktop", "scene"):
            assert len(grants[name]) == 2 and prior[name][0] in grants[name]
        assert len({x[1] for x in grants["desktop"] + grants["scene"]}) == 2
    pending_frame = three(lines, 2, content="Low tide", notice="Ctrl+S saves", body_active=False)
    active = g.verify_pixels("pending", [(0, pending_frame)], alternative=[(0, before)]) == before
    commands = ["move @projects/other @projects/ebb"] if case == "full" else ["cd @projects", "move other ebb"]
    move_sibling(g, lines, commands, "Low tide", active)
    still = snap("after-move")
    assert chosen(still) == grants
    assert [t[1] for t in still["tasks"].values() if t[0] == "window"] == [6]
    select_app(g, step="return")
    expect(g, "raised", lines, 2, content="Low tide", notice="Ctrl+S saves", body_active=active)
    expect(g, "refused", lines, 2, content="Low tide", notice="File changed. Choose again")
    current = chosen(snap("after-open"))
    print("Writer before, pending and after", prior, grants, current)
    g.key("d")
    text = "Low tided"
    expect(g, "edited", lines, 2, content=text, notice="Modified")
    g.key("ctrl", "s")
    saved = three(lines, 2, content=text, notice="Saved (durable)")
    denied = three(lines, 2, content=text, notice="No write access. Draft kept")
    ok = g.verify_pixels("save", [(0, saved)], alternative=[(0, denied)]) == saved
    print("Saved original", ok, "same writer", current == prior)
    g.key("ctrl", "w")
    if not ok:
        expect(g, "confirm", lines, 2, content=text, closing=True)
        g.key("y")
    return (text if ok else "Low tide"), text, "ebb", current == prior


def run(case):
    select_profile(FUNCTIONAL)
    one = (BUILD/"field.pkg").read_bytes()
    move = case in ("full", "relative", "after")
    with workspace({"one": one}, other_moved=move) as folder:
        with visit(folder, "install-"+case) as g:
            register(g, one)
        rec = registration(folder, one)
        trace = case != "plain"
        with (observed(folder, case, one) if trace else visit(folder, case)) as data:
            g, plan = data if trace else (data, None)
            lines = drafts(g)

            def snap(label):
                return owners(g, folder, plan.images["kernel"], label, ready=settled)

            if move or case == "menu":
                baseline = snap("baseline")
            launch(g)
            expect(g, "live", lines, None)
            choose(g, "tide", True, "edit")
            before = expect(g, "first", lines, 2, content="Low tide", notice="Ctrl+S saves")
            if case == "menu":
                menu_during_save(g, lines, snap)
                result = wanted = FIRST
                peer = "other"
            elif case == "after":
                after_switch(g, lines, snap)
                result = wanted = "Low tide"
                peer = "ebb"
            elif move:
                result, wanted, peer, preserved = rename(g, lines, plan, folder, case, snap, before)
            else:
                result, wanted, peer = batch(g, lines, plan, folder, case)
            cursor = TIP if case.startswith("click") else MENU_TIP if case == "menu" else None
            scene(g, "closed", lines, [LEFT, RIGHT], None, cursor=cursor)
            if move or case == "menu":
                closed = snap("closed")
                assert not any(chosen(closed).values())
                if case == "menu":
                    assert stable(closed) == stable(baseline)
            finish(g, lines, ran_right=move, cursor=cursor)
            if move:
                # Collect the normal shell's last finished command record.
                g.type("ps\n")
                lines[0][-1] += "ps"
                lines[0].extend(["No running commands.", PROMPT])
                scene(g, "no-jobs", lines, [LEFT, RIGHT], 0)
                after = snap("returned")
                assert not any(chosen(after).values()) and stable(after) == stable(baseline)
        assert rec == registration(folder, one)
        v = Volume(folder/"volume-0.img")
        v.verify()
        assert v.read("projects/tide") == result.encode()
        assert v.read("projects/"+peer) == b"Keep me"
        with visit(folder, "cold-"+case) as g:
            g.submit("original", "read @projects/tide", *result.split("\n"))
            g.submit("peer", "read @projects/"+peer, "Keep me")
        print("Cold", repr(result), peer, "unchanged")
        if case in ("full", "relative"):
            assert preserved and result == wanted, "refused replacement lost original writer"
        elif not move:
            assert result == wanted, "undispatched Enter, c and Save survived input loss"
    print("PASS Field resume", case)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("case", choices=("batch", "plain", "interrupt", "click", "click-loss",
                                         "switch", "close", "full", "relative", "after", "menu"))
    run(parser.parse_args().case)
