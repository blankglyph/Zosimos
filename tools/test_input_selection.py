"""Ordinary paired focus journeys. Called by test_system on the main installation.

Only the scene's existing invoke is delayed. The input owner, both drivers,
terminal sessions and filesystem keep running. Observe the shipped objects
at syscall boundaries, then check the visible and durable results separately.
"""
from contextlib import contextmanager
from hashlib import sha256
from pathlib import Path
import struct
import subprocess
import tempfile
import time

from bundle import BUILD
from regression_timeline import phase as report_phase
from test_boot import symbols
from test_grid import BANNER, PROMPT, editor_rows
from test_hardware_move import A, profile
from test_input_recovery import window_guest
from test_recovery import Schedule
from test_system import button, guest, point_at
from volume import Volume

MESSAGE = 0x401fe000
PAYLOAD = MESSAGE + 16
STREAM_TAIL = 2888 - 2664  # Point_Stream from head through the held title button.
SOURCE = "projects/focus.txt"
SAVED = b"left base"
# One distinct registered observation per run, including the undelayed control.
CASES = {
    "immediate": "immediate selection before deliberate Enter",
    "same": "same-target press releases one held Enter",
    "other": "selection consumes intervening Enter and preserves both drafts",
    "expiry": "expired selection, trusted recovery and fresh Enter",
    "save": "selection and Enter during publication, sibling progress and cold bytes",
}


class Inconclusive(AssertionError):
    """The intended overlap was not observed. Never turn this into a pass."""


def require_overlap(condition, reason):
    if not condition:
        raise Inconclusive("INCONCLUSIVE selection journey: "+reason)


def plan_for(images, case):
    """See boot_layout/selection.odin for every inspected guest offset."""
    assert case in ("same", "other", "expiry", "save", "escape", "cancel", "withdraw")
    grid = images["grid"]
    points = grid["compositor::points"]
    readers = grid["compositor::role_state"]
    order = grid["compositor::reader_order"]
    plan = Schedule(images)

    def word(at):
        return f"*(unsigned long long*){at:#x}"

    def dump(name, address, size):
        plan.commands.append(f"dump binary memory {name} {address:#x} {address+size:#x}")

    def state(phase):
        dump(phase+".order", order, 8)
        dump(phase+".stream", points+2664, STREAM_TAIL)
        dump(phase+".reader", readers, 8064)

    # A one-sample question actually returned by the input owner. The prior
    # move is already visible. Ignore any unrelated reset-only questions.
    plan.stop("grid", f"$rdi == 4 && $rsi == 0 && {word(MESSAGE+8)} == 144 && "
              f"*(unsigned int*){PAYLOAD+4:#x} == 1 && {word(PAYLOAD+40)} == 0x101100001", "input")
    dump("question", PAYLOAD, 144)
    dump("prior.order", order, 8)
    plan.commands.append(f"set $ticket = {word(PAYLOAD+16)}")
    # Freeze this controller just before submitting the exact answer.
    plan.stop("grid", f"$rdi == 38 && {word(MESSAGE)} == 23 && {word(MESSAGE+8)} == 424 && "
              f"{word(PAYLOAD+8)} == $ticket", "scene")
    dump("answer", PAYLOAD, 424)
    plan.delay(.160 if case == "expiry" else .055)

    if case == "cancel":
        # B owns the foreground job. Its terminal must receive Ctrl+C
        # through status, then rearm the shell before the old press resolves.
        status = f"$rdi == 4 && $rsi == 0 && {word(MESSAGE)} == 33 && {word(MESSAGE+8)} == 40"
        plan.stop("grid", f"{status} && *(unsigned int*){PAYLOAD+16:#x} == 1", "input")
        dump("status", PAYLOAD, 40)
        dump("cancel.stream", points+2664, STREAM_TAIL)
        plan.commands.append(f"set $old = {word(PAYLOAD)}")
        plan.stop("grid", f"{status} && {word(PAYLOAD)} > $old && *(unsigned int*){PAYLOAD+8:#x} == 1", "input")
        dump("fresh", PAYLOAD, 40)
        dump("fresh.stream", points+2664, STREAM_TAIL)
        plan.stop("grid", f"$rdi == 18 && $rdx == 25 && {word(points+2680)} == 0", "input")
        dump("result.stream", points+2664, STREAM_TAIL)
        return plan

    # At the poll following key_turn the original collected Key_Report
    # still occupies the staging page. No scene message has replaced it.
    plan.stop("grid", f"$rdi == 3 && {word(MESSAGE)} == 20 && {word(MESSAGE+8)} == 12 && "
              f"*(unsigned int*){PAYLOAD+8:#x} == 0x1001c", "input")
    dump("key", PAYLOAD, 12)
    state("held")
    if case in ("withdraw", "escape"):
        plan.commands.append("shell touch guarded")
    if case == "withdraw":
        # The window notification must be taken with this exact question
        # and Enter still waiting. A prior expiry is inconclusive.
        plan.stop("grid", "$rdi == 11", "input")
        state("notice")
    if case == "escape":
        plan.stop("grid", f"$rdi == 3 && {word(MESSAGE)} == 20 && {word(MESSAGE+8)} == 12 && "
                  f"*(unsigned int*){PAYLOAD+8:#x} == 0x10001", "input")
        dump("escape", PAYLOAD, 12)
        state("cancel")
    # First A read-level publication after resolution or revocation. Take
    # the snapshot before any terminal or desktop request can drain it.
    plan.stop("grid", f"$rdi == 18 && $rdx == 25 && {word(points+2680)} == 0", "input")
    state("result")
    plan.commands.append("dump binary value ready (unsigned long long)$rcx")
    if case not in ("same", "escape"):
        plan.stop("grid", f"$rdi == 4 && {word(MESSAGE)} == 24 && (long long)$rsi > 0", "input")
        plan.commands.append("dump binary value action (unsigned long long)$rsi")
        dump("pickup", MESSAGE+8, 16)
    return plan


def observation(folder, name, size):
    path = folder/name
    require_overlap(path.is_file(), f"missing {name}")
    data = path.read_bytes()
    assert len(data) == size, (name, len(data), size)
    return data


def verify_press(folder, *, left_hit, console=False):
    q = observation(folder, "question", 144)
    version, count, mode, reset, ticket = struct.unpack_from("<4IQ", q)
    kind, code, value, pressed = struct.unpack_from("<HHIQ", q, 40)
    assert (version, count, mode, reset) == (13, 1, 2 if console else 1, 0) and ticket and pressed
    assert (kind, code, value) == (1, 0x110, 1)
    a = observation(folder, "answer", 424)
    version, count, reply, revision = struct.unpack_from("<IIQQ", a)
    assert (version, count, reply) == (13, 1, ticket) and revision
    x, y, hit, local_x, local_y, frame, mapping, slot = struct.unpack_from("<IIQII?7xQI", a, 88)
    left, right = struct.unpack_from("<QQ", a, 64)
    assert left and right and left != right
    assert (x, y) == (300 if left_hit else 1020, 505)
    require_overlap(slot or hit, "press preceded the visible cursor acknowledgement")
    assert (local_x, local_y, frame) == (30, 137, False)
    assert slot == (1 if left_hit else 2) and hit == mapping == (left if left_hit else right)
    return ticket, hit, pressed


def verify_order(folder, case, *, escape=False, withdraw=False):
    """Validate observations, never infer key arrival from host send order."""
    def raw(name, size):
        return observation(folder, name, size)

    def number(name):
        return struct.unpack("<Q", raw(name, 8))[0]

    assert not (escape and withdraw)
    same = case == "same"
    ticket, hit, pressed = verify_press(folder, left_hit=same, console=withdraw)

    generation, key, edge = struct.unpack("<QHH", raw("key", 12))
    assert generation and (key, edge) == (28, 1)
    stream = raw("held.stream", STREAM_TAIL)
    head, count, issued, current, due = struct.unpack_from("<5Q", stream)
    require_overlap((current, issued) == (ticket, 1), "Enter missed the outstanding press")
    assert 0 <= head < 64 and count == 1 and due == pressed+100_000_000
    assert struct.unpack_from("<Q", stream, 56)[0] == generation
    prior = number("prior.order")
    assert number("held.order") == prior, "delivery sequence advanced during selection"

    reader = raw("held.reader", 8064)
    gen, active, first, last, waiting, queued = struct.unpack_from("<Q4B4xQ", reader)
    assert gen == generation and active == 1 and 1 <= first == last == waiting <= 96 and queued == 1
    at = 152+72*(waiting-1)
    kind, code, gen, received, sequence, dependency = struct.unpack_from("<QH6xQ8xQQ17xB", reader, at)
    assert (kind, code, gen, sequence, dependency) == (0, 13, generation, 0, head+1)
    assert reader[8017] == reader[8020] == reader[8021] == dependency
    assert struct.unpack_from("<QQ", reader, 8040) == (0, 0)
    require_overlap(pressed <= received < due, "key was outside the original targeting interval")

    if withdraw:
        require_overlap(raw("notice.stream", STREAM_TAIL) == stream, "question changed before host withdrawal")
        assert number("notice.order") == prior and raw("notice.reader", 8064) == reader
    if escape:
        assert struct.unpack("<QHH", raw("escape", 12)) == (generation, 1, 1)
        # Only the cancellation at the unissued tail may have appeared.
        assert stream[145] == 0
        require_overlap(raw("cancel.stream", STREAM_TAIL) == stream[:145]+b"\x01"+stream[146:],
                        "question changed or tail Escape missing")
        cleared = raw("cancel.reader", 8064)
        assert cleared[8:12] == bytes(4) and struct.unpack_from("<Q", cleared, 16)[0] == 0
        assert cleared[8017:8024] == bytes(7) and cleared[8040:8056] == bytes(16)
        assert number("cancel.order") == prior

    # Before button release the group sequence bounds delivery to BOTH terminals.
    result = raw("result.stream", STREAM_TAIL)
    assert not any(result[160:]), "content press armed a title button"
    assert struct.unpack_from("<4Q", result, 8) == (0, 0, ticket, 0)
    selection, = struct.unpack_from("<Q", result, 48)
    if escape:
        require_overlap(result[42] == 0, "press expired instead of resolving after Escape")
        assert selection == 0 and number("result.order") == prior and number("ready") == 0
        return dict(ticket=ticket, window=hit, generation=generation, before=prior, after=prior)
    revoked = case == "expiry" or withdraw
    deliver = same and not revoked
    if not revoked and result[42] == 1:
        require_overlap(False, "press was revoked before normal resolution")
    assert result[42] == int(revoked), "wrong revocation state"
    assert selection == (0 if revoked or same else hit)
    assert number("result.order") == prior+int(deliver)
    assert number("ready") == int(deliver)
    released = raw("result.reader", 8064)
    assert released[8017:8023] == bytes(6)
    assert released[8023] == int(not revoked and not same)
    assert released[11] == 0 and struct.unpack_from("<Q", released, 16)[0] == int(deliver)
    assert struct.unpack_from("<QQ", released, 8040) == (prior+1 if deliver else 0, 0)
    if deliver:
        assert released[8] == 1 and released[9] == first
        assert reader[at:at+40] == released[at:at+40]
        assert released[at+65] == 0 and struct.unpack_from("<Q", released, at+40)[0] == prior+1
    else:
        assert released[8] == released[9] == 0
        size, chosen = struct.unpack("<QQ", raw("pickup", 16))
        assert number("action") == (3 if revoked else 10)
        assert size == (0 if revoked else 8)
        if not revoked:
            assert chosen == hit
    return dict(ticket=ticket, window=hit, generation=generation, press_ns=pressed,
                enter_ns=received, due_ns=due, before=prior, after=number("result.order"))


@contextmanager
def pending_press(g, folder, images, case, *, escape=False):
    plan = plan_for(images, "escape" if escape else case)
    # Retain each script, trace and GDB log beyond the kit's temporary
    # installation. Never mistake a prior "delayed" file for this attempt.
    prefix = "escape-" if escape else "selection-"
    trace = Path(tempfile.mkdtemp(prefix=prefix+case+"-", dir=BUILD))
    print("Selection trace", trace, flush=True)
    (trace/"debug").symlink_to(folder.resolve()/"debug")
    try:
        try:
            with plan.run(trace) as finish:
                button(g, True)
                end = time.monotonic()+5
                while not (trace/"delayed").is_file():
                    require_overlap(time.monotonic() < end, "scene did not reach the answer delay")
                    time.sleep(.001)
                yield trace
                finish()
        except subprocess.TimeoutExpired as exc:
            raise Inconclusive("INCONCLUSIVE selection journey: missing debugger stop") from exc
    finally:
        (trace/"debug").unlink()


def guarded_enter(g, trace):
    g.send_key("ret")
    end = time.monotonic()+3
    while not (trace/"guarded").is_file():
        require_overlap(time.monotonic() < end, "missing Enter before cancellation")
        time.sleep(.001)


def scheduled_enter(g, folder, images, case, *, escape=False):
    with pending_press(g, folder, images, case, escape=escape) as trace:
        if escape:
            guarded_enter(g, trace)
            g.send_key("esc")
        else:
            g.send_key("ret")
    observed = verify_order(trace, case, escape=escape)
    print("Escape observed" if escape else "Selection observed", case, observed, flush=True)
    button(g, False)


def drafts(g, saving):
    # interrupted_batch's two ordinary readers. During publication A is
    # the still-reading editor, so even one leaked Enter changes its draft.
    left, right = [BANNER, PROMPT], [BANNER, PROMPT]
    if saving:
        g.submit("create", f"write @{SOURCE} base", "saved revision 1 (durable)")
        g.clear("clean")
        g.edit("open", f"edit @{SOURCE}", "base")
        g.type("left ")
        left = g.lines
        left[-6:] = editor_rows("left base", column=5)
        g.verify("dirty")
    g.key("ctrl", "ret")
    g.verify_pair("second", 1, left, right)
    g.type("echo right")
    right[-1] += "echo right"
    g.verify_pair("right", 1, left, right)
    g.key("ctrl", "bracket_right")
    g.verify_pair("first", 0, left, right)
    if not saving:
        g.type("echo left")
        left[-1] += "echo left"
        g.verify_pair("left", 0, left, right)
    return left, right


def shell_case(g, folder, images, case):
    left, right = drafts(g, False)
    point_at(g, "aim", 300 if case == "same" else 1020, 505)
    if case == "immediate":
        # Enter is sent only after selection has actually become visible.
        button(g, True)
        button(g, False)
    else:
        scheduled_enter(g, folder, images, case)
    if case == "same":
        left += ["left", PROMPT]
        g.verify_pair("same-once", 0, left, right)
        g.key("ctrl", "bracket_right")
    elif case == "expiry":
        g.verify_pair("warning", None, left, right, lost=0)
        g.type("bad\n")
        g.verify_pair("still-blocked", None, left, right, lost=0)
        g.key("ctrl", "bracket_right")
        g.verify_pair("recovered", 0, left, right)
        g.key("ctrl", "bracket_right")
    g.verify_pair("selected", 1, left, right)

    # The suffix makes a leaked Enter distinguishable from the deliberate
    # one, even if a command had already run before the next screenshot.
    g.type("z")
    right[-1] += "z"
    g.verify_pair("right-edited", 1, left, right)
    g.key("ret")
    right += ["rightz", PROMPT]
    g.verify_pair("right-once", 1, left, right)
    g.key("ctrl", "bracket_right")
    g.verify_pair("left-intact", 0, left, right)
    if case != "same":
        g.key("ret")
        left += ["left", PROMPT]
        g.verify_pair("left-once", 0, left, right)


def writes(g):
    disk, = [b for b in g.execute("query-blockstats") if b["device"] == "data0"]
    return disk["stats"]["wr_operations"]


def throttle(g, rate):
    g.execute("block_set_io_throttle", device="data0", bps=0, bps_rd=0, bps_wr=0,
              iops=0, iops_rd=0, iops_wr=rate)


def save_case(g, folder, images):
    left, right = drafts(g, True)
    pending = left[:-6]+editor_rows("left base", column=5, status="Saving... You can keep editing.")
    saved = left[:-6]+editor_rows("left base", column=5, status="Saved r2 durable.")

    def busy(step, focus):
        try:
            g.verify_pair(step, focus, pending, right, timeout=3)
        except AssertionError as original:
            # Only the exact early-success screen indicates missed overlap.
            # A wrong command, changed draft or focus must still fail.
            try:
                g.verify_pair(step+"-early", focus, saved, right, timeout=1)
            except AssertionError:
                raise original
            raise Inconclusive(f"INCONCLUSIVE selection journey: save finished by {step}") from original

    point_at(g, "aim", 1020, 505)
    start = writes(g)
    # Same on-demand throttle as point_during_save. The separate --slow-save
    # caller runs Save As and skips the ordinary pointing scenarios.
    throttle(g, 4)
    try:
        g.key("ctrl", "s")
        busy("saving", 0)
        end = time.monotonic()+3
        while (before := writes(g)) == start:
            require_overlap(time.monotonic() < end, "no publication write before press")
            time.sleep(.01)
        assert before > start
        scheduled_enter(g, folder, images, "save")
        busy("selected-saving", 1)
        g.type("z")
        right[-1] += "z"
        busy("edited-saving", 1)
        g.key("ret")
        right += ["rightz", PROMPT]
        busy("sibling-once", 1)
        during = writes(g)
    finally:
        throttle(g, 0)
    g.verify_pair("durable", 1, saved, right)
    final = writes(g)
    print("Selection data0 writes", start, before, during, final, flush=True)
    assert start < before <= during <= final
    require_overlap(during < final, "no remaining write after sibling progress")
    g.key("ctrl", "bracket_right")
    g.verify_pair("active-clean", 0, saved, right)
    g.key("ctrl", "q")
    saved[-6:] = ["saved revision 2 (durable)", PROMPT]
    g.verify_pair("quit-clean", 0, saved, right)


def saved_state(disk, identity):
    volume = Volume(disk)
    volume.verify()
    assert volume.identity == identity and volume.read(SOURCE) == SAVED
    oid = volume.paths[SOURCE]
    assert volume.entries[oid][7] == 2
    return oid


def shutdown(g, vm):
    g.type("shutdown\n")
    status = vm.wait(timeout=15)
    assert status == 0, status


def run_selection(folder):
    if not __debug__:
        raise RuntimeError("Selection checks require Python assertions")
    folder = folder.resolve()
    disk = folder/"volume-0.img"
    volume = Volume(disk)
    identity = volume.identity
    assert SOURCE not in volume.paths
    boot = folder/"boot.img"
    digest = sha256(boot.read_bytes()).digest()
    images = {name: symbols(folder, name) for name in ("kernel", "grid")}
    for case, title in CASES.items():
        report_phase("input selection "+case)
        name = "selection-"+case
        with window_guest(folder, name, profile(A), enabled=False) as (g, vm, _):
            if case == "save":
                save_case(g, folder, images)
            else:
                shell_case(g, folder, images, case)
            shutdown(g, vm)
        if case == "save":
            oid = saved_state(disk, identity)
            with guest(folder, name+"-cold", A) as (g, vm):
                g.submit("reopen", f"read @{SOURCE}", SAVED.decode())
                shutdown(g, vm)
            assert saved_state(disk, identity) == oid
        assert sha256(boot.read_bytes()).digest() == digest
        print("PASS", title, flush=True)
