"""Installed Odin commands competing with editing and supervised replacement."""
from pathlib import Path
import time

from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_application import CHECKING, INSTALLED
from test_boot import memory, symbols
from test_compute import SAVED, STOPPED
from test_grid import BANNER, PROMPT, editor_rows, terminal_grid
from test_layout import ADDRESS
from test_hardware_move import A, profile
from test_memory_baseline import segments
from test_offline import (coordinator, debug, grant_check, lose_coordinator, machine,
                          wait_coordinator)
from test_recovery import Schedule
from test_registration_versions import visit
from test_window_app import workspace
from test_window_owners import capture, settled, stable, word
from volume import Volume

REFUSED = "No backing. Index intact."
RETRIED = "Returned and retried."
FAULT = "Command faulted. Check for changes."
READY = "Ready to stop."
COMPACT = "Last page fit. Stable retry passed."


def collected(g, folder, k, step, baseline):
    """One settled sample must explain every payer and all remaining owners."""
    state = capture(g, folder, k, step, ready=lambda d: settled(d) and not d["private"]
                    and stable(d) == stable(baseline))
    assert state["free"] == baseline["free"] and state["held"] == baseline["held"]


def replace_at_pressure(g, folder, k):
    def read(addr, size):
        return memory(g, folder, addr, size)

    grants = grant_check(g, read, k)
    target, first = coordinator(read, k)
    plan = Schedule({"kernel": k})
    lose_coordinator(plan, target)
    debug(folder, plan.commands)
    # The idle PC may be halted. Deliver an ordinary key without text.
    g.key("shift")
    wait_coordinator(g, read, k, first)
    assert grant_check(g, read, k) == grants
    print("Replaced coordinator", first, "->", coordinator(read, k)[1])


def pressure(pkg, launch):
    with workspace({"index": pkg}) as folder:
        k = symbols(folder, "kernel")
        with visit(folder, "recovery-install") as g:
            g.submit("install", "install index", CHECKING, INSTALLED)
            g.clear("clear")
            g.submit("compact", "lineidx compact", COMPACT)
        args = profile(A)
        args[args.index("-m")+1] = "96M"
        with machine(folder, "memory-recovery", args, debug=True) as (g, vm):
            g.edit("open", "edit @projects/tide", "Low tide")
            g.type("a ")
            left, right = g.lines, [BANNER, PROMPT]
            left[-6:] = editor_rows("a Low tide", column=2)
            g.verify("draft")
            g.key("ctrl", "ret")
            g.verify_pair("both", 1, left, right)
            before = capture(g, folder, k, "ready", ready=settled)

            def command(step, mode, *lines):
                text = "lineidx "+mode
                g.type(text+"\n")
                right[-1] += text
                right[:] = (right+[REFUSED, *lines, "" if mode=="hold" else PROMPT])[-8:]
                g.verify_pair(step, 1, left, right)

            def collect(step):
                g.type("ps\n")
                right[-1] += "ps"
                right[:] = (right+["ID  State    Program", "1   blocked  files", PROMPT])[-8:]
                g.verify_pair(step+"-collected", 1, left, right)
                collected(g, folder, k, step, before)

            command("holding", "hold")
            full = capture(g, folder, k, "full", ready=settled)
            (worker, charge), = full["private"].items()
            assert full["tasks"][worker][:2] == ("lineidx", 7)
            assert full["available"] == 0 and not charge[-1] and charge[4] > 1172
            assert full["reserves"] == before["reserves"]
            assert launch + sum(charge[1:]) == before["available"]
            replace_at_pressure(g, folder, k)
            current = capture(g, folder, k, "replacement", ready=settled)
            assert stable(current) == stable(full) and current["private"] == full["private"]
            g.key("ctrl", "bracket_right")
            g.verify_pair("focus", 0, left, right)
            g.send_key("b")
            left[-6:] = editor_rows("a bLow tide", column=3)
            g.verify_pair("typing", 0, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("other", 1, left, right)
            g.key("ctrl", "c")
            right[:] = (right[:-1]+[STOPPED, PROMPT])[-8:]
            g.verify_pair("stop", 1, left, right)
            collect("stop")
            print("PASS service replacement at zero spare frames, keyboard and cancellation")

            for iteration in range(2):
                for mode, output in (("leave", []), ("crash", [FAULT]), ("recover", [RETRIED])):
                    step = mode+str(iteration)
                    command(step, mode, *output)
                    collect(step)
                print("PASS return, refusal, retry, hole on exit and fault", iteration)

            g.key("ctrl", "bracket_right")
            g.verify_pair("back", 0, left, right)
            g.key("ctrl", "s")
            left[-6:] = [SAVED, PROMPT]
            g.verify_pair("saved", 0, left, right)
            g.type("shutdown\n")
            assert vm.wait(timeout=15) == 0
        with machine(folder, "memory-recovery-cold", args) as (g, vm):
            g.submit("saved", "read @projects/tide", "a bLow tide")
            g.submit("other", "read @projects/other", "Keep me")
            g.submit("again", "lineidx recover", REFUSED, RETRIED)
            g.type("shutdown\n")
            assert vm.wait(timeout=15) == 0
        disk = Volume(folder/"volume-0.img")
        assert disk.read("projects/tide") == b"a bLow tide"
        assert disk.read("projects/other") == b"Keep me"
        print("PASS cold bytes and installed retry on the small guest")


def check_owners(g, folder, k, owners):
    # Two launches of the same package use the same virtual address. Read
    # their own translations and compare distinct sentinels independently.
    frames = set()
    g.execute("stop")
    try:
        for slot, charge in owners.items():
            task = memory(g, folder, k["kernel::tasks"]+3424*slot, 704)
            table = word(task, 696)
            for index in (4, 0, 0):
                entry = word(memory(g, folder, table, 4096, physical=True), index*8)
                assert entry & 7 == 7
                table = entry & ADDRESS
            assert table not in frames
            frames.add(table)
            data = memory(g, folder, table, 4096, physical=True)
            assert data[0] == (77 if charge[4] == 2 else 99)
            assert not any(data[1:])
    finally:
        g.execute("cont")


def stop_cases(pkg, launch):
    with workspace({"index": pkg}) as folder:
        k = symbols(folder, "kernel")
        with machine(folder, "memory-stop", profile(A), debug=True) as (g, vm):
            def read(addr, size):
                return memory(g, folder, addr, size)

            g.submit("install", "install index", CHECKING, INSTALLED)
            g.clear("clear")
            g.edit("open", "edit @projects/tide", "Low tide")
            g.type("a ")
            left, right = g.lines, [BANNER, PROMPT]
            left[-6:] = editor_rows("a Low tide", column=2)
            g.verify("draft")
            g.key("ctrl", "ret")
            g.verify_pair("both", 1, left, right)

            def start(mode, step, baseline):
                text = "lineidx "+mode
                g.type(text+"\n")
                right[-1] += text
                right[:] = (right+[READY, ""])[-8:]
                g.verify_pair(step+"-ready", 1, left, right)
                d = capture(g, folder, k, step+"-live", ready=settled)
                slot, = set(d["private"])-set(baseline["private"])
                charge = d["private"][slot]
                expected = (1, 1, 16, 8000, 0) if mode == "dense" else (1, 16, 8000, 8000, 0)
                assert charge[1:] == expected and d["tasks"][slot][:2] == ("lineidx", 7)
                assert d["reserves"] == baseline["reserves"]
                assert baseline["available"]-d["available"] == launch+sum(expected)
                return slot, d

            before = capture(g, folder, k, "ready", ready=settled)
            for mode in ("dense", "sparse"):
                start(mode, mode, before)
                begin = time.monotonic()
                g.key("ctrl", "c")
                right[:] = (right[:-1]+[STOPPED, PROMPT])[-8:]
                g.verify_pair(mode+"-stop", 1, left, right)
                print(mode, "stop to checked prompt, host seconds", time.monotonic()-begin)
                g.key("ctrl", "bracket_right")
                g.verify_pair(mode+"-focus", 0, left, right)
                g.type("b")
                left[-6:] = editor_rows("a bLow tide", column=3)
                g.verify_pair(mode+"-typed", 0, left, right)
                g.key("backspace")
                left[-6:] = editor_rows("a Low tide", column=2)
                g.verify_pair(mode+"-undo", 0, left, right)
                collected(g, folder, k, mode+"-collected", before)
                if mode == "dense":
                    g.key("ctrl", "bracket_right")
                    g.verify_pair("next", 1, left, right)
            g.key("ctrl", "s")
            left[-6:] = [SAVED, PROMPT]
            g.verify_pair("saved", 0, left, right)
            print("PASS dense and sparse cancellation beside saved draft")

            def peer(text, step, output):
                g.type(text+"\n")
                left[-1] += text
                left[:] = (left+output)[-8:]
                g.verify_pair(step, 0, left, right)

            # Reap the editor before comparing the two independent jobs.
            peer("ps", "clear", ["No running commands.", PROMPT])
            idle = capture(g, folder, k, "shells", ready=settled)
            peer("lineidx peer", "first", ["Peer active.", ""])
            one = capture(g, folder, k, "one", ready=settled)
            (peer_slot, first), = one["private"].items()
            assert first[1:] == (1, 1, 2, 2, 0)
            assert idle["available"]-one["available"] == launch+sum(first[1:])
            g.key("ctrl", "bracket_right")
            g.verify_pair("other", 1, left, right)
            slot, both = start("sparse", "two", one)
            assert first[0] != both["private"][slot][0]
            check_owners(g, folder, k, both["private"])

            # Lose only the parked coordinator at a real drain boundary
            # while init is waiting in the original terminate call.
            target, old = coordinator(read, k)
            grants = grant_check(g, read, k)
            plan = Schedule({"kernel": k})
            window = k["boot_irq_window"]
            init = k["kernel::tasks"]
            worker = init+3424*slot
            plan.commands += [
                f"thbreak *{window} if *(long long*){init+728} == 10 && *(long long*){worker+728} == 9",
                "continue", f"if $pc != {window}", "quit 2", "end"]
            lose_coordinator(plan, target)
            with plan.run(folder):
                begin = time.monotonic()
                g.key("ctrl", "c")
            right[:] = (right[:-1]+[STOPPED, PROMPT])[-8:]
            g.verify_pair("second-stop", 1, left, right)
            wait_coordinator(g, read, k, old)
            print("Stop through verified replacement, host seconds", time.monotonic()-begin)
            assert grant_check(g, read, k) == grants
            survivor = capture(g, folder, k, "survivor", ready=settled)
            assert survivor["private"] == one["private"] and stable(survivor)==stable(one)
            check_owners(g, folder, k, survivor["private"])
            g.key("ctrl", "bracket_right")
            g.verify_pair("original", 0, left, right)
            g.key("ctrl", "c")
            left[:] = (left[:-1]+[STOPPED, PROMPT])[-8:]
            g.verify_pair("original-stopped", 0, left, right)
            peer("ps", "gone", ["No running commands.", PROMPT])
            collected(g, folder, k, "two-gone", idle)
            print("PASS separate owners, supervised replacement during drain and exact collection")

            for step, text, output in (("status", "ps", ["No running commands.", PROMPT]),
                                       ("launch", "lineidx peer", ["Peer active.", ""])):
                # Prepare the sibling's line, but submit it only after stop.
                g.type(text)
                left[-1] += text
                g.key("ctrl", "bracket_right")
                g.verify_pair(step+"-focus", 1, left, right)
                start("sparse", step, idle)
                begin = time.monotonic()
                g.key("ctrl", "c")
                g.key("ctrl", "bracket_right")
                g.verify_pixels(step+"-left", terminal_grid(left, True, area=(270,368,660,344)), bottoms=(270,))
                submit = time.monotonic()
                g.key("ret")
                left[:] = (left+output)[-8:]
                right[:] = (right[:-1]+[STOPPED, PROMPT])[-8:]
                g.verify_pair(step+"-answered", 0, left, right)
                print(step, "submit to both frames, since stop", time.monotonic()-submit, time.monotonic()-begin)
                if step=="launch":
                    g.key("ctrl", "c")
                    left[:] = (left[:-1]+[STOPPED, PROMPT])[-8:]
                    g.verify_pair("last-stop", 0, left, right)
                peer("ps", step+"-empty", ["No running commands.", PROMPT])
                collected(g, folder, k, step+"-settled", idle)
            g.type("shutdown\n")
            assert vm.wait(timeout=15) == 0
        with visit(folder, "memory-stop-cold") as g:
            g.submit("saved", "read @projects/tide", "a Low tide")
            g.submit("other", "read @projects/other", "Keep me")
        print("PASS status, unrelated launch, exit collection and both cold files")


def exercise():
    select_profile(FUNCTIONAL)
    pkg = (Path(BUILD)/"recovery.pkg").read_bytes()
    launch = 22+sum((size+4095)//4096 for _, _, size in segments(pkg))
    assert launch > 30  # Ordinary frames. test-memory-growth covers the ticket.
    pressure(pkg, launch)
    stop_cases(pkg, launch)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    exercise()
