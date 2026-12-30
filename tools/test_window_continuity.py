"""Bounded typing and refused replacement on a real installed Field desktop."""
import argparse
from contextlib import contextmanager
import struct
from hashlib import sha256
import time

from test_boot import symbols
from test_display import capture
from test_window_owners import capture as owners, settled, stable
from volume import append
from test_input_selection import throttle, writes
from test_window_document import (BUILD, FUNCTIONAL, LEFT, RIGHT, PROMPT, Volume,
                                  choose, drafts, expect, launch, register, registration,
                                  scene, select_app, select_profile, visit, workspace)
from test_window_recovery import Schedule, images, machine, profile, A, trace_plan, panel
from window_pixels import three

FIRST = "Low tidea"
SENTENCE = " this note should still be in the same window after i save the old document."


def progress(g, before):
    print("Await write after", before, flush=True)
    until = time.monotonic() + 8
    while writes(g) == before:
        assert time.monotonic() < until, "did not observe the next real write"
        time.sleep(.04)
    return writes(g)


def picture(g, name):
    data = capture(g.execute, g.name+"-"+name, 1920, 1080, first=False)
    print("Whole frame", name, sha256(data).hexdigest(), flush=True)
    return data


def sentence(g, lines, before, n):
    text = SENTENCE[:n]
    assert len(text) == n
    print("Individual keys", n, repr(text), flush=True)
    start = writes(g)
    throttle(g, 1)
    try:
        g.key("ctrl", "s")
        issued = progress(g, start)
        g.type(text)
        mid = progress(g, writes(g))
        assert picture(g, "pending1") == before
        late = progress(g, mid)
        assert picture(g, "pending2") == before
    finally:
        throttle(g, 0)
    # The delayed save may publish its own clean frame before the next edit.
    # Require the whole sentence without sending a rescue keystroke.
    try:
        expect(g, "ordered", lines, 2, content=FIRST+text, notice="Modified")
    except AssertionError:
        if picture(g, "settled") == three(lines, 2, content=FIRST, notice="Saved (durable)"):
            print("Writes", start, issued, mid, late, writes(g))
            assert start < issued < mid < late < writes(g)
            raise AssertionError(f"all {n} keys missing, focused window still shows Saved (durable)") from None
        raise
    end = writes(g)
    print("Writes", start, issued, mid, late, end)
    assert start < issued < mid < late < end
    g.key("x")
    later = FIRST+text+"x"
    expect(g, "after", lines, 2, content=later, notice="Modified")
    g.key("ctrl", "w")
    expect(g, "question", lines, 2, content=later, closing=True)
    g.key("esc")
    expect(g, "stay", lines, 2, content=later, notice="Modified")
    g.key("ctrl", "w")
    expect(g, "deliberate", lines, 2, content=later, closing=True)
    g.key("y")
    return FIRST


def exhaust(g, lines, before):
    start = writes(g)
    throttle(g, 1)
    try:
        g.key("ctrl", "s")
        issued = progress(g, start)
        # Exactly two packets of distinct physical taps, including Enter
        # and another save. Neither is authorized after the next key.
        g.type(SENTENCE[:63]+"\n")
        g.type(SENTENCE[:63])
        g.key("ctrl", "s")
        full = progress(g, writes(g))
        assert picture(g, "full") == before
        g.edge(True, "z")
        try:
            def waiting(step):
                expect(g, step, lines, None, title="Input lost. Waiting for app",
                       content=FIRST, notice="Modified", body_active=True)
            waiting("interrupted")
            g.key("x")
            select_app(g, step="too-soon")
            waiting("no-early-return")
            mid = progress(g, writes(g))
            waiting("still-waiting")
        finally:
            g.edge(False, "z")
        g.key("ctrl", "bracket_right")
        lines[1].extend(["right", PROMPT])
        def peer(step, stalled):
            expect(g, step, lines, 1, order=(1, 2, 0), content=FIRST, body_active=stalled,
                   notice="Modified" if stalled else "Saved (durable)",
                   title="Input lost. Waiting for app" if stalled else "Input lost. F5 then Enter")
        expect(g, "peer", [lines[0], lines[1][:-2]], 1, order=(1, 2, 0), content=FIRST,
               title="Input lost. Waiting for app", notice="Modified", body_active=True)
        g.key("ret")
        peer("right-ran", True)
        busy = progress(g, writes(g))
    finally:
        throttle(g, 0)
    peer("published", False)
    end = writes(g)
    print("Writes before save, issued, full, warning, peer, settled", start, issued, full, mid, busy, end)
    assert start < issued < full < mid < busy < end
    g.type("read @projects/tide\n")
    lines[1][-1] += "read @projects/tide"
    lines[1].extend([FIRST, PROMPT])
    peer("submitted", False)
    select_app(g, step="explicit")
    expect(g, "ready", lines, 2, content=FIRST, notice="Saved (durable)")
    g.key("b")
    later = FIRST+"b"
    expect(g, "new-only", lines, 2, content=later, notice="Modified")
    g.key("ctrl", "s")
    expect(g, "saved-new", lines, 2, content=later, notice="Saved (durable)")
    g.key("ctrl", "w")
    return later


def chosen(state):
    # Only the three holders of this binding. The provider mints a
    # different method (> 2**32) for every open, even of the same name.
    return {label: [(j, op, gen) for j, (kind, op, gen) in caps.items()
                    if kind == 6 and op > 2**32]
            for label, _, caps in state["tasks"].values()
            if label in ("window", "desktop", "scene")}


def original(state):
    roots = chosen(state)
    assert set(roots) == {"desktop", "scene", "window"}, roots
    assert all(len(x) == 1 for x in roots.values()), roots
    assert len({x[0][1] for x in roots.values()}) == 1, roots
    return roots


def refused(g, lines, target, snap):
    prior = original(snap("writer"))
    choose(g, target, True, "cancel", False)
    expect(g, "cancelled", lines, None, content=FIRST, notice="Modified")
    select_app(g, step="resume")
    expect(g, "back", lines, 2, content=FIRST, notice="Modified")
    choose(g, target, True, "again")
    kept = three(lines, 2, content=FIRST, notice="Save first. Ctrl+S or Esc")
    old = three(lines, 2, content=FIRST, notice="Draft kept. Close before open")
    refusal = g.verify_pixels("refused", [(0, kept)], alternative=[(0, old)])
    print("Refused", target, sha256(refusal).hexdigest(), flush=True)
    assert original(snap("retained")) == prior
    g.key("ctrl", "w")
    expect(g, "question", lines, 2, content=FIRST, closing=True)
    g.key("esc")
    g.verify_pixels("stay", [(0, refusal)], alternative=[(0, three(lines, 2, content=FIRST, notice="Modified"))])
    g.key("b")
    later = FIRST+"b"
    expect(g, "more", lines, 2, content=later, notice="Modified")
    g.key("ctrl", "s")
    saved = three(lines, 2, content=later, notice="Saved (durable)")
    lost = three(lines, 2, content=later, notice="No edit access. F4 to open")
    result = g.verify_pixels("original", [(0, saved)], alternative=[(0, lost)])
    print("After Ctrl+S", sha256(result).hexdigest(), flush=True)
    assert result == saved, f"refused {target} removed original writer, No edit access. F4 to open"
    assert refusal == kept, "missing save guidance"
    assert original(snap("after-save")) == prior
    g.key("ctrl", "w")
    return later


def finish(g, lines, ran_right=False, cursor=None):
    for i, name in ((1, "right"), (0, "left")):
        g.key("ctrl", "bracket_right")
        scene(g, "selected-"+name, lines, [LEFT, RIGHT], i, cursor=cursor)
        if i == 1 and ran_right:
            continue
        g.key("ret")
        lines[i].extend([name, PROMPT])
        scene(g, "ran-"+name, lines, [LEFT, RIGHT], i, cursor=cursor)


def destinations(g, lines, snap):
    prior = original(snap("A"))
    g.key("ctrl", "w")
    expect(g, "closing", lines, 2, content=FIRST, closing=True)
    choose(g, "other", True, "while-closing")
    expect(g, "still-closing", lines, 2, content=FIRST, closing=True)
    g.key("esc")
    expect(g, "stayed", lines, 2, content=FIRST, notice="Open cancelled. Draft kept")
    assert original(snap("still-A")) == prior
    g.key("ctrl", "s")
    expect(g, "first-saved", lines, 2, content=FIRST, notice="Saved (durable)")
    for name, notice in (("long", "File larger than 256 bytes"), ("invalid", "Needs plain ASCII text")):
        choose(g, name, True, name)
        expect(g, name, lines, 2, content=FIRST, notice=notice)
        assert original(snap(name)) == prior
    g.key("d")
    saved = FIRST+"d"
    expect(g, "local", lines, 2, content=saved, notice="Modified")
    g.key("ctrl", "s")
    expect(g, "still-saved", lines, 2, content=saved, notice="Saved (durable)")
    choose(g, "other", False, "legitimate")
    expect(g, "sibling", lines, 2, content="Keep me", notice="Read only")
    sibling = original(snap("B"))
    assert sibling["window"][0][1] != prior["window"][0][1]
    g.key("ctrl", "s")
    expect(g, "read-only", lines, 2, content="Keep me", notice="Read only. File unchanged")
    g.key("z")
    expect(g, "draft", lines, 2, content="Keep mez", notice="Modified")
    g.key("f3")
    panel(g, "real-revoke", "File access revoked. Esc back.", third=True)
    g.key("esc")
    expect(g, "revoked", lines, None, content="Keep mez", notice="Access revoked")
    assert not any(chosen(snap("withdrawn")).values())
    select_app(g, step="fresh")
    expect(g, "back", lines, 2, content="Keep mez", notice="Access revoked")
    g.key("ctrl", "s")
    expect(g, "no-write", lines, 2, content="Keep mez", notice="No write access. Draft kept")
    g.key("ctrl", "w")
    expect(g, "final-close", lines, 2, content="Keep mez", closing=True)
    g.key("y")
    return saved


def during(g, lines, snap):
    # The first save holds the following three keys for the same event.
    # F4 changes readers during the second write. Only b was submitted.
    prior = original(snap("prior"))
    start = writes(g)
    throttle(g, 2)
    try:
        g.key("ctrl", "s")
        issued = progress(g, start)
        g.key("b")
        g.key("ctrl", "s")
        g.key("c")
        boundary = issued
        while boundary < start+24:
            boundary = progress(g, boundary)
        g.key("f4")
        mode = "@projects   R read   E edit   Esc cancel"
        panel(g, "delayed-picker", mode, third=True)
        mid = progress(g, writes(g))
    finally:
        throttle(g, 0)
    submitted = FIRST+"b"
    draft = three(lines, None, content=submitted, notice="Saved (durable)", panel=mode)
    g.verify_pixels("saved-during", [(0, draft)])
    panel(g, "still-open", mode, third=True)
    end = writes(g)
    print("Two actual publications", start, issued, boundary, mid, end)
    assert start < issued < boundary < mid < end and end-start == 46
    g.key("esc")
    expect(g, "cancel-picker", lines, None, content=submitted, notice="Saved (durable)")
    select_app(g, step="activate")
    expect(g, "review", lines, 2, content=submitted, notice="Saved (durable)")
    assert original(snap("still-original")) == prior
    # Only a fresh c can dirty the draft. It must still prevent replacement.
    g.key("c")
    later = submitted+"c"
    expect(g, "dirty", lines, 2, content=later, notice="Modified")
    choose(g, "other", True, "other")
    expect(g, "no-switch", lines, 2, content=later, notice="Save first. Ctrl+S or Esc")
    assert original(snap("same")) == prior
    g.key("esc")
    expect(g, "cancel", lines, 2, content=later, notice="Modified")
    g.key("ctrl", "s")
    expect(g, "all", lines, 2, content=later, notice="Saved (durable)")
    g.key("ctrl", "w")
    return later


@contextmanager
def observed(folder, case, one):
    with machine(folder, "continuity-"+case, profile(A), debug=True) as (g, vm):
        yield g, Schedule(images(folder, one))
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0


def key_batch(plan, name, key):
    plan.stop("grid", "$rdi == 4 && $rsi == 0 && *(long long*)0x401fe008 == 81 && "
              f"*(unsigned short*)0x401fe018 == {1+256*ord(key)}", "input")
    plan.commands.append(f"dump binary memory {name} 0x401fe010 0x401fe061")


def event(plan, name, n=None):
    match = "" if n is None else f" && *(unsigned char*)0x401fe053 == {n}"
    plan.stop("grid", "$rdi == 4 && $rsi == 0 && *(long long*)0x401fe008 == 142"+match, "scene")
    plan.commands.append(f"dump binary memory {name} 0x401fe010 0x401fe09e")


def packet(trace, name, text, *, interrupted=False, close=False):
    raw = (trace/name).read_bytes()
    assert len(raw) == 142 and raw[0] == 1
    binding = struct.unpack_from("<QQ", raw, 1)
    assert all(binding) and bool(struct.unpack_from("<Q", raw, 49)[0]) == close
    print("Window reply", name, binding, tuple(raw[65:70]), repr(raw[70:134]), flush=True)
    assert raw[65:70] == bytes([close or not interrupted, interrupted, len(text), 0, 0])
    assert raw[70:] == text.encode().ljust(72, bytes(1))
    return binding


def generation(trace, name, key):
    raw = (trace/name).read_bytes()
    assert len(raw) == 81 and raw[8:73] == bytes([1, ord(key)])+bytes(63) and any(raw[73:])
    value, = struct.unpack_from("<Q", raw)
    print("Service packet", name, value, repr(key), flush=True)
    assert value
    return value


def delayed(g, lines, before, folder, plan, case):
    # Observe ordinary binaries. No task delay or modification. The real
    # disk hold keeps Field inside its guarded save until after the action.
    loss = case == "recover"
    split = case == "split"
    close = case == "close"
    transfer = case == "transfer"
    stop = case == "exit"
    start = writes(g)
    throttle(g, 1)
    try:
        key_batch(plan, "old", chr(19))
        with trace_plan(folder, plan, case+"-admit") as (trace, done):
            g.key("ctrl", "s")
            done()
            old = generation(trace, "old", chr(19))
        issued = progress(g, start)
        g.key("b")
        if split or loss:
            g.type(SENTENCE[:63])
            if split:
                g.key("z")
            else:
                g.type("d"*63+"\n")
        mid = progress(g, writes(g))
        assert picture(g, "before-action") == before
        if loss:
            g.key("z")
            expect(g, "warning", lines, None, content=FIRST, notice="Modified", body_active=True,
                   title="Input lost. Waiting for app")
        elif close or transfer:
            g.key("ctrl", "w" if close else "bracket_right")
        elif stop:
            g.key("f5")
            panel(g, "kill-status", "Enter focus/X stop/Esc  field", third=True)
            g.key("x")
            panel(g, "stop", "Force quit? Unsaved work will be lost. Y yes / Esc stay", third=True)
            g.key("y")
            panel(g, "ended", "App ended unexpectedly. F5 to reopen.")
            g.key("esc")
            scene(g, "gone", lines, [LEFT, RIGHT], None)
        busy = progress(g, writes(g))
        picture(g, "while-pending")
        if not stop:
            pickup = Schedule(plan.images)
            if split:
                event(pickup, "prefix", 64)
                event(pickup, "suffix", 1)
            else:
                event(pickup, "cancelled")
            with trace_plan(folder, pickup, case+"-read") as (trace, done):
                throttle(g, 0)
                done()
                if split:
                    kept = "b"+SENTENCE[:63]
                    assert packet(trace, "prefix", kept) == packet(trace, "suffix", "z")
                else:
                    owner = packet(trace, "cancelled", "", interrupted=True, close=close)
        if loss:
            for step in ("saved", "still-inert"):
                expect(g, step, lines, None, content=FIRST, notice="Saved (durable)",
                       title="Input lost. F5 then Enter")
                if step == "saved":
                    g.key("x")
                    g.key("ret")
            select_app(g, step="renew")
            expect(g, "accepted-focus", lines, 2, content=FIRST, notice="Saved (durable)")
            fresh = Schedule(plan.images)
            key_batch(fresh, "new", "c")
            event(fresh, "accepted", 1)
            with trace_plan(folder, fresh, "fresh") as (trace, done):
                g.key("c")
                done()
                assert generation(trace, "new", "c") > old
                assert packet(trace, "accepted", "c") == owner
    finally:
        throttle(g, 0)
    if stop:
        launch(g, step="reuse")
        expect(g, "new-window", lines, None)
        choose(g, "tide", True, "new-grant")
        expect(g, "original", lines, 2, content=FIRST, notice="Ctrl+S saves")
    if transfer:
        expect(g, "peer", lines, 1, order=(1, 2, 0), content=FIRST, notice="Saved (durable)")
        select_app(g, step="return")
        expect(g, "resumed", lines, 2, content=FIRST, notice="Saved (durable)")
    if close:
        expect(g, "review", lines, 2, content=FIRST, closing="Key cancelled. Y close/Esc stay")
        g.key("esc")
        expect(g, "kept", lines, 2, content=FIRST, notice="Saved (durable)")
    if split:
        expect(g, "both", lines, 2, content=FIRST+kept+"z", notice="Modified")
    else:
        if not loss:
            g.key("c")
        expect(g, "just-c", lines, 2, content=FIRST+"c", notice="Modified")
    end = writes(g)
    print("Write overlap", start, issued, mid, busy, end, flush=True)
    assert start < issued < mid < busy < end
    if split:
        g.key("ctrl", "w")
        expect(g, "discard", lines, 2, content=FIRST+kept+"z", closing=True)
        g.key("y")
        return FIRST
    g.key("ctrl", "s")
    expect(g, "fresh-save", lines, 2, content=FIRST+"c", notice="Saved (durable)")
    g.key("ctrl", "w")
    return FIRST+"c"


def run(case):
    select_profile(FUNCTIONAL)
    one = (BUILD/"field.pkg").read_bytes()
    with workspace({"one":one}) as folder:
        if case == "destinations":
            v = append(Volume(folder/"volume-0.img"), "projects/long", b"f"*257)
            append(v, "projects/invalid", b"bad"+bytes(1))
        with visit(folder, "install-"+case) as g:
            register(g, one)
        rec = registration(folder, one)
        traced = case in ("split", "recover", "close", "transfer", "exit")
        with (observed(folder, case, one) if traced else visit(folder, "work-"+case)) as visit_data:
            g, plan = visit_data if traced else (visit_data, None)
            lines = drafts(g)
            witness = case in ("tide", "other", "destinations", "during")
            if witness:
                kernel = symbols(folder, "kernel")
                def snap(step):
                    return owners(g, folder, kernel, step, ready=settled)
                baseline = snap("original-pair")
            launch(g)
            expect(g, "launched", lines, None)
            choose(g, "tide", True, "edit")
            expect(g, "bound", lines, 2, content="Low tide", notice="Ctrl+S saves")
            g.key("a")
            before = expect(g, "unsaved", lines, 2, content=FIRST, notice="Modified")
            if traced:
                saved = delayed(g, lines, before, folder, plan, case)
            elif case.startswith("keys"):
                saved = sentence(g, lines, before, int(case[4:]))
            elif case == "loss":
                saved = exhaust(g, lines, before)
            elif case == "destinations":
                saved = destinations(g, lines, snap)
            elif case == "during":
                saved = during(g, lines, snap)
            else:
                saved = refused(g, lines, case, snap)
            scene(g, "closed", lines, [LEFT, RIGHT], None)
            if witness:
                # Compare at retirement, before a new command can occupy
                # the very same slot with a later inspection generation.
                after = snap("both-returned")
                assert stable(after) == stable(baseline)
                assert not any(chosen(after).values())
            finish(g, lines, case == "loss")
        assert registration(folder, one) == rec
        v = Volume(folder/"volume-0.img")
        v.verify()
        assert v.read("projects/tide") == saved.encode()
        assert v.read("projects/other") == b"Keep me"
        if case == "destinations":
            assert v.read("projects/long") == b"f"*257 and v.read("projects/invalid") == b"bad"+bytes(1)
        with visit(folder, "cold-"+case) as g:
            g.submit("cold", "read @projects/tide", saved)
            g.submit("other", "read @projects/other", "Keep me")
        print("PASS", case, "both commands, cold", repr(saved), "and sibling intact", flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without -O")
    parser = argparse.ArgumentParser()
    parser.add_argument("case", choices=("keys64", "keys65", "loss", "split", "recover", "transfer", "close", "exit", "tide", "other", "during", "destinations"))
    run(parser.parse_args().case)
