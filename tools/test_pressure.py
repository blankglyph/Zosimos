"""Lose spare capacity between repaints on a disposable, normal paired kit."""
from hashlib import sha256
import json
import tempfile
import time
from pathlib import Path

from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_activation import check_keyboard, withdraw
from test_boot import memory, symbols, worker_sample
from test_compute import NOTE, SAVED, check_saved, guest, open_pair, prepare, stored
from test_grid import PROMPT, editor_rows
from test_mvp import report_kit
from test_hardware_move import A, profile
from test_layout import inspect_loan
from test_window_owners import accounting, capture, settled
from test_offline import coordinator, debug, grant_check, machine, wait_coordinator
from test_recovery import Schedule, stop_sibling


def owned(data, role):
    result, = [(n, o) for n, o in data["objects"].items() if o["owner"] == role]
    return result


def verify_read(data, direct, detached):
    scene, obj = owned(data, "retained" if detached else "scene")
    reader, pages = ("display", 333) if direct else ("renderer", 1643)
    cost = pages+(pages+511)//512
    assert obj["pages"] == pages and obj["reading"] and obj["credit"] == cost
    assert obj["writer"] == obj["loan"] == (not detached) and not obj["reserve"]
    [(role, _, write)] = obj["mappings"]
    assert role == reader and not write
    assert data["reserves"][5][2] == (0 if direct else 334)
    if direct:
        assert 20 not in data["reserves"]
    else:
        assert data["reserves"][20][2] == 0
        _, output = owned(data, "renderer")
        assert output["pages"] == 1519 and output["writer"]
        assert not (output["credit"] or output["reserve"] or output["reading"] or output["loan"])
        [(role, _, write)] = output["mappings"]
        assert role == "display" and not write
    return scene, cost


def replace_scene(folder, k, current):
    # Leave the real mappings, outstanding operations and reservations in
    # place for normal task teardown. Only the controller loses its PC.
    scene = k["kernel::tasks"] + 3424*current["reserves"][7][0]
    debug(folder, ["set architecture i386:x86-64", "set confirm off", "set pagination off", "target remote debug",
                   f"if *(long long*){scene+728} != 7 && *(long long*){scene+728} != 2", "quit 54", "end",
                   f"set {{long long}}{scene+648} = 0", f"set {{long long}}{scene+728} = 2"])


def pressure(folder, images, args, variation, high, *, coordinator_only):
    k = images["kernel"]
    short = "96M" in args
    with machine(folder, variation, args, debug=True, wait=not short) as (g, vm):
        if short:
            withdraw(folder, images, 2)
            g.verify("boot")
        def read(addr, size):
            return memory(g, folder, addr, size)

        original = grant_check(g, read, k)
        check_keyboard(g, folder, original[9], 32 if short else 64)
        coord, first = coordinator(read, k)
        assert first == (2 if short else 0)
        left, running, _ = open_pair(g)
        g.key("ctrl", "bracket_right")
        g.verify_pair("draft", 0, left, running)
        before = capture(g, folder, k, "ready", ready=settled)
        assert before["reserves"][5][2] == 334
        if not short:
            assert before["reserves"][20][2] == 1647
        # Fault injection only. At the next asynchronous submission the
        # previous read has retired. Fence off exactly the spare capacity.
        # Leave all real reservations, page tables and free entries intact.
        plan = Schedule(images)
        submit = "$rdi == 0x425506"
        if not short:
            submit += " && *(long long*)0x401fe000 == 0x524e4401"
        plan.stop("grid", submit, "scene")
        if not short:
            plan.commands.append("dump binary memory submitted 0x401fe010 0x401fe208")
        free = f"*(long long*){k['kernel::free_count']}"
        held = f"*(long long*){k['kernel::held_frames']}"
        plan.commands += [f"set $spare = {free} - {held}", "if $spare <= 0", "quit 11", "end",
                          f"set {held} = {free}", 'printf "Spare withheld %ld\\n", $spare']
        # Hold an actual display read across coordinator replacement. The
        # service retains its mapping until it replies after the sleep.
        if not short:
            plan.stop("grid", "$rdi == 0x425503 && $rsi == 1643", "renderer")
            plan.commands.append("dump binary memory received 0x401fe010 0x401fe208")
        plan.stop("display", f"$rdi == 0x425503 && $rsi == {333 if short else 1519}")
        plan.stop("display", "$rdi == 4")
        plan.commands += ['printf "Display reply %ld\\n", $rsi',
                          "if $rsi != 0", "shell touch refused", "quit 12", "end",
                          f"if *(long long*)({coord}+728) != 3", "quit 13", "end",
                          f"set {{long long}}({coord}+648) = 0",
                          f"set {{long long}}({coord}+728) = 2"]
        plan.delay(1.5 if coordinator_only else 2.5)
        with plan.run(folder):
            g.type("a")
            end = time.monotonic()+5
            while not (folder/"delayed").exists():
                assert not (folder/"refused").exists(), "display refused the staging read"
                assert time.monotonic() < end
                time.sleep(.01)
        spare = int((folder/"gdb.log").read_text().split("Spare withheld ")[1].splitlines()[0])
        assert spare == before["available"] > 0
        if not short:
            job = (folder/"submitted").read_bytes()
            assert len(job) == 504 and job == (folder/"received").read_bytes()
            print("Matching scene submission", sha256(job).hexdigest())
        print(spare, "spare frames withheld", flush=True)

        def snapshot(step, ready, inspect=False):
            end = time.monotonic()+4
            while True:
                g.execute("stop")
                try:
                    data = accounting(read, k)
                    if ready(data):
                        print("Pressure", step, json.dumps(data, separators=(",", ":")), flush=True)
                        assert data["free"] == data["held"] == data["accounted"]+spare
                        if inspect:
                            return data, inspect_loan(g, folder, k, original, high, short, data)
                        return data
                finally:
                    g.execute("cont")
                assert time.monotonic() < end, (step, data)
                time.sleep(.01)

        wait_coordinator(g, read, k, first)
        assert grant_check(g, read, k) == original
        live, buffers = snapshot("held", lambda d: True, inspect=True)
        ident, cost = verify_read(live, short, False)
        key = 5 if short else 20
        slot, limit, credit, ticket = before["reserves"][key]
        assert credit == cost
        assert live["reserves"] == {**before["reserves"], key: (slot, limit, 0, ticket)}
        assert ident == owned(before, "scene")[0]
        assert before["objects"][ident]["mappings"] == [("scene", ident+1, 1)]
        assert live["free"] == before["free"] and len(buffers[ident]) == cost
        if not short:
            output, item = owned(before, "renderer")
            assert output == owned(live, "renderer")[0]
            assert item["mappings"] == [("renderer", output+1, 1)]
        print("Held front", ident, "overlap", cost, flush=True)
        turns = worker_sample(g, read, k)
        left[-6:] = editor_rows("my abase", column=4)

        def check_balance(data):
            assert data["free"] == before["free"] and data["reserves"] == before["reserves"]
            assert data["init_free"] == before["init_free"]

        if coordinator_only:
            # No focus gesture is allowed between the delayed edit and this
            # check. A new scene plus a refocus can produce identical pixels.
            g.verify_pair("retained", 0, left, running, timeout=4)
            restored, writers = snapshot("resumed", settled, inspect=True)
            check_balance(restored)
            assert writers == buffers and restored["objects"] == before["objects"]
            grant = restored["objects"][ident]["mappings"][0][1]
            returned = restored["reserves"][key][2] - live["reserves"][key][2]
            assert returned == cost
            print("Restored writer", ident, "grant", grant, "focus retained", flush=True)
            print("Returned credit", returned, "frames to", "display" if short else "renderer", flush=True)
        else:
            replace_scene(folder, k, live)

            def replaced(data):
                return any(o["owner"] == "scene" and not o["pending"] and o["mappings"]
                           for n, o in data["objects"].items() if n != ident) and data["free"] == live["free"]-cost

            lost, overlapping = snapshot("replaced", replaced, inspect=True)
            assert verify_read(lost, short, True) == (ident, cost)
            assert lost["reserves"] == live["reserves"]
            assert lost["objects"][ident]["mappings"] == live["objects"][ident]["mappings"]
            assert all(overlapping[n] == pages for n, pages in buffers.items())
            if not short:
                assert owned(lost, "renderer") == owned(live, "renderer")
            fresh, new = owned(lost, "scene")
            assert fresh != ident and new["slot"] != live["objects"][ident]["slot"]
            assert len(overlapping[fresh]) == cost and new["pages"] == live["objects"][ident]["pages"]
            assert new["mappings"] == [("scene", fresh+1, 1)]
            print("Live old and replacement fronts", ident, fresh, "disjoint, overlap", cost, flush=True)

            g.verify_pair("restored", None, left, running, timeout=6)
            restored = snapshot("retired", settled)
            check_balance(restored)
            assert ident not in restored["objects"] and owned(restored, "scene") == (fresh, new)
            if not short:
                old_output = owned(live, "renderer")[0]
                output, item = owned(restored, "renderer")
                assert old_output not in restored["objects"] and item["pages"] == 1519
                assert item["mappings"] == [("renderer", output+1, 1)]
            print("Returned overlap", restored["free"]-lost["free"], "frames after last read", flush=True)
            g.key("ctrl", "bracket_right")
            g.verify_pair("retained", 0, left, running, timeout=4)

        assert worker_sample(g, read, k) > turns
        g.key("backspace")
        left[-6:] = editor_rows("my base", column=3)
        g.verify_pair("repaint", 0, left, running)
        repaint = snapshot("repaint", settled)
        check_balance(repaint)
        assert repaint["objects"] == restored["objects"]
        right = stop_sibling(g, read, k, left, running)
        g.verify_pair("return", 0, left, right)
        g.key("ctrl", "s")
        left = left[:-6] + [SAVED, PROMPT]
        g.verify_pair("saved", 0, left, right)
        assert grant_check(g, read, k) == original
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0


def exercise(size, *, coordinator_only=False):
    select_profile(FUNCTIONAL)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        folder = Path(tmp).resolve()
        high = size == "512M"
        variation = f"pressure-{size}-{'split' if high else 'flat'}"
        if coordinator_only:
            variation += "-coordinator"
        print("Starting", variation, flush=True)
        before, _, digest = prepare(folder)
        print("Boot SHA-256", digest.hex(), "volume", before["volume"], flush=True)
        report_kit(folder)
        images = {n: symbols(folder, n) for n in ("kernel", "grid", "display", "init", "keyboard", "keyboard32")}
        args = profile(A)
        args[args.index("-m")+1] = size
        if high:
            # Same amount of low RAM as the small guest, then a hole
            # through 4 GiB and 256 MiB of high RAM.
            args[args.index("-machine")+1] += ",max-ram-below-4g=256M"
        pressure(folder, images, args, variation, high, coordinator_only=coordinator_only)
        with guest(folder, variation+"-cold") as g:
            g.submit("saved", f"read @{NOTE}", "my base")
        check_saved(before, stored(folder/"volume-0.img"))
        assert sha256((folder/"boot.img").read_bytes()).digest() == digest
        outcome = "original writer and focus" if coordinator_only else "replacement"
        print("PASS", variation, f"repaint, {outcome}, sibling, escape and cold save under pressure", flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    for size in ("512M", "96M", "256M"):
        exercise(size)
    for size in ("96M", "256M"):
        exercise(size, coordinator_only=True)
