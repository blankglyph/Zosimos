"""Revocation and reuse in the ordinary paired installation, called by test_system."""
from hashlib import sha256
import json
from pathlib import Path
import struct
import subprocess
import tempfile
import time

from bundle import BUILD
from regression_timeline import phase as report_phase
from test_boot import memory, symbols
from test_display import terminal_grid
from test_grid import BANNER, PROMPT, recovery_panel
from test_hardware_move import A, profile
from test_input_recovery import window_guest
from test_input_selection import Inconclusive, MESSAGE, PAYLOAD, STREAM_TAIL, shutdown
from test_recovery import Schedule
from test_system import button, point_at

CASES = {
    "held": "held press across close and restored session",
    "copied": "copied release and buffered typing at window revocation",
    "late": "late selection from a closing foreground window",
    "renew": "old release after terminal owner and window renewal",
}


def require(condition, reason):
    if not condition:
        raise Inconclusive("INCONCLUSIVE target reuse: "+reason)


def owners(read, kernel):
    # Same reserved factory handles as test_recovery.generation. Bind every
    # observation to the reservation, the actual task and its live handle.
    tasks = kernel["kernel::tasks"]
    reservations = read(kernel["kernel::reservations"], 32*32)
    factory = read(tasks+736, 32*40+32*8)
    result = {}
    # user/init/main.odin assigns keys after the two shells and two views.
    for key, name in ((6, "input"), (7, "scene"), (8, "desktop"), (15, "A"), (16, "B"),
                      (1, "shell-A"), (2, "shell-B")):
        [(index, slot)] = [(i, slot) for i, (role, _, _, slot) in
                           enumerate(struct.iter_unpack("<4Q", reservations)) if role == key]
        assert 0 < index < 32 and 0 <= slot < 32
        kind, task = struct.unpack_from("<Q8xQ", factory, slot*40)
        shell = name in ("shell-A", "shell-B")
        assert task == tasks+index*3424 and kind == (7 if shell or name == "desktop" else 5)
        assert factory[slot*40+9] == int(shell)  # Only the shell waits retain stop permission.
        generation, = struct.unpack_from("<Q", factory, 1280+8*slot)
        label = read(task+3088, 32).rstrip(b"\0").decode()
        result[name] = (index, slot, kind, generation, label)
    assert len({item[1] for item in result.values()}) == len(result)
    return result


def snapshot(g, folder, images, path):
    g.execute("stop")
    try:
        data = owners(lambda at, n: memory(g, folder, at, n), images["kernel"])
    finally:
        g.execute("cont")
    path.write_text(json.dumps(data, indent=2)+"\n")
    return data


def verify_owners(before, after, renew):
    labels = {"input": "input", "scene": "scene", "desktop": "desktop", "A": "terminal",
              "B": "terminal", "shell-A": "shell", "shell-B": "shell"}
    assert before.keys() == after.keys() == labels.keys()
    for name, old in before.items():
        assert old[-1] == labels[name]
        new = after[name]
        if renew and name in ("B", "shell-B"):
            assert old[:3] == new[:3] and new[3] > old[3], (name, old, new)
            assert new[4] == ("fresh-terminal" if name == "B" else "shell")
        else:
            assert old == new, (name, old, new)


def word(address):
    return f"*(unsigned long long*){address:#x}"


class Witness(Schedule):
    """Only the existing invoke boundary. No replacement targets or fabricated replies."""

    def __init__(self, images):
        super().__init__(images)
        grid = images["grid"]
        self.points = grid["compositor::points"]
        self.reader = grid["compositor::role_state"]+8064  # B
        self.order = grid["compositor::reader_order"]

    def dump(self, name, address, size):
        self.commands.append(f"dump binary memory {name} {address:#x} {address+size:#x}")

    def value(self, name, expression):
        self.commands.append(f"dump binary value {name} (unsigned long long)({expression})")

    def state(self, name):
        self.dump(name+".order", self.order, 8)
        self.dump(name+".stream", self.points+2664, STREAM_TAIL)
        self.dump(name+".reader", self.reader, 8064)

    def edge(self, name, down, late=False):
        change = 0x101100001 if down else 0x1100001
        self.stop("grid", f"$rdi == 4 && $rsi == 0 && {word(MESSAGE+8)} == 144 && "
                  f"*(unsigned int*){PAYLOAD+4:#x} == 1 && {word(PAYLOAD+40)} == {change:#x}", "input")
        self.dump(name+".q", PAYLOAD, 144)
        self.state(name+"-issued")
        self.commands.append(f"set $ticket = {word(PAYLOAD+16)}")
        self.stop("grid", f"$rdi == 38 && {word(MESSAGE)} == 23 && {word(MESSAGE+8)} == 424 && "
                  f"{word(PAYLOAD+8)} == $ticket", "scene")
        self.dump(name+".a", PAYLOAD, 424)
        if late:
            self.delay(.200)
            return
        # point_exchange clears the message and replies only after publishing
        # all levels. An expiry/reset cannot substitute for this accepted answer.
        self.stop("grid", f"$rdi == 4 && {word(MESSAGE)} == 0 && {word(self.points+2680)} == 0 && "
                  f"{word(self.points+2688)} == $ticket", "input")
        self.value(name+".rc", "$rsi")
        self.state(name+"-done")

    def packet(self, name, count, owner="terminal"):
        size = 8+52*count
        self.stop("grid-view", f"$rdi == 17 && $rsi == 2 && $rdx == 0 && {word(MESSAGE)} == 32 && "
                  f"{word(MESSAGE+8)} == {size} && *(unsigned int*){PAYLOAD+4:#x} == {count}", owner)
        self.dump(name, PAYLOAD, size)
        self.value(name+".task", word(self.images["kernel"]["kernel::current"]))

    def old(self, case):
        self.edge("old", True, case == "late")
        if case == "copied":
            # Pause B's actual read, then its second per-event grant check.
            self.stop("grid-view", f"$rdi == 2 && {word(MESSAGE)} == 32 && {word(MESSAGE+8)} == 32", "terminal")
            self.delay(.400)
            self.edge("early", False)
            self.commands.append("shell touch released")
            self.packet("packet", 3)
            self.packet("suffix", 3)
            self.delay(.550)
            self.commands.append("shell touch copied")
            self.stop("grid", f"$rdi == 18 && $rdx == 32 && $rcx == 1 && {word(self.reader+16)} == 1", "input")
            self.state("buffered")
            self.commands.append("shell touch buffered")
        elif case != "late":
            self.packet("packet", 1)
            if case == "renew":
                # Same cooperative exit as owner_loss, scoped to B's read.
                self.commands.append("set $rdi = 1")
            else:
                # The terminal has left the per-event loop after the press.
                current = word(self.images["kernel"]["kernel::current"])
                self.commands.append(f"set $recipient = {current}")
                self.stop("grid-view", f"$rdi == 17 && $rsi > 2 && {current} == $recipient", "terminal")
                self.commands.append("shell touch pressed")

        if case != "renew":
            self.stop("grid", f"$rdi == 4 && {word(MESSAGE)} == 24 && (long long)$rsi > 0", "input")
            self.value("action", "$rsi")
            self.state("cancel")
            if case in ("late", "copied"):
                self.value("sleeping", "*(long long*)($task+728)")
            if case == "late":
                self.stop("grid", f"$rdi == 4 && (long long)$rsi == -12 && {word(self.points+2688)} == $ticket", "input")
                self.value("late.rc", "$rsi")
                self.state("expired")
        # PAINT + 1 in the shipped experiment.odin (freestanding only).
        self.stop("grid", "$rdi == 24 && $rdx == 13", "scene")
        self.value("paint", "$rdx")
        if case == "renew":
            # The lost panel precedes arming Ctrl+2. All three old terminal
            # methods must be withdrawn before a new binding is possible.
            for i in range(3):
                self.stop("grid", "$rdi == 24", "input")
                self.value(f"revoke{i}", "$rdx")
            self.stop("grid", "$rdi == 18 && $rdx == 32", "input")
            self.state("cancel")
            self.value("ready", "$rcx")


def plan_for(images, case, phase):
    p = Witness(images)
    if phase == "old":
        p.old(case)
    elif phase == "orphan":
        assert case != "copied"
        p.edge("orphan", False)
    else:
        assert phase == "fresh"
        owner = "fresh-terminal" if case == "renew" else "terminal"
        p.edge("fresh", True)
        p.packet("down", 1, owner)
        p.commands.append("shell touch down-read")
        p.edge("up", False)
        p.packet("up-read", 1, owner)
    return p


def stimulate(g, case, phase, wait):
    button(g, phase != "orphan")
    if phase == "fresh":
        wait("down-read")
        button(g, False)
    if phase != "old" or case == "renew":
        return
    wait("pressed" if case == "held" else "delayed")
    if case == "copied":
        button(g, False)
        wait("released")
        g.send_key("ret")
        wait("copied")
        g.send_key("x")
        wait("buffered")
    g.send_key("ctrl", "w")


def witness(g, folder, images, case, phase, trace):
    plan = plan_for(images, case, phase)
    link = trace/"debug"
    link.symlink_to(folder/"debug")

    def wait(marker):
        end = time.monotonic()+5
        while not (trace/marker).exists():
            require(time.monotonic() < end, "missed "+marker)
            time.sleep(.001)
    try:
        with plan.run(trace):
            stimulate(g, case, phase, wait)
    except subprocess.TimeoutExpired as exc:
        raise Inconclusive("INCONCLUSIVE target reuse: missing debugger stop") from exc
    finally:
        link.unlink()


def raw(path, size):
    require(path.is_file(), "missing "+path.name)
    data = path.read_bytes()
    assert len(data) == size, (path, len(data), size)
    return data


def number(path):
    return struct.unpack("<Q", raw(path, 8))[0]


def state(folder, name):
    stream = raw(folder/(name+".stream"), STREAM_TAIL)
    head, count, issued, ticket, due = struct.unpack_from("<5Q", stream)
    selection, _, keys = struct.unpack_from("<3Q", stream, 48)
    assert selection == 0 and keys > 0
    reader = raw(folder/(name+".reader"), 8064)
    epoch, pending, copied = struct.unpack_from("<3Q", reader, 8032)
    pointer, active, n = struct.unpack_from("<QB7xQ", reader, 64)
    return dict(order=number(folder/(name+".order")), head=head, count=count, issued=issued,
                ticket=ticket, due=due, reset=stream[42], keys=keys, epoch=epoch, pending=pending,
                copied=copied, pointer=pointer, active=active, n=n, reader=reader)


def verify_edge(folder, name, down, *, late=False):
    q = raw(folder/(name+".q"), 144)
    version, count, mode, reset, ticket = struct.unpack_from("<4IQ", q)
    kind, code, value, received = struct.unpack_from("<HHIQ", q, 40)
    assert (version, count, mode, reset) == (13, 1, 1, 0) and ticket and received
    assert (kind, code, value) == (1, 0x110, int(down))
    before = state(folder, name+"-issued")
    assert (before["count"], before["issued"], before["ticket"], before["due"]) == (
        1, 1, ticket, received+100_000_000)
    if down:
        assert before["reader"][8017] == before["head"]+1
    a = raw(folder/(name+".a"), 424)
    version, count, reply, revision = struct.unpack_from("<IIQQ", a)
    assert (version, count, reply) == (13, 1, ticket) and revision
    ax, ay, bx, by, left, right = struct.unpack_from("<4I8x2Q", a, 40)
    assert (ax, ay, bx, by) == (270, 368, 990, 368) and left and right and left != right
    x, y, hit, lx, ly, frame, mapping, slot = struct.unpack_from("<IIQII?7xQI", a, 88)
    require(hit or slot, "aim not confirmed at "+name)
    assert (x, y, lx, ly, frame) == (906 if late else 1626, 476, 636, 108, False)
    assert slot == (1 if late else 2) and hit == mapping == (left if late else right)
    if not late:
        assert number(folder/(name+".rc")) == 0
        done = state(folder, name+"-done")
        assert (done["issued"], done["ticket"], done["reset"], done["count"]) == (0, ticket, 0, 0)
        assert done["epoch"] == before["epoch"]
        orphan = name == "orphan"
        assert done["order"] == before["order"]+int(not orphan)
        if orphan:
            assert done["n"] == done["active"] == before["active"] == 0
        else:
            assert done["active"] == 1 and done["n"] == before["n"]+1
            assert done["pointer"] > 0
            assert struct.unpack_from("<Q", done["reader"], 7944)[0] == right
            assert done["reader"][7953] == int(down)
        before["pointer"] = done["pointer"]
    return dict(left=left, right=right, ticket=ticket, received=received, epoch=before["epoch"],
                keys=before["keys"], pointer=before["pointer"], prior=before["order"])


def verify_packet(folder, name, down, up=None):
    count = 3 if up else 1
    data = raw(folder/name, 8+52*count)
    assert struct.unpack_from("<II", data) == (3, count)
    events = list(struct.iter_unpack("<HHQQQQqq", data[8:]))
    for i, edge in enumerate([down, up] if up else [down]):
        assert events[i] == (4 if i or name == "up-read" else 3, 0x110, edge["prior"]+1,
                             edge["received"], edge["pointer"], edge["right"], 636, 108)
    if up:
        kind, code, seq, when, keys, mapping, x, y = events[2]
        assert (kind, code, seq, keys, mapping, x, y) == (0, 13, down["prior"]+3, down["keys"], 0, 0, 0)
        assert when >= up["received"]
    return data


def same_interval(first, second, delta):
    for field in ("left", "right", "keys", "epoch", "pointer"):
        assert first[field] == second[field], field
    assert second["ticket"] > first["ticket"] and second["received"] >= first["received"]
    assert second["prior"] == first["prior"]+delta


def verify_old(folder, case):
    old = verify_edge(folder, "old", True, late=case == "late")
    assert number(folder/"paint") == 13
    cancel = state(folder, "cancel")
    assert cancel["epoch"] > old["epoch"]
    assert cancel["n"] == cancel["active"] == cancel["pending"] == cancel["copied"] == 0
    assert not any(cancel["reader"][7944:7954])  # mapping, uses_keys and held
    assert cancel["reader"][8:12] == bytes(4) and not any(cancel["reader"][16:24])
    if case == "renew":
        assert [number(folder/f"revoke{i}") for i in range(3)] == [32, 33, 34]
        assert number(folder/"ready") == 0
    else:
        assert number(folder/"action") == 5
    if case in ("copied", "late"):
        require(number(folder/"sleeping") == 6, "revocation missed the suspended owner")
    if case == "late":
        require((cancel["ticket"], cancel["issued"]) == (old["ticket"], 1),
                "close missed the selection question")
        expired = state(folder, "expired")
        assert expired["ticket"] == old["ticket"] and expired["reset"] == 1
        assert expired["issued"] == expired["count"] == expired["due"] == 0
        assert number(folder/"late.rc") == 2**64-12
        assert expired["order"] == cancel["order"] == old["prior"]
    elif case == "copied":
        early = verify_edge(folder, "early", False)
        same_interval(old, early, 1)
        packet = verify_packet(folder, "packet", old, early)
        assert packet == raw(folder/"suffix", len(packet))
        b = state(folder, "buffered")
        assert b["order"] == cancel["order"] == old["prior"]+4
        assert b["pending"] == b["order"] and b["copied"] == b["order"]-1
        assert b["active"] and not b["n"] and b["epoch"] == old["epoch"]
        keys, active, head, tail, waiting, count = struct.unpack_from("<Q4B4xQ", b["reader"])
        assert (keys, active, waiting, count) == (old["keys"], 1, 0, 1) and 0 < head == tail <= 96
        kind, code, gen, when, seq = struct.unpack_from("<QH6xQ8xQQ", b["reader"], 152+72*(head-1))
        assert (kind, code, gen, seq) == (0, ord("X"), keys, b["order"])
        assert when >= struct.unpack_from("<Q", packet, 8+104+12)[0]
    else:
        verify_packet(folder, "packet", old)
        assert cancel["order"] == old["prior"]+1
    return old


def verify_trace(root, case):
    before, after, final = [json.loads((root/(name+".json")).read_text())
                            for name in ("before", "after", "final")]
    verify_owners(before, after, case == "renew")
    assert final == after
    if case != "late":
        assert number(root/"old/packet.task") == before["B"][0]
    if case == "copied":
        assert number(root/"old/suffix.task") == before["B"][0]
    for name in ("down", "up-read"):
        assert number(root/"fresh"/(name+".task")) == after["B"][0]
    old = verify_old(root/"old", case)
    cancel = state(root/"old", "cancel")
    fresh = verify_edge(root/"fresh", "fresh", True)
    up = verify_edge(root/"fresh", "up", False)
    same_interval(fresh, up, 1)
    verify_packet(root/"fresh", "down", fresh)
    verify_packet(root/"fresh", "up-read", up)
    # Every authorized byte advances the global delivery order. Account for
    # x and z, plus rebuilding history only in a newly launched terminal.
    typed = "echo one\necho two\necho three\necho four\necho five\necho fresh" if case == "renew" else ""
    assert fresh["prior"] == cancel["order"]+2+len(typed)
    assert fresh["pointer"] > old["pointer"]
    assert old["left"] == fresh["left"] and fresh["right"] > max(old["left"], old["right"])
    assert fresh["keys"] > old["keys"] and fresh["epoch"] >= cancel["epoch"]
    assert fresh["received"] > old["received"] and fresh["ticket"] > cancel["ticket"]
    if case != "copied":
        orphan = verify_edge(root/"orphan", "orphan", False)
        assert old["ticket"] < orphan["ticket"] < fresh["ticket"]
        assert old["received"] < orphan["received"] <= fresh["received"]
        for field in ("left", "right", "keys", "epoch", "prior"):
            assert orphan[field] == fresh[field], field
    return old, fresh


def history_for(g, left, draft):
    history = [BANNER, PROMPT]
    for word in ("one", "two", "three", "four", "five"):
        g.type("echo "+word+"\n")
        history[-1] += "echo "+word
        history += [word, PROMPT]
        g.verify_pair(draft+"-"+word, 1, left, history[-8:])
    g.type("echo "+draft)
    history[-1] += "echo "+draft
    g.verify_pair(draft+"-draft", 1, left, history[-8:])
    return history


def journey(g, folder, images, case, root):
    def observe(phase):
        trace = root/phase
        trace.mkdir()
        witness(g, folder, images, case, phase, trace)

    def record(name):
        return snapshot(g, folder, images, root/(name+".json"))

    renew = case == "renew"
    left = [BANNER, PROMPT+"echo left"]
    g.type("echo left")
    g.key("ctrl", "ret")
    g.verify_pair("both", 1, left, [BANNER, PROMPT])
    history = history_for(g, left, "right")
    g.edge(True, "shift")
    g.key("a")
    history[-1] += "A"
    g.verify_pair("held-shift", 1, left, history[-8:])
    before = record("before")
    # A cross-window selection has a different destination from its
    # retiring foreground. In every other case B owns the track press.
    point_at(g, "aim", 906 if case == "late" else 1626, 476)
    observe("old")
    verify_old(root/"old", case)
    point_at(g, "off-panel", 1800, 300)
    if renew:
        panel = recovery_panel(990, session=2)

        def survivor(step, active):
            g.verify_pixels(step, panel+terminal_grid(left, active, area=(270, 368, 660, 344)))
        survivor("loss", False)
        g.key("ctrl", "bracket_right")
        survivor("surviving", True)
    else:
        g.centered("alone", left, True)
    # Shift is still down at the device. These letters must be lowercase.
    g.key("x")
    left[-1] += "x"
    if renew:
        survivor("progress", True)
        g.key("ctrl", "2")
        history = [BANNER, PROMPT]
    else:
        g.centered("progress", left, True)
        g.key("ctrl", "ret")
    g.verify_pair("inactive", None, left, history[-8:])
    g.type("bad\n")
    g.key("ctrl", "bracket_right")
    g.verify_pair("deliberate", 1, left, history[-8:])
    verify_owners(before, record("after"), renew)
    if renew:
        history = history_for(g, left, "fresh")
    g.key("z")
    history[-1] += "z"
    g.verify_pair("new-interval", 1, left, history[-8:])
    point_at(g, "same-pixel", 1626, 476)
    if case != "copied":
        observe("orphan")
        g.verify_pair("release-inert", 1, left, history[-8:])
    g.edge(False, "shift")
    observe("fresh")
    earlier = history[-9:-3]+["-- earlier output / live below --", history[-1]]
    g.verify_pair("one-step", 1, left, earlier)
    g.key("shift", "pgdn")
    g.verify_pair("live", 1, left, history[-8:])
    g.key("ret")
    right = history[-6:]+["freshz" if renew else "rightAz", PROMPT]
    g.verify_pair("right-once", 1, left, right)
    g.key("ctrl", "bracket_right")
    g.verify_pair("independent", 0, left, right)
    g.key("ret")
    g.verify_pair("left-once", 0, left+["leftx", PROMPT], right)
    record("final")
    print("Reuse observed", case, verify_trace(root, case), flush=True)


def run_reuse(folder):
    if not __debug__:
        raise RuntimeError("Target reuse checks require Python assertions")
    folder = folder.resolve()
    boot = folder/"boot.img"
    digest = sha256(boot.read_bytes()).digest()
    images = {name: symbols(folder, name) for name in ("kernel", "grid", "grid-view")}
    for case, title in CASES.items():
        report_phase("target reuse "+case)
        name = "reuse-"+case
        root = Path(tempfile.mkdtemp(prefix=name+"-", dir=BUILD)).resolve()
        print("Reuse trace", root, flush=True)
        with window_guest(folder, name, profile(A), enabled=False) as (g, vm, _):
            journey(g, folder, images, case, root)
            shutdown(g, vm)
        assert sha256(boot.read_bytes()).digest() == digest
        print("PASS", title, flush=True)
