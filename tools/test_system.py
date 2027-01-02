"""Exercise the normal paired kit across two terminals, a reboot and two cold moves."""
from contextlib import contextmanager
from hashlib import sha256
import argparse
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import zipfile

import regression_frames as frames
from regression_timeline import phase as report_phase
from bundle import BUILD
from decisions import load, lookup
from desk import CHECKING, Desk
from desktop_pixels import FOCUSED_TITLE, INACTIVE_TITLE, bar, blend, task_rows
from mvp import ARCHIVE
from mvp_vm import boot_channel
from test import recorded_drive
from test_mvp import extract_kit, report_kit
from test_hardware_move import A, B, profile, verify_machine
from test_display import configure_q35, monitor, terminal_grid
from test_cursor import native_pixels, reopen_cursor
from test_grid import (Grid, BANNER, PROMPT, check_save_as, editor_caret, editor_rows, move_pointer, picker_rows,
                       pointer_tip, slow_data_disk)
from volume import Volume, append, create


def check_window_relief(frame, area, active):
    # Measure the light direction independently of the reference painter.
    x, y, w, h = area
    def light(col, row):
        at = (1920*(y+row)+x+col)*3
        return sum(frame[at:at+3])
    # Follow both flat side rails from the title to the bottom corners.
    # A split colour or different frame thickness fails on either owner.
    margin = 8
    paper = bytes(FOCUSED_TITLE if active else INACTIVE_TITLE)
    for row in range(3, h-3):
        for col in (3, w-5):
            at = (1920*(y+row)+x+col)*3
            assert frame[at:at+6] == paper*2, (area, col, row)
    for row in (h-5, h-4):
        at = (1920*(y+row)+x+3)*3
        assert frame[at:at+3*(w-6)] == paper*(w-6)
    mid = h//2
    assert light(1, mid) > light(w-2, mid) + 100
    assert light(w-margin, mid) > light(margin-1, mid) + 100
    assert light(w//2, h-margin) > light(w//2, 39) + 100


def check_terminal_focus(frame, active):
    # The same frame that passed both caret and draft checks must have
    # clear space around the title buttons and beside both task names.
    for i, x in enumerate((270, 990)):
        paper = bytes(FOCUSED_TITLE if i == active else INACTIVE_TITLE)
        check_window_relief(frame, (x, 368, 660, 344), i == active)
        for row in (3, 4, 35, 36):
            start = (1920*(368+row)+x+550)*3
            assert frame[start:start+102*3] == paper*102, (i, row)
        edge = blend(paper, (4,13,25), 210)
        for row, color in ((37, edge), (38, edge), (39, edge), (40, (14, 21, 32))):
            start = (1920*(368+row)+x+8)*3
            assert frame[start:start+644*3] == bytes(color)*644, (i, row)
        # Four clear pixels between square faces and ten to the right edge.
        for col in (567, 601, 635):
            def sample(row):
                start = (1920*(368+row)+x+col-12)*3
                return frame[start:start+72]
            # Measure the square independently of the reference painter.
            for row in range(5, 35):
                start = (1920*(368+row)+x+col-16)*3
                assert frame[start:start+3] == frame[start+93:start+96] == paper
                assert frame[start+3:start+6] != paper and frame[start+90:start+93] != paper
            assert sample(5) == sample(7) > sample(12) > sample(32) == sample(34)
            assert sample(12) == bytes((64,88,111))*24
        # Check both bevels and the exact label in the same frame as
        # the two drafts. Only the receiving window should look pressed.
        for y, row in enumerate(task_rows(i, i == active, False, False), 1046):
            start = (1920*y+590+376*i)*3
            assert frame[start:start+len(row)] == row, (i, y)
    for y in range(40):
        start = (1040+y)*1920*3
        at = y*1920*3
        assert frame[start:start+3*590] == bar()[at:at+3*590], y
    check_relief(frame, active, (590,966))


def check_relief(frame, active, xs):
    # Independent of the reference palette, check lighting in both axes.
    def light(x, y):
        at = (y*1920+x)*3
        return sum(frame[at:at+3])

    for i,x in enumerate(xs):
        # Every clear pixel on the top face has the same colour.
        at = (1050*1920+x+200)*3
        solid = frame[at:at+3]*90
        for y in range(1049,1071):
            at = (y*1920+x+200)*3
            assert frame[at:at+len(solid)] == solid, (i, y)
        for upper,lower in ((light(x+180,1046), light(x+180,1073)),
                            (light(x,1060), light(x+363,1060))):
            contrast = lower-upper if i == active else upper-lower
            assert contrast > 100, (i, active)


def edit_with_blocked_sibling(g):
    g.submit("install", "install @downloads/greet.pkg", "Checking package... Ctrl+C to stop.",
             "Installed. Use apps to check the build.")
    g.submit("cd", "cd @projects")
    g.submit("original", "write note.txt base", "saved revision 1 (durable)")
    # Leave space for the optional Save As progress frame.
    g.clear("before-copy")
    g.edit("edit", "edit note.txt", "base")
    g.type("my ")
    left, right = g.lines, [BANNER, PROMPT]
    left[-6:] = editor_rows("my base", column=3)
    g.verify("dirty")
    g.key("ctrl", "ret")
    g.verify_pair("open", 1, left, right)
    g.type("greet --wait\n")
    right[-1] += "greet --wait"
    right.extend(["Waiting. Press Ctrl+C to stop.", ""])
    check_terminal_focus(g.verify_pair("blocked", 1, left, right), 1)
    point_at(g, "busy-hover", 1100, 505, text=True)
    g.key("ctrl", "bracket_right")
    # Keyboard focus and the editor caret move independently of hover.
    active = terminal_grid(left, True, caret=editor_caret(left), area=(270, 368, 660, 344))
    g.verify_pixels("busy-switch", active + pointer_tip(1100, 505, text=True))
    point_at(g, "clear-sibling", 300, 270)
    check_terminal_focus(g.verify_pair("return", 0, left, right), 0)
    observed = {}
    for attempt in ("cancel", "collision", "save"):
        report_phase(attempt+" while sibling blocked")
        g.key("ctrl", "k")
        left[-6:] = picker_rows("note-copy.txt")
        g.verify_pair("picker-"+attempt, 0, left, right)
        if attempt == "cancel":
            g.burst("\x1bwrong\n")
            left[-2:] = editor_rows("my base", column=3, status="Save As cancelled. Draft kept.")
        elif attempt == "collision":
            g.type("note.txt\n")
            left[-2:] = editor_rows("my base", column=3, status="Name taken. Ctrl+K for another.")
        else:
            g.type("copy.txt\n")
            g.quit_copy("copy.txt", left, "copy.txt", "my base", 3, pane=0)
            left[-2:] = ["Save As > copy.txt", "saved revision 1 (durable)", PROMPT]
        frame = g.verify_pair(attempt, 0, left, right)
        check_terminal_focus(frame, 0)
        observed[attempt] = sha256(frame).digest()
        print("PASS", attempt, "while sibling blocked", flush=True)
    g.key("ctrl", "bracket_right")
    check_terminal_focus(g.verify_pair("resume", 1, left, right), 1)
    g.key("ctrl", "c")
    right[-1:] = ["Command stopped. Check for changes.", PROMPT]
    g.verify_pair("stop", 1, left, right)
    g.type("reboot\n")
    g.lines = [BANNER, PROMPT]
    g.verify("boot", timeout=25)
    # The saved evidence must still match both panes after the guest restarts.
    for step, expected in observed.items():
        picture = frames.pixels(BUILD/f"display-{g.name}-{step}.ppm")
        assert sha256(picture.split(b"\n", 3)[3]).digest() == expected, step


@contextmanager
def guest(folder, name, machine, events=None, *, data="volume-0.img", slow=False):
    report_phase(name)
    stages = []
    with monitor(events=events) as (qmp, execute), boot_channel(observe=stages.append) as channel, \
            (BUILD/f"system-{name}.log").open("wb") as log:
        args = [arg.replace("file=volume-0.img", f"file={data}") for arg in profile(machine)]
        if slow:
            args = slow_data_disk(args)
        cmd = [os.environ["QEMU"], *recorded_drive(args, folder/"boot.img"), *qmp, *channel]
        with subprocess.Popen(cmd, cwd=folder, stdout=log, stderr=subprocess.STDOUT) as vm:
            try:
                g = Grid(execute, f"system-{name}", stages=stages)
                verify_machine(execute, machine)
                yield g, vm
            finally:
                if vm.poll() is None:
                    vm.kill()


def unrelated_disk(folder, original):
    # Substitute a valid volume of the same size with the same document path.
    # The real data image is never attached during this boot.
    other = folder/"unrelated"
    other.mkdir()
    (other/"boot.img").hardlink_to(folder/"boot.img")
    disk = other/"volume-0.img"
    identity = create(disk, blocks=original.blocks)
    assert identity != original.identity
    append(Volume(disk), "projects/note.txt", b"unrelated")
    before = disk.read_bytes()
    with guest(other, "unrelated", A) as (g, vm):
        g.submit("refuse", "write @projects/note.txt risky", "provider unavailable",
                 "Check available volumes with storage.")
        g.submit("temporary", "write @temporary/note safe", "saved revision 1 (volatile)")
        g.submit("read", "read @temporary/note", "safe")
        # This is the recorded drive with another volume on it. A storage service opened it before
        # refusing it, so nobody may leave it out of the check, not even with a yes.
        desk = Desk(g)
        for word in ("shutdown", "reboot"):
            desk.put(word, CHECKING, "Storage unavailable. Check and retry.")
        desk.put("read @temporary/note", "safe")
        assert vm.poll() is None
    assert disk.read_bytes() == before
    print("PASS unrelated volume unchanged, temporary work available", flush=True)


def verify_input_ports(execute):
    # Check what QEMU actually attached. A kit silently dropping its spares
    # could still pass all the primary keyboard checks below.
    root, = execute("query-pci")
    devices = root["devices"]
    inputs = sorted(d["class_info"]["class"] for d in devices
                    if d["id"]["vendor"] == 0x1af4 and d["id"]["device"] == 0x1052)
    assert inputs == [0x0900, 0x0980], inputs
    for purpose, number, kind in (("keys", 71, 0x0900), ("pointing", 70, 0x0980)):
        port, = [d for d in devices if d.get("qdev_id") == purpose]
        child, = port["pci_bridge"]["devices"]
        assert (child["id"]["vendor"], child["id"]["device"], child["class_info"]["class"]) == (0x1af4, 0x1052, kind)
        for field in ("port", "slot"):
            assert execute("qom-get", path=f"/machine/peripheral/{purpose}", property=field) == number


def refuse_ambiguous_keyboard(folder):
    # Reuse the same kit and saved data. A second unmarked keyboard, a
    # contradictory role and a lone spare must all stop before admission.
    disk = folder/"volume-0.img"
    before = sha256(disk.read_bytes()).digest()
    for name in ("duplicate", "contradictory", "spare-only"):
        report_phase(f"keyboard-{name}")
        args = profile(A)
        if name == "duplicate":
            args += ["-device", "virtio-keyboard-pci,disable-legacy=on,addr=18.0"]
        elif name == "contradictory":
            args = [arg.replace("port=71,", "port=72,") for arg in args]
        else:
            primary = args.index("virtio-keyboard-pci,disable-legacy=on,addr=09.0")
            assert args[primary-1] == "-device"
            del args[primary-1:primary+1]
        stages, notices = [], []
        ready = threading.Event()

        def notice(message=None):
            if message:
                notices.append(message)
                ready.set()

        with boot_channel(notify=notice, observe=stages.append) as channel, \
                (BUILD/f"system-keys-{name}.log").open("wb") as log:
            cmd = [os.environ["QEMU"], *recorded_drive(args, folder/"boot.img"), *channel]
            with subprocess.Popen(cmd, cwd=folder, stdout=log, stderr=subprocess.STDOUT) as vm:
                try:
                    assert ready.wait(20), (name, stages, vm.poll())
                    assert stages == [0xb0, 0xb3, 0xb6, 0xb9], (name, stages)
                    assert len(notices) == 1 and "Keyboard setup failed" in notices[0], notices
                finally:
                    if vm.poll() is None:
                        vm.terminate()
        assert sha256(disk.read_bytes()).digest() == before
    print("PASS standby ports and keyboard admission", flush=True)


def point_at(g, step, x, y, *, console=False, text=False):
    move_pointer(g, x, y, console=console)
    return g.verify_pixels(step, pointer_tip(x, y, text=text, floating=True))


def button(g, down, name="left"):
    g.execute("input-send-event", events=[dict(type="btn", data=dict(button=name, down=down))])


def scroll_track(g, left, history, earlier):
    right = history[-8:]
    oldest = history[:6]+[earlier[-2], right[-1]]
    # Verify the actual thumb and a single step, then break and restart
    # a click pair at the boundary between the arrow and the track.
    def thumb(step, y):
        g.verify_pixels(step, [((1920*y+1624)*3, bytes((111, 149, 176))*5)])

    thumb("track-bottom", 639)
    point_at(g, "track-top-arrow", 1626, 476)
    button(g, True)
    button(g, False)
    g.verify_pair("track-one", 1, left, earlier)
    # One pixel into another control, with the button up, ends the
    # pair. The next click still steps once. Only its repeat jumps.
    point_at(g, "track-departed", 1626, 492)
    point_at(g, "track-back", 1626, 476)
    button(g, True)
    button(g, False)
    g.verify_pair("track-two", 1, left, history[-10:-4]+earlier[-2:])
    button(g, True)
    button(g, False)
    g.verify_pair("track-oldest", 1, left, oldest)
    thumb("track-top", 504)
    g.key("shift", "pgdn")
    g.verify_pair("track-reset", 1, left, right)
    # Same press and release pixel. Crossing the four-pixel tolerance
    # by just one pixel must survive the return and the intervening keys.
    for distance, expected in ((5, right), (4, earlier)):
        step = f"track-{distance}"
        g.edge(True, "shift")
        button(g, True)
        point_at(g, step+"-inside", 1628, 476)
        point_at(g, step+"-turn", 1626+distance, 476)
        g.key("t")
        g.verify_pair(step+"-held", 1, left, right[:-1]+[right[-1]+"T"])
        g.edge(False, "shift")
        g.key("y")
        g.verify_pair(step+"-unshifted", 1, left, right[:-1]+[right[-1]+"Ty"])
        point_at(g, step+"-return", 1626, 476)
        button(g, False)
        g.key("backspace")
        g.key("backspace")
        g.verify_pair(step+"-released", 1, left, expected)
    g.key("shift", "pgdn")
    g.verify_pair("track-live", 1, left, right)
    point_at(g, "track-grip", 1626, 640)
    button(g, True)
    point_at(g, "cross-held", 300, 495)
    g.verify_pair("drag-other-window", 1, left, oldest)
    button(g, True, "right")
    button(g, False, "right")
    point_at(g, "back-held", 1626, 640)
    g.verify_pair("drag-return", 1, left, right)
    point_at(g, "escape-over-left", 300, 495)
    g.verify_pair("before-escape", 1, left, oldest)
    g.key("esc")
    point_at(g, "cancelled-return", 1626, 640)
    button(g, False)
    g.verify_pair("no-drop", 1, left, oldest)
    g.key("shift", "pgdn")
    g.verify_pair("after-cancel", 1, left, right)
    # A new letter redraws the prompt but leaves the same history,
    # scrollbar range and target in place. Keep the held drag alive.
    button(g, True)
    point_at(g, "drag-start", 1626, 634)
    g.type("x")
    draft = right[:-1]+[right[-1]+"x"]
    g.verify_pair("drag-typing", 1, left, draft)
    point_at(g, "drag-end", 1626, 495)
    button(g, False)
    g.verify_pair("drag-past-edit", 1, left, oldest[:-1]+[draft[-1]])
    point_at(g, "released-after-edit", 1626, 640)
    g.verify_pair("drag-ended", 1, left, oldest[:-1]+[draft[-1]])
    g.key("backspace")
    g.key("shift", "pgdn")
    g.verify_pair("after-typing", 1, left, right)
    # A keyboard page takes over from a held drag. Moving one more
    # pixel or releasing the button must not restore the old position.
    button(g, True)
    point_at(g, "drag-before-page", 1626, 604)
    g.verify_pair("drag-one", 1, left, earlier)
    g.key("shift", "pgdn")
    g.verify_pair("page-during-drag", 1, left, right)
    point_at(g, "old-grip", 1626, 603)
    button(g, False)
    g.key("y")
    g.verify_pair("after-old-grip", 1, left, right[:-1]+[right[-1]+"y"])
    g.key("backspace")
    point_at(g, "fresh-arrow", 1626, 476)
    button(g, True)
    button(g, False)
    g.verify_pair("new-click", 1, left, earlier)
    g.key("shift", "pgdn")
    g.verify_pair("after-new-click", 1, left, right)


def point_during_save(g, left, history, earlier):
    """Keep a real publication in progress through selection and cancellation."""
    def throttle(rate):
        g.execute("block_set_io_throttle", device="data0", bps=0, bps_rd=0, bps_wr=0,
                  iops=0, iops_rd=0, iops_wr=rate)

    def writes():
        disk, = [b for b in g.execute("query-blockstats") if b["device"] == "data0"]
        return disk["stats"]["wr_operations"]

    right = history[-8:]
    oldest = history[:6]+earlier[-2:]
    start = writes()
    throttle(4)
    g.key("ctrl", "s")
    pending = left[:-6]+editor_rows("a new draft", column=6, status="Saving... You can keep editing.")
    g.verify_pair("publishing", 0, pending, right)
    button(g, True, "wheel-up")
    button(g, False, "wheel-up")
    g.verify_pair("wheel-during-save", 0, pending, earlier)
    point_at(g, "select-during-save", 1626, 476)
    button(g, True)
    button(g, False)
    # The first click only focuses. A second arrow step would expose another row.
    g.verify_pair("activate-during-save", 1, pending, earlier)
    g.key("shift", "pgdn")
    g.verify_pair("live-during-save", 1, pending, right)
    point_at(g, "hold-during-save", 1626, 640)
    button(g, True)
    point_at(g, "outside-during-save", 300, 495)
    g.verify_pair("drag-during-save", 1, pending, oldest)
    g.key("esc")
    point_at(g, "return-during-save", 300, 640)
    button(g, False)
    g.verify_pair("cancelled-during-save", 1, pending, oldest)
    g.key("shift", "pgdn")
    g.verify_pair("escape-during-save", 1, pending, right)
    half = writes()
    throttle(0)
    saved = left[:-6]+editor_rows("a new draft", column=6, status="Saved r2 durable.")
    g.verify_pair("saved", 1, saved, right)
    end = writes()
    assert start < half < end, (start, half, end)
    print(f"Wheel, focus, drag and Escape confirmed after {half-start} of {end-start} writes", flush=True)
    return saved


def scroll_history(g, left):
    g.key("ctrl", "ret")
    history = [BANNER, PROMPT]
    g.verify_pair("second", 1, left, history)
    for label in ("one", "two", "three", "four", "five"):
        g.type(f"echo {label}\n")
        history[-1] += f"echo {label}"
        history += [label, PROMPT]
        g.verify_pair(label, 1, left, history[-8:])
    g.type("echo right")
    history[-1] += "echo right"
    return history


def point_between_drafts(folder):
    with guest(folder, "pointing", A) as (g, vm):
        g.submit("create", "write @projects/point.txt draft", "saved revision 1 (durable)")
        g.clear("clear")
        g.edit("open", "edit @projects/point.txt", "draft")
        g.type("a ")
        left = g.lines
        left[-6:] = editor_rows("a draft", column=2)
        g.verify("draft")
        history = scroll_history(g, left)
        right = history[-8:]
        clean = g.verify_pair("two-drafts", 1, left, right)
        native_pixels(g, clean, lambda x, y: move_pointer(g, x, y))
        # Stay inside content, just outside the glyph rectangle.
        point_at(g, "over-left", 300, 505)
        g.verify_pair("hover", 1, left, right)
        button(g, True)
        g.verify_pair("selected", 0, left, right)
        after = point_at(g, "over-right", 1020, 505)
        for y in range(505, 521):
            start = (1920*y+300)*3
            assert after[start:start+36] == clean[start:start+36], "old arrow was not erased"
        button(g, False)
        button(g, True, "wheel-up")
        button(g, False, "wheel-up")
        marker = "-- earlier output / live below --"
        earlier = history[-9:-3]+[marker, right[-1]]
        g.verify_pair("scroll-inactive", 0, left, earlier)
        g.type("new ")
        left[-6:] = editor_rows("a new draft", column=6)
        g.verify_pair("release-outside", 0, left, earlier)
        button(g, True, "wheel-down")
        button(g, False, "wheel-down")
        g.verify_pair("live-again", 0, left, right)
        left = point_during_save(g, left, history, earlier)
        scroll_track(g, left, history, earlier)
        g.key("shift", "pgup")
        g.verify_pair("keyboard-history", 1, left, history[:6]+[marker, right[-1]])
        g.type("z")
        right[-1] += "z"
        g.verify_pair("visible-draft", 1, left, history[:6]+[marker, right[-1]])
        g.key("shift", "pgdn")
        g.verify_pair("keyboard-live", 1, left, right)
        # Submit directly from the wheel view. Enter must restore live
        # output, run the visible draft once and leave the saved peer alone.
        point_at(g, "submit-target", 1020, 505)
        button(g, True, "wheel-up")
        button(g, False, "wheel-up")
        g.verify_pair("wheel-before-enter", 1, left, earlier[:-1]+[right[-1]])
        g.key("ret")
        right = right[2:]+["rightz", PROMPT]
        g.verify_pair("right-only", 1, left, right)
        # The saved document is clean but its editor is still a live job.
        g.type("shutdown\n")
        right[-1] += "shutdown"
        right = (right+["Checking jobs and flushing storage...", "Busy. Finish other commands first.", PROMPT])[-8:]
        g.verify_pair("editor-running", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("return-clean", 0, left, right)
        g.key("ctrl", "q")
        left[-6:] = ["saved revision 2 (durable)", PROMPT]
        g.verify_pair("quit-clean", 0, left, right)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    with guest(folder, "pointing-cold", A) as (g, vm):
        g.submit("read", "read @projects/point.txt", "a new draft")
        def click(x, y):
            button(g, True)
            button(g, False)
        reopen_cursor(g, lambda x, y: move_pointer(g, x, y), click)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    print("PASS pointer focus, outside release, cursor repair and cold save", flush=True)


def session(folder, name, machine, expected, *, slow=False):
    events = []
    with guest(folder, name, machine, events, slow=slow) as (g, vm):
        verify_input_ports(g.execute)
        # One press must repeat on guest deadlines and stop after release.
        # Verify the next command still works before touching the files.
        g.repeat()
        if name == "start":
            edit_with_blocked_sibling(g)
        g.submit("source", "read @projects/note.txt", "base")
        g.submit("copy", "read @projects/copy.txt", expected)
        g.submit("run", "greet", "Hello from a local application!")
        if name == "changed":
            # Verify writes through the replacement controller on the return boot.
            g.edit("reopen", "edit @projects/copy.txt", expected)
            g.key("end")
            g.type(" updated")
            expected += " updated"
            g.lines[-6:] = editor_rows(expected, column=len(expected))
            g.verify("modified")
            g.save("durable", "saved revision 2 (durable)")
        g.type("shutdown\n")
        status = vm.wait(timeout=15)
        assert status == 0, status
    power = [(e["event"], e.get("data", {}).get("reason")) for e in events
             if e["event"] in ("RESET", "SHUTDOWN")]
    assert power and power[-1] == ("SHUTDOWN", "guest-shutdown"), power
    assert power.count(("RESET", "guest-reset")) == (1 if name == "start" else 0), power
    return expected


def run(*, slow=False):
    # Keep this journey discoverable from the rules behind its assertions.
    entries, areas, _ = load()
    direct, _ = lookup(entries, areas, ["tools/test_system.py"])
    expected = {"025", "027", "044", "065", "071", "126", "160", "HW-16"}
    assert expected <= direct, f"Missing system scenario links: {sorted(expected - direct)}"
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp)
        package = extract_kit(kit, folder)
        boot, disk = folder/"boot.img", folder/"volume-0.img"
        digest = sha256(boot.read_bytes()).hexdigest()
        identity = Volume(disk).identity
        print(f"Boot SHA-256 {digest}, volume {identity}", flush=True)
        report_kit(folder)
        expected = "my base"
        initial = None
        for name, machine in (("start", A), ("changed", B), ("back", A)):
            expected = session(folder, name, machine, expected, slow=slow and name == "start")
            assert sha256(boot.read_bytes()).hexdigest() == digest
            saved = Volume(disk)
            saved.verify()
            assert saved.identity == identity
            assert saved.read("projects/note.txt") == b"base"
            assert saved.read("projects/copy.txt") == expected.encode()
            assert "projects/wrong" not in saved.paths
            app, = saved.read_registrations().values()
            assert app.command == b"greet" and app.digest == sha256(package).digest()
            state = app, saved.paths["projects/note.txt"], saved.paths["projects/copy.txt"]
            if initial is None:
                initial = state
            assert state == initial
            if name == "changed":
                unrelated_disk(folder, saved)
            print(f"PASS {name} application, guest power, file identities and contents", flush=True)
        if not slow:
            refuse_ambiguous_keyboard(folder)
            point_between_drafts(folder)
            from test_input_recovery import (combined_recovery, interrupted_batch, keyboard_replacement,
                                             no_standby, owner_loss, pointer_replacement, pointer_stall,
                                             pending_layout, remap_drag, remap_wheel)
            pointer_stall(folder.resolve())
            pointer_replacement(folder.resolve())
            keyboard_replacement(folder.resolve())
            keyboard_replacement(folder.resolve(), "delay")
            keyboard_replacement(folder.resolve(), "stall")
            keyboard_replacement(folder.resolve(), "short")
            no_standby(folder.resolve())
            interrupted_batch(folder.resolve())
            interrupted_batch(folder.resolve(), host=True)
            combined_recovery(folder.resolve(), True)
            combined_recovery(folder.resolve(), False)
            owner_loss(folder.resolve(), "scene")
            owner_loss(folder.resolve(), "desktop")
            remap_drag(folder)
            remap_wheel(folder.resolve())
            pending_layout(folder.resolve())
            from test_input_reuse import run_reuse
            run_reuse(folder.resolve())
            from test_input_selection import run_selection
            run_selection(folder.resolve())
            assert sha256(boot.read_bytes()).hexdigest() == digest


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run the system test with Python assertions enabled")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--slow-save", action="store_true", help="run both Save As checks at 30 writes/s")
    args = parser.parse_args()
    if args.slow_save:
        configure_q35(serial="none")
        check_save_as(slow=True)
        print("PASS grid Save As at 30 writes/s", flush=True)
    run(slow=args.slow_save)
