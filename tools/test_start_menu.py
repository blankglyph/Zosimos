"""Use the normal floating desktop to request shutdown with an editor open."""
from pathlib import Path
import tempfile
import zipfile

from desktop_pixels import label, start_button
from desk import Desk, KEPT, SAVED
from mvp import ARCHIVE
from mvp_vm import FUNCTIONAL, select_profile
from test_copies import without_data
from test_cursor import overlay
from test_grid import BANNER, PROMPT, editor_rows, empty_desktop
from test_hardware_move import A, profile
from test_offline import machine
from test_mvp import extract_kit, report_kit
from test_system import button, guest, point_at
from volume import Volume


def press(g, name, x, y):
    point_at(g, name, x, y)
    button(g, True)
    button(g, False)


def menu_text(g, name, notice=None):
    # Move the pointer away before inspecting both the icon and lettering.
    point_at(g, name+"-away", 400, 984)
    pixels = start_button(bytearray(1920*1080*3), opened=True)
    checks = [(y*1920*3, pixels[y*1920*3:(y*1920+52)*3]) for y in range(1040, 1080)]
    paper, light = (35, 52, 73), (235, 243, 251)
    if notice:
        rows = label(notice[0], paper, (255, 190, 82)) + label(notice[1], paper, light)
        x, y, width = 17, 980, 338
    else:
        rows = label("Shut down", paper, light)
        x, y, width = 56, 998, 208
    checks.append((((980 if notice else 988)*1920+4)*3, bytes((104,221,207))*width))
    checks.extend(((row*1920+x)*3, rgb) for row,rgb in enumerate(rows,y) if row >= 982)
    g.verify_pixels(name, checks, timeout=5)


def open_menu(g, step):
    press(g, step+"-button", 20, 1060)
    menu_text(g, step)


def power(g, vm):
    open_menu(g, "start")
    press(g, "shutdown", 96, 1024)
    assert vm.wait(timeout=15) == 0


def check_power(events):
    power_events = [(e["event"], e.get("data", {}).get("reason")) for e in events
                    if e["event"] in ("SHUTDOWN", "RESET")]
    assert power_events == [("SHUTDOWN", "guest-shutdown")], power_events


def exercise(folder):
    events = []
    with guest(folder, "start-menu", A, events) as (g, vm):
        initial = g.verify("boot")
        press(g, "corner", 0, 1079)
        menu_text(g, "escape")
        g.key("esc")
        g.verify_pixels("closed", [(0, overlay(initial, 400, 984))], timeout=5)
        open_menu(g, "outside")
        # The outside press is over the terminal close button.
        press(g, "dismiss", 1258, 392)
        g.verify_pixels("still-open", [(0, overlay(initial, 1258, 392))], timeout=5)
        point_at(g, "clear", 400, 984)
        g.submit("write", "write @projects/note base", "saved revision 1 (durable)")
        g.clear("clean")
        g.edit("editor", "edit @projects/note", "base")
        g.type("my ")
        left = g.lines
        left[-6:] = editor_rows("my base", column=3)
        g.verify("dirty")
        g.key("ctrl", "ret")
        right = [BANNER, PROMPT]
        g.verify_pair("pair", 1, left, right)
        g.type("echo ready")
        right[-1] += "echo ready"
        g.verify_pair("two-drafts", 1, left, right)
        open_menu(g, "before-refusal")
        press(g, "busy", 96, 1024)
        menu_text(g, "refused", ("A command is running", "Finish it and try again."))
        g.key("esc")
        g.verify_pair("intact", 1, left, right)
        g.key("ret")
        right.extend(["ready", PROMPT])
        g.verify_pair("next-command", 1, left, right)
        g.key("ctrl", "w")
        g.lines = left
        g.verify("returned")
        g.save("saved", "saved revision 2 (durable)")
        power(g, vm)
    check_power(events)
    assert Volume(folder/"volume-0.img").read("projects/note") == b"my base"
    print("PASS menu dismissal, busy refusal, both drafts, continued editing and guest shutdown", flush=True)
    events = []
    with guest(folder, "start-cold", A, events) as (g, vm):
        g.submit("read", "read @projects/note", "my base")
        g.key("ctrl", "w")
        g.verify_pixels("empty", [(0, start_button(empty_desktop()))], timeout=5)
        power(g, vm)
    check_power(events)
    print("PASS durable cold read and shutdown with no windows", flush=True)


def missing_disk(folder):
    args = profile(A)
    without_data(args)
    stages = []
    with machine(folder, "menu-temporary", args, stages=stages) as (g, vm):
        d = Desk(g)
        d.put("write @temporary/one scratch", SAVED.format(1))
        open_menu(g, "temporary")
        press(g, "request", 96, 1024)
        menu_text(g, "retained", ("Temporary files at risk", "Run shutdown in a shell."))
        g.key("esc")
        d.put("read @temporary/one", "scratch")
        d.asks("shutdown")
        d.says(["esc"], KEPT)
        d.put("remove @temporary/one")
        open_menu(g, "empty-temporary")
        press(g, "finish", 96, 1024)
        assert vm.wait(timeout=15) == 0 and stages[-1] == 0xd3
    print("PASS missing disk, temporary file retained, separate confirmation and empty retry", flush=True)


if __name__ == "__main__":
    assert __debug__
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory() as tmp, zipfile.ZipFile(ARCHIVE) as kit:
        folder = Path(tmp).resolve()
        extract_kit(kit, folder)
        report_kit(folder)
        exercise(folder)
        missing_disk(folder)
