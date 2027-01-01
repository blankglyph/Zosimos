"""Select a terminal while its old view is leaving, then edit both drafts."""
import argparse
from hashlib import file_digest
from pathlib import Path
import struct
import tempfile
import time
import zipfile

from test_display import terminal_grid
from desktop_pixels import task_rows, title_point
from test_grid import pointer_tip
from test_tasks import (A, ARCHIVE, BUILD, FUNCTIONAL, LEFT, RIGHT, Schedule, button,
                        drafts, extract_kit, machine, move_pointer, profile, report_kit,
                        scene, select_profile, symbols)
from test_window_controls import MENU

POINTS = {"strip": (1030, 1062), "body": (1140, 445), "menu": (570, 388)}
NAMED = ("switch", *POINTS)
RELATIVE = ("cycle", "other")
CONTROL = ("observed", "detached", "once", "fresh", "ready", "repeat", "twice", "right-twice")
CASES = ("close-only", "detached", "held",
         *(f"{way}-{when}" for way in NAMED for when in ("waiting", "close", "ready")),
         *(f"{way}-{when}" for way in RELATIVE for when in ("waiting", "ready")),
         *("control-"+order for order in CONTROL))


def media(folder):
    for name in ("boot.img", "volume-0.img"):
        with (folder/name).open("rb") as source:
            yield file_digest(source, "sha256").hexdigest()


def wait(marker):
    end = time.monotonic()+5
    while not marker.exists():
        assert time.monotonic() < end, marker
        time.sleep(.005)


def schedule(folder, case, way, close, ready):
    plan = Schedule({n: symbols(folder, n) for n in ("kernel", "grid", "grid-view")})
    # Only extend the old right view's normal exit. Observe collection
    # before the successor binds, independently of how long a redraw takes.
    plan.stop("grid-view", "$rdi == 1", "reader2")
    plan.delay(3)
    if case == "detached":
        return plan

    action = "*(long long*)0x401fe000 == 24 && *(long long*)0x401fe008 == "
    def asleep(tag):
        plan.commands.append(f"dump binary value {tag}.state (long long)*(long long*)($task+728)")

    if close:
        plan.stop("grid", "$rdi == 4 && $rsi == 12 && "+action+"8", "input")
        plan.commands.append("dump binary memory close 0x401fe010 0x401fe018")
        plan.stop("grid", "$rdi == 2 && "+action+"16", "desktop")
        plan.commands.append("dump binary memory refusal 0x401fe010 0x401fe020")
        plan.stop("grid", "$rdi == 4 && $rsi == 0 && "+action+"0", "input")
        asleep("ack")
        plan.commands.append("shell touch ack")
    if not ready and way in NAMED:
        plan.stop("grid", "$rdi == 4 && $rsi == 10 && "+action+"8", "input")
        plan.commands.append("dump binary memory chosen 0x401fe010 0x401fe018")
        asleep("choice")
    if not ready and way in RELATIVE:
        # First Ctrl+] activates the left. The second request is the test.
        for size in (0, int(way == "other")):
            plan.stop("grid", "$rdi == 4 && $rsi == 1 && "+action+str(size), "input")
        asleep("choice")
        if case == "control-repeat":
            plan.stop("grid", "$rdi == 4 && $rsi == 1 && "+action+"0", "input")
            asleep("again")
    if case == "held":
        plan.stop("grid", "$rdi == 3 && *(long long*)0x401fe000 == 20 && "
                  "*(unsigned int*)0x401fe018 == 56", "input")
        asleep("release")
    plan.stop("grid-view", "$rdi == 2 && *(long long*)0x401fe000 == 71", "reader2")
    plan.commands.append("shell touch rebind")
    return plan


def continued(folder, g, trace, order, lines, show):
    """Hold the physical modifier across the first confirmed selection."""
    twice = order in ("twice", "right-twice")
    modifier = "ctrl_r" if order == "right-twice" else "ctrl"
    observed = twice or order in ("observed", "repeat")
    later = order in ("ready", "repeat")
    if twice:
        order = "repeat"  # same two pickup probes, release before rebind
    plan = schedule(folder, "control-"+order if observed else "detached", "cycle", False, False)
    (trace/"debug").symlink_to(folder/"debug")
    try:
        with plan.run(trace) as finish:
            g.key("ctrl", "t")
            wait(trace/"delayed")
            if not observed:
                finish()
                print("Detached before either focus gesture")
            g.verify_pair("waiting", None, *lines, waiting=1)
            g.edge(True, modifier)
            g.key("bracket_right")
            left = g.verify_pair("left", 0, *lines, waiting=1)
            if order == "fresh":
                g.edge(False, modifier)
                g.edge(True, modifier)
            if order not in ("once", "ready"):
                g.key("bracket_right")
            if observed:
                # Each reply is a collected toggle while the old view
                # is still asleep. Neither may give that peer focus.
                for tag in (("choice", "again") if order == "repeat" else ("choice",)):
                    if tag == "again":
                        g.key("bracket_right")
                    marker = trace/(tag+".state")
                    wait(marker)
                    assert struct.unpack("<Q", marker.read_bytes()) == (6,)
                    if twice:
                        assert not (trace/"rebind").exists()
                        assert g.verify_pair("left-"+tag, 0, *lines, waiting=1) == left
                    print("Collected during replacement", modifier, tag)
            if not later:
                g.edge(False, modifier)
            if not observed:
                # With the observer gone, also sample the waiting pair
                # after the device has had a chance to process the tap.
                time.sleep(.25)
            g.verify_pair("after-request", 0, *lines, waiting=1)
    finally:
        (trace/"debug").unlink()
    if observed:
        assert (trace/"rebind").is_file()
    before = show("resumed", 0)
    if later:
        g.key("bracket_right")
        g.edge(False, modifier)
        before = show("selected", 1)
    edits(g, lines, show, before, later)


def exercise(folder, g, case):
    way, _, when = case.partition("-")
    ready = when == "ready"
    close = case in ("close-only", "held") or when == "close"
    trace = Path(tempfile.mkdtemp(prefix=f"selection-{case}-", dir=BUILD))
    lines = drafts(g)
    aim = title_point(RIGHT, 2)

    def show(step, focus):
        return scene(g, step, lines, (LEFT, RIGHT), focus, cursor=aim)

    def click():
        button(g, True)
        button(g, False)

    def choose():
        nonlocal aim
        if way in ("switch", "detached"):
            g.key("alt", "tab")
        elif way == "cycle":
            g.key("ctrl", "bracket_right")
        elif way == "held":
            g.edge(False, "alt")
        elif way != "close":
            if way in ("menu", "other"):
                g.key("ctrl", "spc")
                g.verify_pixels("menu", terminal_grid(lines[0], True, area=LEFT, title=MENU))
            if way == "other":
                for _ in range(3):
                    g.key("tab")
                g.key("ret")
            else:
                aim = POINTS[way]
                move_pointer(g, *aim)
                g.verify_pixels("aim-choice", pointer_tip(*aim))
                click()

    move_pointer(g, *aim)
    show("aim", 1)
    if way == "control":
        continued(folder, g, trace, when, lines, show)
        return
    plan = schedule(folder, case, way, close, ready)
    (trace/"debug").symlink_to(folder/"debug")
    try:
        with plan.run(trace) as finish:
            g.key("ctrl", "t")
            wait(trace/"delayed")
            if case == "detached":
                finish()
                print("Detached before left selection")
            g.verify_pair("waiting", None, *lines, waiting=1)
            g.key("ctrl", "bracket_right")
            g.verify_pair("left", 0, *lines, waiting=1)
            g.type("a")
            lines[0][-1] += "a"
            g.verify_pair("live", 0, *lines, waiting=1)
            if case == "held":
                g.edge(True, "alt")
                g.key("tab")
                # These two devices have independent queues. Prove that
                # Alt+Tab has highlighted the replacement before clicking.
                rows = task_rows(1, False, False, True)
                g.verify_pixels("held-choice", [(((1046+y)*1920+966)*3, row)
                                               for y, row in enumerate(rows)], timeout=1.5, interval=.01)
            if close:
                click()
                wait(trace/"ack")
            if not ready:
                choose()
            if case == "detached":
                time.sleep(.25)
                g.verify_pair("after-request", 0, *lines, waiting=1)
    finally:
        (trace/"debug").unlink()

    def values(name, fmt="<Q"):
        return struct.unpack(fmt, (trace/name).read_bytes())

    if case != "detached":
        assert (trace/"rebind").exists()
    if close:
        assert values("close") == (2,) and values("refusal", "<QQ") == (1, 2)
        assert values("ack.state") == (6,)
    if case == "held":
        assert values("release.state") == (6,)
    if not ready and way in NAMED+RELATIVE:
        assert values("choice.state") == (6,)
        if way in NAMED:
            assert values("chosen") == (2,)
        print("Collected", way, "during right replacement, prior refused close", close)
    before = show("resumed", 0)
    if ready:
        choose()
        before = show("selected", 1)
    edits(g, lines, show, before, ready)


def edits(g, lines, show, before, ready):
    # A later edit or a deliberate switch must not hide a missed key.
    # On failure also prove what remained visible and exercise recovery.
    target = int(ready)
    missed = []
    for letter in "xb":
        g.type(letter)
        lines[target][-1] += letter
        try:
            before = show("fresh-"+letter, target)
        except AssertionError:
            lines[target][-1] = lines[target][-1][:-1]
            assert show("unchanged-"+letter, target) == before
            missed.append(letter)
            print("Missing edit", letter)
    if not ready:
        g.key("alt", "tab")
        show("right", 1)
    g.type("r")
    lines[1][-1] += "r"
    show("right-edited", 1)
    g.key("alt", "tab")
    show("back", 0)
    g.type("y")
    lines[0][-1] += "y"
    show("final", 0)
    print("Final drafts", lines[0][-1], lines[1][-1])
    assert not missed, missed


def main(cases):
    if not __debug__:
        raise SystemExit("Run with assertions enabled")
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory() as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp).resolve()
        extract_kit(kit, folder)
        report_kit(folder)
        before = list(media(folder))
        for case in cases:
            assert case in CASES
            try:
                with machine(folder, "selection-"+case, profile(A), debug=True) as (g, _):
                    exercise(folder, g, case)
            finally:
                after = list(media(folder))
                print("Boot and volume", before, after)
                assert before == after
            print("PASS selection", case)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cases", nargs="*")
    main(parser.parse_args().cases or CASES)
