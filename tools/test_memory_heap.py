"""Run the opt-in Odin heap through an installed, output-only command."""
from pathlib import Path
import time

from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_application import CHECKING, INSTALLED
from test_boot import symbols
from test_compute import SAVED, STOPPED
from test_grid import BANNER, PROMPT, editor_rows
from test_memory_baseline import segments
from test_registration_versions import visit
from test_window_app import workspace
from test_window_owners import capture, settled, stable
from volume import Volume

RESULT = ["Memory limit. Free space and retry.", "600000 offsets intact. Retry passed.",
          "Heap checks passed. Released."]
BLOCKS = "Middle returned. Both ends intact."


def exercise():
    select_profile(FUNCTIONAL)
    pkg = (Path(BUILD)/"heap.pkg").read_bytes()
    image = sum((length+4095)//4096 for _, _, length in segments(pkg))
    with workspace({"index": pkg}) as folder:
        k = symbols(folder, "kernel")
        with visit(folder, "heap") as g:
            g.submit("install", "install index", CHECKING, INSTALLED)
            g.clear("clear")
            g.edit("open", "edit @projects/tide", "Low tide")
            g.type("a ")
            left, right = g.lines, [BANNER, PROMPT]
            left[-6:] = editor_rows("a Low tide", column=2)
            g.verify("draft")
            g.key("ctrl", "ret")
            g.verify_pair("peer", 1, left, right)
            before = capture(g, folder, k, "ready", ready=settled)

            def submit(step, command, output, waiting=False):
                g.type(command)
                right[-1] += command
                start = time.monotonic()
                g.key("ret")
                right[:] = (right+output+["" if waiting else PROMPT])[-8:]
                g.verify_pair(step, 1, left, right)
                print(step, "Enter to verified frame, diagnostic seconds", time.monotonic()-start)

            def collect(step):
                submit(step+"-collected", "ps", ["ID  State    Program", "2   blocked  files"])
                capture(g, folder, k, step, ready=lambda d: settled(d) and stable(d) == stable(before))
                print("PASS", step, "initial charges restored")

            def stop(step):
                g.key("ctrl", "c")
                right[:] = (right[:-1]+[STOPPED, PROMPT])[-8:]
                g.verify_pair(step, 1, left, right)
                collect(step)

            submit("index", "lineidx", RESULT)
            collect("index")
            submit("blocks", "lineidx blocks", [BLOCKS], waiting=True)
            snap = capture(g, folder, k, "middle", ready=settled)
            [slot] = [i for i,(name,state,_) in snap["tasks"].items() if name == "lineidx" and state == 7]
            _,book,dirs,leaves,pages,held = snap["private"][slot]
            # Two 1 MiB survivors and one metadata page. A merely recycled
            # middle block would leave 769 pages charged to the application.
            assert pages == 513 and held == 0 and book == 1 and dirs and leaves
            assert before["available"]-snap["available"] == image+22+book+dirs+leaves+pages
            assert before["reserves"] == snap["reserves"]
            print("PASS live OS refund, 513 pages including metadata, tables", dirs, leaves)
            stop("stop")
            submit("leave", "lineidx leave", [BLOCKS])
            collect("leave")
            submit("release", "lineidx release", [BLOCKS])
            collect("release")
            for case in ("plain", "closed", "empty", "live"):
                submit(case, "lineidx "+case, ["Done."])
                collect(case)
            submit("churn", "lineidx churn", ["Heap active."], waiting=True)
            g.key("ctrl", "bracket_right")
            g.verify_pair("editing", 0, left, right)
            g.send_key("b")
            left[-6:] = editor_rows("a bLow tide", column=3)
            g.verify_pair("progress", 0, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("refocused", 1, left, right)
            stop("cancel")
            g.key("ctrl", "bracket_right")
            g.verify_pair("return", 0, left, right)
            g.key("ctrl", "s")
            left[-6:] = [SAVED, PROMPT]
            g.verify_pair("saved", 0, left, right)
        with visit(folder, "heap-cold") as g:
            g.submit("saved", "read @projects/tide", "a bLow tide")
            g.submit("other", "read @projects/other", "Keep me")
            g.submit("again", "lineidx", *RESULT)
        disk = Volume(folder/"volume-0.img")
        assert disk.read("projects/tide") == b"a bLow tide"
        assert disk.read("projects/other") == b"Keep me"
        print("PASS installed SDK allocator, concurrent edit, cancellation and cold bytes")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    exercise()
