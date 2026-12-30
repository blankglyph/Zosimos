"""Distinguish fixed storage and streaming from an installed command's runtime allocation."""
from pathlib import Path
import struct
import subprocess
import tempfile

from application import HEADER
from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_application import CHECKING, INSTALLED
from test_boot import memory, symbols
from test_compute import SAVED, STOPPED
from test_grid import BANNER, PROMPT, editor_rows
from test_layout import ADDRESS, NX
from test_registration_versions import visit
from test_window_app import workspace
from test_window_owners import capture, settled, stable, word
from volume import Volume

SMALL, FULL = 8192, 600_000
REFUSAL = ["No heap for 1 or 600000 entries.", "8192 offsets intact. Use stream."]


def reference():
    # Independent byte counts, in file order. No use of the guest's
    # triangular formula or its permutation of stored entries.
    offset = digest = 0
    fixed = bytearray()
    for n in range(FULL):
        if n < SMALL:
            fixed.extend(struct.pack("<Q", offset))
        digest = ((digest ^ offset)*1_099_511_628_211) % (1 << 64)
        offset += len(b"abcdefghijklmnopqrstuvwxyzabcde"[:1+n%31]+b"\n")
    print("Reference", FULL, "lines,", offset, "bytes,", FULL*8, "index bytes")
    return bytes(fixed), f"{digest:016x}"


def package(folder):
    def build(name, *extra):
        path = folder/(name+".pkg")
        result = subprocess.run(["make", "-j1", "local-app", "APP=tools/memory_index",
                                 f"PACKAGE={path}", *extra], stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True)
        print(result.stdout, end="")
        if name == "large":
            assert "Invalid native executable" in result.stdout
        return path, result.returncode

    small, rc = build("small")
    assert rc == 0
    large, rc = build("large", f"APP_DEFINES=-define:INDEX_SLOTS={FULL}")
    assert rc != 0 and not large.exists()
    return small.read_bytes()


def segments(pkg):
    elf = pkg[HEADER.size:]
    start, = struct.unpack_from("<Q", elf, 32)
    size, count = struct.unpack_from("<HH", elf, 54)
    for i in range(count):
        kind, flags, _, va, _, _, length, _ = struct.unpack_from("<II6Q", elf, start+i*size)
        if kind == 1:
            yield flags, va, length


def inspect_table(g, folder, k, live, pkg, expected):
    # A success message or checksum could come from recomputing the
    # answers. Require the whole array in the waiting application's RAM.
    slot, = [i for i, (name, state, _) in live["tasks"].items() if name == "lineidx" and state == 7]
    assert slot not in [r[0] for r in live["reserves"].values()]
    _, base, length = next(s for s in segments(pkg) if s[0] == 6)
    assert base % 4096 == 0 and length >= len(expected)
    g.execute("stop")
    try:
        task = memory(g, folder, k["kernel::tasks"]+slot*3424, 3424)
        assert task[3088:3120].rstrip(b"\0") == b"lineidx" and word(task, 728) == 7
        assert not word(task, 720)  # No reserved command ticket.
        pd = memory(g, folder, word(task, 704), 4096, physical=True)
        assert word(pd, 2*8) == word(pd, 3*8) == 0  # Both private launch leaves absent.
        leaves = memory(g, folder, word(task, 712), 4096, physical=True)
        image = bytearray()
        for va in range(base, base+length, 4096):
            pte = word(leaves, (va-0x40000000)//4096*8)
            assert pte & (NX | 7) == NX | 7
            image.extend(memory(g, folder, pte & ADDRESS, 4096, physical=True))
    finally:
        g.execute("cont")
    assert image[:length].count(expected) == 1
    print("PASS all", SMALL, "fixed offsets in memory after both allocator refusals")


def exercise():
    select_profile(FUNCTIONAL)
    fixed, digest = reference()
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        pkg = package(Path(tmp))
    with workspace({"index": pkg}) as folder:
        k = symbols(folder, "kernel")
        with visit(folder, "line-index") as g:
            g.submit("install", "install index", CHECKING, INSTALLED)
            g.submit("damaged", "lineidx damage", "Damaged index rejected.")
            g.submit("collect", "ps", "No running commands.")
            g.clear("clear")
            g.edit("open", "edit @projects/tide", "Low tide")
            g.type("a ")
            left, right = g.lines, [BANNER, PROMPT]
            left[-6:] = editor_rows("a Low tide", column=2)
            g.verify("draft")
            g.key("ctrl", "ret")
            g.verify_pair("peer", 1, left, right)
            before = capture(g, folder, k, "ready", ready=settled)
            def check_release(step):
                # Task pages retire on exit. The build reference may keep
                # a closed handle until ps refreshes the command record.
                def returned(d):
                    return (settled(d) and d["free"] == before["free"] and
                            d["held"] == before["held"] and d["reserves"] == before["reserves"] and
                            not any(t[0] == "lineidx" for t in d["tasks"].values()))
                capture(g, folder, k, step, ready=returned)
                right[-1] += "ps"
                g.type("ps\n")
                right[:] = (right+["ID  State    Program", "3   blocked  files", PROMPT])[-8:]
                g.verify_pair(step+"-collected", 1, left, right)
                capture(g, folder, k, step+"-collected",
                        ready=lambda d: settled(d) and stable(d) == stable(before))

            g.type("lineidx hold\n")
            right[-1] += "lineidx hold"
            right.extend([*REFUSAL, ""])
            g.verify_pair("refused", 1, left, right)
            live = capture(g, folder, k, "table", ready=settled)
            pages = sum((length+4095)//4096 for _, _, length in segments(pkg))
            print("Image pages", pages, "launch overhead", 22, "available", live["available"])
            assert before["available"]-live["available"] == 22+pages
            assert live["available"] > (FULL*8+4095)//4096+3
            inspect_table(g, folder, k, live, pkg, fixed)
            g.key("ctrl", "c")
            right[-1:] = [STOPPED, PROMPT]
            g.verify_pair("interrupted", 1, left, right)
            check_release("cancelled")
            right[-1] += "lineidx stream"
            g.type("lineidx stream\n")
            right = (right+["600000 streamed, no stored index.", digest, PROMPT])[-8:]
            g.verify_pair("stream", 1, left, right)
            check_release("exited")
            print("PASS streaming reference", digest, "with live draft, cancellation and restored balances")
            g.key("ctrl", "bracket_right")
            g.verify_pair("return", 0, left, right)
            g.key("ctrl", "s")
            left[-6:] = [SAVED, PROMPT]
            g.verify_pair("saved", 0, left, right)
        with visit(folder, "line-index-cold") as g:
            g.submit("saved", "read @projects/tide", "a Low tide")
            g.submit("other", "read @projects/other", "Keep me")
            g.submit("again", "lineidx", *REFUSAL)
        disk = Volume(folder/"volume-0.img")
        assert disk.read("projects/tide") == b"a Low tide"
        print("PASS both cold files and command relaunch")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    exercise()
