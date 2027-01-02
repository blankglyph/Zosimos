"""Exercise the normal installed, output-only command beside a live draft."""
from pathlib import Path
import struct
import time

from test_hardware_move import A, profile
from test_offline import debug, machine
from test_recovery import Schedule

from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_application import CHECKING, INSTALLED
from test_boot import memory, symbols
from test_compute import SAVED, STOPPED
from test_grid import BANNER, PROMPT, editor_rows
from test_layout import ADDRESS, NX
from test_memory_baseline import FULL, segments
from test_registration_versions import visit
from test_window_app import workspace
from test_window_owners import capture, settled, stable, word
from volume import Volume

MIDDLE = "600000 offsets. Middle returned."
RELEASED = "Regrown zeroed. Released."


def inspect_hole(g, folder, k, live):
    slot, = [i for i, (name, state, _) in live["tasks"].items() if name == "lineidx" and state == 7]

    def physical(frame):
        return memory(g, folder, frame & ADDRESS, 4096, physical=True)

    g.execute("stop")
    try:
        task = memory(g, folder, k["kernel::tasks"]+slot*3424, 3424)
        owner = memory(g, folder, k["kernel::growth_owners"]+slot*24, 24)
        book = memory(g, folder, word(owner, 16), 4096)
        account, records, dirs, leaves, pages = struct.unpack_from("<5Q", book, 8)
        assert account == word(owner, 0) != 0 and (records, dirs, leaves, pages) == (1, 1, 2, 660)
        identity, rev, base, size, live_pages = struct.unpack_from("<5Q", book, 48)
        print("Kernel steps, longest step, total preparation and total return ns",
              struct.unpack_from("<4Q", book, 2080))
        assert identity and rev > 1 and size == 64 << 20 and live_pages == pages
        assert base >= 1 << 32 and base % (2 << 20) == 0
        directory = physical(word(task, 696))
        pd = physical(word(directory, (base >> 30)*8))
        mapped = set()
        for i in range(32):
            entry = word(pd, (((base >> 21)+i) & 511)*8)
            if i not in (0, 2):
                assert entry == 0
                continue
            assert entry & (NX | 7) == NX | 7
            for j, (pte,) in enumerate(struct.iter_unpack("<Q", physical(entry))):
                if i*512+j >= 1172:
                    assert not pte
                    continue
                assert pte & (NX | 7) == NX | 7 and pte & ADDRESS not in mapped
                mapped.add(pte & ADDRESS)
                # Independent, byte-counted line lengths in every surviving page.
                data = physical(pte)
                for index, (offset,) in enumerate(struct.iter_unpack("<Q", data), (i*512+j)*512):
                    if index >= FULL:
                        break
                    cycles, rest = divmod(index, 31)
                    assert offset == cycles*sum(range(2,33))+sum(range(2,rest+2))
        assert len(mapped) == pages
        print("PASS 660 data frames, two leaves, one directory and one ledger, middle absent")
    finally:
        g.execute("cont")


def inspect_step(g, folder, k, available):
    # An arbitrary QMP stop can land between spending a held frame and
    # recording its use. Break at the interrupt window between charged
    # steps. The churn loop keeps one ledger from start to stop.
    g.execute("stop")
    try:
        owners = memory(g, folder, k["kernel::growth_owners"], 32*24)
        [book] = [ptr for _, _, ptr in struct.iter_unpack("<3Q", owners) if ptr]
    finally:
        g.execute("cont")
    plan = Schedule({"kernel": k})
    pc = k["boot_irq_window"]
    plan.commands += [
        f"thbreak *{pc} if *(long long*){book+2032} > 0 && *(long long*){book+40} > 1172",
        "continue", f"if $pc != {pc}", "quit 2", "end",
        f"dump binary memory preparing {book} {book+2040}",
    ]
    for name in ("free_count", "held_frames"):
        address = k["kernel::"+name]
        plan.commands.append(f"dump binary memory {name} {address} {address+8}")
    debug(folder, plan.commands)
    record = (folder/"preparing").read_bytes()
    dirs, leaves, pages = struct.unpack_from("<3Q", record, 24)
    credit = word(record, 2032)
    free, held = (word((folder/name).read_bytes(), 0) for name in ("free_count", "held_frames"))
    assert pages > 1172 and credit > 0
    assert 1+dirs+leaves+pages+credit == 16384 and free-held == available-16384
    print("PASS step boundary, directories, leaves, pages and held", dirs, leaves, pages, credit)


def ticketed():
    # A small installed image fits the separately held command launch credit.
    # Consume actual free backing, without changing a kernel counter in QEMU.
    pkg = (Path(BUILD)/"credit.pkg").read_bytes()
    image = sum((length+4095)//4096 for _, _, length in segments(pkg))
    assert image <= 9
    with workspace({"index": pkg}) as folder:
        k = symbols(folder, "kernel")
        with visit(folder, "credit-install") as g:
            g.submit("install", "install index", CHECKING, INSTALLED)
        args = profile(A)
        args[args.index("-m")+1] = "96M"
        with machine(folder, "credit", args) as (g, vm):
            before = capture(g, folder, k, "ticket-ready", ready=settled)
            g.type("lineidx\n")
            g.lines[-1] += "lineidx"
            g.lines += ["Backing refused. Retry passed.", ""]
            g.verify("physical-limit")
            full = capture(g, folder, k, "ticket-full", ready=settled)
            slot, = [i for i, (name, state, _) in full["tasks"].items() if name == "lineidx" and state == 7]
            role, = [role for role, entry in full["reserves"].items() if entry[0] == slot]
            assert full["reserves"][role][2] == before["reserves"][role][2]-22-image
            assert full["available"] == 0 and not full["private"][slot][-1]
            assert sum(full["private"][slot][1:]) == before["available"]
            g.key("ctrl", "c")
            g.lines[-1:] = [STOPPED, PROMPT]
            g.verify("stopped")
            capture(g, folder, k, "ticket-return", ready=lambda d: settled(d) and d["reserves"] == before["reserves"]
                    and d["available"] == before["available"])
            g.type("shutdown\n")
            assert vm.wait(timeout=15) == 0
            print("PASS 96 MiB physical exhaustion, one-page and whole-leaf return, protected launch credit")


def exercise():
    select_profile(FUNCTIONAL)
    pkg = (Path(BUILD)/"growth.pkg").read_bytes()
    image = sum((length+4095)//4096 for _, _, length in segments(pkg))
    with workspace({"index": pkg}) as folder:
        k = symbols(folder, "kernel")
        with machine(folder, "private-growth", profile(A), debug=True) as (g, vm):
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
            # With ordinary capacity available an oversized editor can still
            # launch. Prove that it actually used the left command ticket.
            editor, = [s for s, task in before["tasks"].items() if task[0] == "files"]
            slot, limit, held, _ = before["reserves"][13]
            assert slot == editor and limit == 31 and 0 <= held < limit
            assert before["reserves"][14][1:3] == (31, 31)
            print("PASS protected editor and independent right command", slot, limit, held)

            def command(arg, *lines, waiting=False):
                right[-1] += "lineidx "+arg
                g.type("lineidx "+arg+"\n")
                right[:] = (right+[MIDDLE, *lines, "" if waiting else PROMPT])[-8:]
                g.verify_pair(arg, 1, left, right)

            def collected(step):
                right[-1] += "ps"
                g.type("ps\n")
                right[:] = (right+["ID  State    Program", "2   blocked  files", PROMPT])[-8:]
                g.verify_pair(step+"-collected", 1, left, right)
                capture(g, folder, k, step, ready=lambda d: settled(d) and stable(d) == stable(before))
                print("PASS",step,"restored launch and runtime charges")

            # Repeated large calls keep a user computation outstanding while
            # the other terminal edits. Stop it without a voluntary wait.
            g.type("lineidx churn\n")
            right[-1] += "lineidx churn"
            right.extend(["Growing and returning.", ""])
            g.verify_pair("churn", 1, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("working", 0, left, right)
            start = time.monotonic()
            g.send_key("b")
            left[-6:] = editor_rows("a bLow tide", column=3)
            g.verify_pair("input", 0, left, right)
            print("Input to checked frame during growth, host seconds",time.monotonic()-start)
            g.key("backspace")
            left[-6:] = editor_rows("a Low tide", column=2)
            g.verify_pair("undo", 0, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("refocused", 1, left, right)
            inspect_step(g, folder, k, before["available"]-22-image)
            start = time.monotonic()
            g.key("ctrl", "c")
            right[:] = (right[:-1]+[STOPPED, PROMPT])[-8:]
            g.verify_pair("cancel-work", 1, left, right)
            print("Stop to checked prompt, host seconds",time.monotonic()-start)
            collected("churn")
            command("hole", waiting=True)
            live = capture(g, folder, k, "hole", ready=settled)
            assert before["available"]-live["available"] == 22+image+664
            assert live["reserves"] == before["reserves"]
            inspect_hole(g, folder, k, live)
            g.key("ctrl", "c")
            right[:] = (right[:-1]+[STOPPED, PROMPT])[-8:]
            g.verify_pair("stopped", 1, left, right)
            collected("stop")
            command("crash", "Command faulted. Check for changes.")
            collected("fault")
            command("leave")
            collected("exit")
            # The last record still needs a drain even with no data or tables.
            # The next command releases its last record before exiting.
            command("empty", "Empty reservation retained.")
            collected("empty")
            command("grow", RELEASED)
            collected("release")
            g.key("ctrl", "bracket_right")
            g.verify_pair("return", 0, left, right)
            g.save_and_quit()
            left[-6:] = [SAVED, PROMPT]
            g.verify_pair("saved", 0, left, right)
            g.type("shutdown\n")
            assert vm.wait(timeout=15) == 0
        with visit(folder, "private-growth-cold") as g:
            g.submit("saved", "read @projects/tide", "a Low tide")
            g.submit("other", "read @projects/other", "Keep me")
            g.submit("again", "lineidx grow", MIDDLE, RELEASED)
        assert Volume(folder/"volume-0.img").read("projects/tide") == b"a Low tide"
        print("PASS live draft, cold files and installed regrowth")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    exercise()
    ticketed()
