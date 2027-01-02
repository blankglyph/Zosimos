"""M1 through M7. Drive the normal Q35 grid through Virtio input with COM1 removed."""
import json
import os
import time
from unittest.mock import patch
import tempfile
from pathlib import Path

from bundle import make_image
from pairing import new_serial
from storage import GRID_APPS, GRID_DEVICES as DEVICES, encode_drive, encode_mounts, exclusive, prepare, prepare_display
from volume import DATA, NAMES, Volume, append, create
from test_display import BUILD, boot, capture, configure_q35, monitor, terminal_grid
from desktop_pixels import blend

BANNER = "Zosimos v0.1"
PROMPT = "zosimos> "


class EditorBar(str):
    """Track the expected caret while the document is the active reader."""


def editor_rows(text, line=0, column=0, status="^S Save  ^K Save As  ^R Load ^Q Quit"):
    lines = text.split("\n")
    assert 0 <= column <= len(lines[line])
    top = max(0, line-2)
    rows = [""]*5
    bar = EditorBar(status)
    for i, source in enumerate(lines[top:top+5], top):
        start = max(0, column-36) if i == line else 0
        shown = source[start:start+37]
        prefix = ">" if i == line else " "
        scroll = "<" if start else " "
        more = ">" if start+37 < len(source) else ""
        rows[i-top] = f"{prefix}{i+1:4}{scroll}{shown}{more}"
        if i == line:
            bar.caret = (i-top, 6+column-start)
    return rows + [bar]


def editor_caret(lines):
    if lines and isinstance(lines[-1], EditorBar):
        row, column = lines[-1].caret
        return len(lines)-6+row, column


def accepts_keys(stages, timeout=10):
    """Wait for the guest's own report that a shown prompt is reading keys.

    The focused prompt can be drawn just before the shell's first read.
    Startup discards anything typed before that read. A restarted guest
    reports from 0xb0 again.
    """
    end = time.monotonic()+timeout
    while 0xbd not in stages[max((i for i, s in enumerate(stages) if s == 0xb0), default=0):]:
        assert time.monotonic() < end, [hex(s) for s in stages]
        time.sleep(.002)


def move_pointer(g, x, y, *, console=False):
    axes = [dict(type="abs", data=dict(axis=axis, value=p*32767//(last+1) if console else (p*32767+last//2)//last))
            for axis, p, last in (("x", x, 1919), ("y", y, 1079))]
    g.execute("input-send-event", events=axes)


def pointer_tip(x, y, *, text=False, floating=False):
    """Sample only visible parts of a native cursor, one RGB run per scanline."""
    if not (0 <= x < 1920 and 0 <= y < 1080):
        raise ValueError("hotspot outside native display")
    tip = (1920*y+x)*3
    black, white = bytes(3), b"\xff"*3
    if text:
        if x < 1 or x >= 1919 or y < 6 or y >= 1074:
            raise ValueError("text hotspot outside the fixed grid")
        return [(tip-3, white+black+white), (tip-6*5760, white), (tip+6*5760, white)]
    samples = [(tip, black)]
    for dy, run in ((2, black+white+black), (1, black*2)):
        if y+dy < 1080:
            samples.append((tip+dy*5760, run[:(1920-x)*3]))
    # At the right and bottom edges two adjacent tips can both leave
    # black at the last pixel. The floating desktop has a raised rim.
    if x >= 1918 or y >= 1078:
        def background(row):
            if floating and row >= 1040:
                from desktop_pixels import bar_row
                return bar_row(row-1040)
            return bytes((27, 40, 57))
        if x:
            samples.append((tip-3, background(y)))
        if y:
            samples.append((tip-5760, background(y-1)))
    return samples


def complete_bottom(frame, x):
    # The last row distinguishes a complete redraw from a recovered title
    # and text over a stale panel. The fixed fallback has no bevel.
    def pixel(col, row):
        at = ((368+row)*1920+x+col)*3
        return frame[at:at+3]
    floating = pixel(5, 2) == pixel(5, 0)
    color = blend(pixel(5, 3), (4, 13, 25), 210) if floating else bytes((55, 72, 92))
    start = (711*1920+x)*3
    return frame[start:start+660*3] == color*660


class Grid:
    def __init__(self, execute, name, *, single=True, stages=None):
        self.execute = execute
        self.stages = stages  # the kit's boot reports, where the caller has them
        self.name = name
        self.lines = [BANNER, PROMPT]
        execute("qmp_capabilities")
        if single:
            self.verify("boot")

    def verify(self, step, *, focused=True, caret=None, lost=False, first_row=0, timeout=15, stopped=False):
        expected = terminal_grid(self.lines, focused, caret=caret or editor_caret(self.lines), lost=lost, stopped=stopped)
        if first_row:
            expected = expected[first_row*28:]
        frame = self.verify_pixels(step, expected, timeout)
        if step == "boot" and self.stages is not None:
            accepts_keys(self.stages)
        return frame

    def verify_pair(self, step, active, left, right, lost=None, caret=None, *, waiting=None, timeout=15, stopped=(),
                    left_after=None):
        self.lines = [left, right]

        def panel(i, text):
            x = 270 + 720*i
            expected = terminal_grid(text, active == i, lost=lost == i, waiting=waiting == i, stopped=i in stopped,
                                     caret=caret or editor_caret(text), area=(x, 368, 660, 344))
            return expected

        sibling = panel(1, right)
        expected = panel(0, left) + sibling
        # The left command can complete while focus is changing. Require
        # either complete pair in one capture under the same deadline.
        alternative = panel(0, left_after) + sibling if left_after is not None else None
        return self.verify_pixels(step, expected, timeout, alternative=alternative, bottoms=(270,990))

    def centered(self, step, lines, active):
        self.lines = lines
        expected = terminal_grid(lines, active, caret=editor_caret(lines))
        for row in range(368, 712):
            for x in (270, 1290):
                expected.append(((row*1920+x)*3, bytes((27, 40, 57))*360))
        return self.verify_pixels(step, expected, bottoms=(630,))

    def verify_pixels(self, step, expected, timeout=15, *, alternative=None, interval=0.06, bottoms=()):
        deadline = time.monotonic() + timeout
        while True:
            try:
                frame = capture(self.execute, self.name + "-" + step, 1920, 1080, first=False)
            except AssertionError as error:
                # Firmware changes modes before the loader runs.
                if step != "boot" or "bad screendump header" not in str(error):
                    raise
            else:
                if all(complete_bottom(frame, x) for x in bottoms):
                    if all(frame[at:at+len(pixels)] == pixels for at, pixels in expected):
                        return frame
                    if alternative is not None and all(frame[at:at+len(pixels)] == pixels for at, pixels in alternative):
                        return frame
            if time.monotonic() > deadline:
                raise AssertionError(f"{self.name} {step}: expected {self.lines!r}")
            time.sleep(interval)

    def edge(self, down, *codes):
        order = codes if down else reversed(codes)
        events = [dict(type="key", data=dict(down=down, key=dict(type="qcode", data=code))) for code in order]
        self.execute("input-send-event", events=events)

    def send_key(self, *codes):
        events = [dict(type="key", data=dict(down=down, key=dict(type="qcode", data=code)))
                  for down, order in [(True, codes), (False, reversed(codes))] for code in order]
        self.execute("input-send-event", events=events)

    def key(self, *codes):
        self.send_key(*codes)
        time.sleep(0.015)

    def type(self, text):
        for char in text:
            if char in ('@', '"'):
                self.key("shift", "2" if char == "@" else "apostrophe")
                continue
            code = {" ": "spc", ".": "dot", "-": "minus", "\n": "ret", "/": "slash"}.get(char, char)
            self.key(code)

    def burst(self, text, *, held=None, shortcut=None):
        # A single QMP request deposits the whole burst before the guest
        # can change readers. Keep the report count within the driver ring.
        codes = {" ": "spc", ".": "dot", "\n": "ret", "\x1b": "esc"}
        assert len(text) + (2 if shortcut else 0) <= 15
        events = [dict(type="key", data=dict(down=d, key=dict(type="qcode", data=codes.get(c, c))))
                  for c in text for d in (True, False)]
        if shortcut:
            events[:0] = [dict(type="key", data=dict(down=d, key=dict(type="qcode", data=c)))
                          for d, c in ((True, "ctrl"), (True, shortcut), (False, shortcut), (False, "ctrl"))]
        if held:
            events.append(dict(type="key", data=dict(down=True, key=dict(type="qcode", data=held))))
        self.execute("input-send-event", events=events)

    def handoff(self, step, command, *output, reader=PROMPT, recovery=False, held=None):
        self.type(command)
        self.lines[-1] += command
        self.verify(step + "-before")
        self.burst("\necho old\n", held=held)
        self.lines = (self.lines + [*output, reader])[-8:]
        self.verify(step, focused=not recovery, lost=recovery)
        if held:
            # Stay down beyond the repeat delay in the new activation.
            time.sleep(0.65)
            release = dict(type="key", data=dict(down=False, key=dict(type="qcode", data=held)))
            self.execute("input-send-event", events=[release])
            self.verify(step + "-release")
        if recovery:
            self.type("bad\n")
            self.key("ctrl", "bracket_right")
            self.verify(step + "-reactivated")

    def submit(self, step, command, *output):
        self.type(command + "\n")
        self.lines[-1] += command
        self.lines = (self.lines + [*output, PROMPT])[-8:]
        self.verify(step)

    def hold(self, code, seconds, *, reports=False):
        self.edge(True, code)
        end = time.monotonic() + seconds
        if reports:
            while time.monotonic() + 0.06 < end:
                time.sleep(0.03)
                self.key("f2")
        time.sleep(max(0, end - time.monotonic()))
        self.edge(False, code)

    def hold_shortcut(self):
        # Hold Backspace across both focus changes. One shortcut press
        # must leave focus off despite supplied repeats of the bracket.
        self.type("echo keepx")
        self.lines[-1] += "echo keepx"
        # Finish painting before the press. Waiting for a screendump
        # during the hold can take longer than the 450 ms repeat delay.
        self.verify("shortcut-draft")
        self.edge(True, "backspace")
        time.sleep(0.18)
        self.edge(True, "ctrl", "bracket_right")
        self.lines[-1] = self.lines[-1][:-1]
        self.verify("shortcut", focused=False)
        for _ in range(7):
            time.sleep(0.06)
            self.key("f3")
        self.verify("shortcut-held", focused=False)
        self.edge(False, "ctrl", "bracket_right")
        self.verify("shortcut-up", focused=False)
        self.key("ctrl", "bracket_right")
        self.verify("shortcut-back")
        time.sleep(0.55)
        self.edge(False, "backspace")
        self.submit("after-shortcut", "", "keep")

    def repeat(self):
        # The device supplies one down and one up only. Account for host
        # scheduling jitter by checking the final pixels over a range.
        self.hold("a", 0.82)
        # A fresh screen can lag the key-up while the view paints. Allow
        # outstanding draws to finish, then require a stable final count.
        end = time.monotonic() + 6
        while True:
            frame = capture(self.execute, self.name + "-hold", 1920, 1080, first=False)
            time.sleep(0.6)
            if capture(self.execute, self.name + "-released", 1920, 1080, first=False) == frame:
                break
            if time.monotonic() > end:
                raise AssertionError("repeat continued after release")
        for count in range(2, 33):
            expected = terminal_grid(self.lines[:-1] + [PROMPT + "a"*count], True)
            if all(frame[at:at+len(row)] == row for at, row in expected):
                break
        else:
            raise AssertionError("single held key did not produce repeated text")
        self.hold("backspace", 1.9)
        self.verify("erase-held")
        self.submit("post-repeat", "echo fresh", "fresh")

    def clear(self, step):
        self.type("clear\n")
        self.lines = [PROMPT]
        self.verify(step)

    def edit(self, step, command, text):
        rows = editor_rows(text)
        self.handoff(step, command, *rows[:-1], reader=rows[-1])

    def save_and_quit(self):
        # A changed or new document. Only an explicit second action
        # authorizes returning to this terminal's command prompt.
        self.key("ctrl", "q")
        self.key("ctrl", "s")

    def quit_copy(self, step, lines, path, text, column, *, line=0, pane=None, volatile=False):
        # Wait for the actual receipt and the original caret before Quit.
        kind = "volatile" if volatile else "durable"
        rows = editor_rows(text, line, column, f"Copy r1 {kind}.")
        shown = (lines[:-2]+["Save As > "+path]+rows)[-8:]
        x = 630 if pane is None else 270+720*pane
        expected = terminal_grid(shown, True, caret=editor_caret(shown), area=(x, 368, 660, 344))
        self.verify_pixels(step+"-open", expected, timeout=15)
        # Six editor rows and the selected path leave one history row.
        lines[:] = lines[-3:]
        self.key("ctrl", "q")

    def save(self, step, output):
        if output == "No local changes.":
            self.key("ctrl", "s")
            bar = EditorBar(output)
            bar.caret = self.lines[-1].caret
            self.lines[-1] = bar
            self.verify(step+"-unchanged")
            # Only the actual handoff cuts off queued input.
            self.burst("echo old\n", shortcut="q")
            output = "Closed without saving."
        else:
            self.save_and_quit()
        self.lines = self.lines[:-6] + [output, PROMPT]
        self.verify(step)

    def editor_limit(self):
        self.edit("limit-start", "edit limit", "")
        for _ in range(64):
            self.burst("aaaa")
            time.sleep(0.025)
        self.lines[-6:] = editor_rows("a"*256, column=256)
        self.verify("limit-full")
        # The rejected burst must neither move the caret nor return to
        # the shell. Correct a character in the middle and save the line.
        self.key("left")
        self.burst("xabc")
        self.lines[-6:] = editor_rows("a"*256, column=255, status="Line full (256). Edit or split.")
        self.verify("limit-warning")
        self.key("backspace")
        self.type("z")
        self.lines[-6:] = editor_rows("a"*254+"za", column=255)
        self.verify("limit-corrected")
        self.save("limit-save", "saved revision 1 (volatile)")
        self.submit("limit-read", "read limit", *(["a"*44]*5), "a"*34+"za")

    def stalled_reader(self, overflow):
        self.type("test-grid-stall draft\n")
        self.lines = (self.lines[:-1] + [PROMPT + "test-grid-stall draft", "reader paused", "drft"])[-8:]
        caret = (len(self.lines) - 1, 2)
        self.verify("paused", caret=caret)
        # Leave Enter buffered, then fill the terminal's 512 bytes.
        # Four taps per request fit comfortably in the driver ring.
        self.type("\necho stale\n")
        taps = [dict(type="key", data=dict(down=d, key=dict(type="qcode", data="s")))
                for _ in range(4) for d in (True, False)]
        for _ in range(155 if overflow else 128):
            self.execute("input-send-event", events=taps)
            time.sleep(0.014)
        if overflow:
            self.verify("warning", focused=False, lost=True)
            self.type("bad\n")
        else:
            self.hold("b", 0.6)
            self.key("ctrl", "bracket_right")
            self.verify("paused-unfocused", focused=False)
        self.key("ctrl", "bracket_right")
        self.verify("paused-refocused", caret=caret)
        self.key("a")
        self.lines = (self.lines[:-1] + ["draft", PROMPT])[-8:]
        self.verify("resumed")
        self.submit("after-stall", "echo fresh", "fresh")

    def replace_view(self):
        self.type("echo helo")
        self.key("left")
        self.key("left")
        self.key("right")
        self.lines[-1] += "echo helo"
        caret = len(self.lines)-1, len(self.lines[-1])-1
        before = self.verify("cursor", caret=caret)
        self.key("ctrl", "t")
        self.verify("inactive", focused=False)
        self.type("bad\n")
        self.key("ctrl", "bracket_right")
        if self.verify("reattached", caret=caret) != before:
            raise AssertionError("view replacement changed the command or cursor")
        self.type("l\n")
        self.lines[-1] = PROMPT + "echo hello"
        self.lines = (self.lines + ["hello", PROMPT])[-8:]
        self.verify("insert")


def check(name, image, recovery=False):
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        grid.submit("hello", "echo hello", "hello")
        grid.submit("write", "write note first", "saved revision 1 (volatile)")
        grid.replace_view()
        if recovery:
            grid.handoff("restart", "test-grid-fault", "init: shell faulted", BANNER, recovery=True)
            grid.submit("read", "read note", "first")
            grid.submit("launch", "echo alive", "alive")
            grid.submit("authority", "probe", "access checks passed")
            grid.submit("grants", "test-grid-grants",
                        "Workspace unavailable. Check boot image.", "handoff checks passed")
            grid.submit("new-grants", "echo fresh", "fresh")
            grid.handoff("reader", "test-grid-reader", "reader ready", reader="")
            grid.burst("xecho old\n")
            grid.lines = (grid.lines[:-1] + ["x", "Command faulted. Check for changes.",
                                               "Press Ctrl+] to resume input.", PROMPT])[-8:]
            grid.verify("reader-fault", focused=False, lost=True)
            grid.key("ctrl", "bracket_right")
            grid.verify("reader-refocused")
            grid.submit("reader-fresh", "echo alive", "alive")
            grid.stalled_reader(False)
            grid.stalled_reader(True)
            return
        grid.submit("private", "scene", "Unknown command. Type help for a list.")
        grid.submit("private-view", "reader", "Unknown command. Type help for a list.")
        grid.submit("private-keyboard", "keyboard", "Unknown command. Type help for a list.")
        grid.submit("private-input", "input", "Unknown command. Type help for a list.")
        grid.type("xread notex")
        for code in ("home", "delete", "end", "backspace", "ret"):
            grid.key(code)
        grid.lines = (grid.lines[:-1] + [PROMPT + "read note", "first", PROMPT])[-8:]
        grid.verify("edit-command")
        grid.editor_limit()
        grid.edit("edit-start", "edit note", "first")
        for _ in range(5):
            grid.key("delete")
        # Shell recall and completion leave the file editor alone.
        grid.key("tab")
        grid.key("up")
        grid.key("down")
        grid.type("nxw")
        grid.key("left")
        grid.key("backspace")
        grid.type("e\n")
        grid.lines[-6:] = editor_rows("ne\nw", line=1)
        grid.verify("edit-note-split")
        grid.key("backspace")
        grid.key("end")
        grid.key("ret")
        grid.save("edit-note", "saved revision 2 (volatile)")
        grid.submit("reopen", "read note", "new", "")
        grid.handoff("workspace", "workspace .", BANNER)
        grid.key("up")  # No command from the parent belongs to this shell.
        grid.submit("child", "pwd", "@project")
        grid.handoff("nested", "workspace .", BANNER)
        grid.submit("nested-pwd", "pwd", "@project")
        grid.handoff("nested-exit", "exit")
        grid.submit("parent-pwd", "pwd", "@project")
        grid.handoff("exit", "exit", held="a")
        grid.submit("new-press", "echo a", "a")
        grid.submit("resumed-pwd", "pwd", "@home")
        # Neither an output-only command nor an ordinary prompt change
        # ends the shell activation. Deliberate type-ahead must survive.
        grid.type("echo one")
        grid.burst("\necho two\n")
        grid.lines = (grid.lines[:-1] + [PROMPT + "echo one", "one", PROMPT + "echo two", "two", PROMPT])[-8:]
        grid.verify("same-reader")
        # Move back across a soft wrap and insert inside the first row.
        grid.type("echo " + "a"*32)
        for _ in range(3):
            grid.key("left")
        grid.lines = (grid.lines[:-1] + [PROMPT + "echo " + "a"*30, "aa"])[-8:]
        grid.verify("wrapped-cursor", caret=(6, 43))
        grid.type("b\n")
        grid.lines = (grid.lines[:-2] + [PROMPT + "echo " + "a"*29 + "b", "aaa",
                                         "a"*29 + "baaa", PROMPT])[-8:]
        grid.verify("wrapped-insert")
        grid.repeat()


def repeat_samples(frame):
    # The timing reader has only the usual terminal grants. Decode its
    # four numeric rows against the same 13 x 28 font as the pixel checks.
    alphabet = "0123456789 "
    pixels = terminal_grid([alphabet], False)
    width = 13 * 3
    glyphs = {b"".join(row[i*width:(i+1)*width] for _, row in pixels[:28]): c
              for i, c in enumerate(alphabet)}
    for line in range(3, 7):
        scan = pixels[line*28:(line+1)*28]
        text = ""
        for x in range(0, 44*width, width):
            glyph = b"".join(frame[start+x:start+x+width] for start, _ in scan)
            text += glyphs[glyph]
        yield tuple(map(int, text.split()))


def check_queued_release():
    # Sleep in the input service after Backspace goes down. Both releases
    # reach the real keyboard before the overdue timer is serviced.
    image = BUILD / "grid-release.img"
    programs = {p: p for p in ("init", "console", "display", "shell", "keyboard", "grid-view", "echo", "filesystem", "files")}
    make_image(image, {**programs, "grid": "release-grid"})
    with monitor() as (flags, execute), boot("grid-release", image, DEVICES + flags):
        grid = Grid(execute, "grid-release")
        for shift_first in (True, False):
            grid.type("echo abc")
            grid.lines[-1] += "echo abc"
            grid.verify("before")
            grid.edge(True, "shift", "backspace")
            time.sleep(0.08)
            # edge(False, ...) releases keys in reverse order.
            if shift_first:
                grid.edge(False, "backspace", "shift")
            else:
                grid.edge(False, "shift", "backspace")
            time.sleep(1.25)
            grid.lines[-1] = PROMPT + "echo ab"
            grid.verify("released")
            grid.submit("committed", "", "ab")


def check_repeat():
    image = BUILD / "grid-repeat.img"
    programs = {p: p for p in ("init", "console", "display", "grid", "grid-view", "echo", "filesystem", "files")}
    make_image(image, {**programs, "shell": "recovery-shell", "keyboard": "repeat-keyboard"})
    with monitor() as (flags, execute), boot("grid-repeat", image, DEVICES + flags):
        grid = Grid(execute, "grid-repeat")
        grid.type("test-grid-repeat\n")
        grid.lines[-1] += "test-grid-repeat"
        grid.lines += ["hold a and backspace twice", ""]
        grid.verify("start")
        cases = [(key, reports) for reports in (False, True) for key in ("a", "backspace")]
        for i, (key, reports) in enumerate(cases):
            if reports and key == "a":
                grid.key("f1")
            grid.hold(key, 0.91, reports=reports)
            time.sleep(0.36)
            grid.key("ret")
            # Wait for the next cursor before pressing again, so printing
            # a timing row cannot delay the next read. Check all rows once
            # the final screen is available for decoding.
            grid.lines.append(PROMPT if i == len(cases)-1 else "")
            frame = grid.verify("times", first_row=len(grid.lines)-1)
        grid.lines = grid.lines[:3]
        for (key, reports), sample in zip(cases, repeat_samples(frame), strict=True):
            count, delay, last, quiet, shortest, longest = sample
            period = (last - delay) / max(1, count - 2)
            print(f"{key} reports={reports}: {count} edits, delay {delay} us, mean interval "
                  f"{period:.1f} us ({shortest}..{longest}), last {last} us, quiet {quiet} us", flush=True)
            # These are application delivery bounds on TCG. Host tests
            # check the exact service deadlines without scheduling jitter.
            if not (count >= 7 and 420_000 <= delay <= 520_000 and 36_000 <= period <= 44_000
                    and 15_000 <= shortest <= longest <= 70_000
                    and 790_000 <= last <= 980_000 and quiet >= 330_000):
                raise AssertionError(f"unexpected repeat timing for {key} reports={reports}: {sample}")
            grid.lines.append(" ".join(map(str, sample)))
        grid.lines.append(PROMPT)
        grid.verify("measured")
        grid.hold_shortcut()
        grid.key("f1")  # The test driver checks that every report source was exercised.
        grid.submit("after", "echo ok", "ok")


def check_status():
    image = BUILD / "grid-status.img"
    programs = {p: p for p in ("console", "display", "keyboard", "grid-view", "echo", "filesystem", "files", "shell")}
    make_image(image, {**programs, "init": "status-init", "grid": "status-grid"})
    with monitor() as (flags, execute), boot("grid-status", image, DEVICES + flags):
        grid = Grid(execute, "grid-status")
        grid.type("echo dra")
        grid.lines[-1] += "echo dra"
        grid.verify("draft")
        grid.key("ret")
        grid.verify("loss", focused=False, lost=True)
        grid.key("ctrl", "bracket_right")
        grid.verify("restored")
        grid.submit("complete", "ft", "draft")
        grid.type("echo fo\n")
        # The diagnostic changes focus twice and supplies one new 'c'.
        grid.lines[-1] += "echo foc"
        grid.verify("focus")
        grid.submit("focus-fresh", "us", "focus")
        grid.type("echo re\n")
        grid.lines[-1] += "echo re"
        grid.verify("disconnected", focused=False)
        grid.key("ctrl", "bracket_right")
        grid.verify("other-reader")
        # A separate authorized client reads continuously during this
        # interval. Both taps and the shortcut must reach the service.
        grid.key("a")
        time.sleep(0.65)
        grid.key("a")
        grid.key("ctrl", "bracket_right")
        grid.verify("rebound", focused=False, lost=True)
        grid.type("bad\n")
        grid.key("ctrl", "bracket_right")
        grid.verify("authorized")
        grid.submit("fresh", "ady", "ready")


def check_sessions(name, image, recovery=False):
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        lines = [[BANNER, PROMPT], [BANNER, PROMPT]]

        def both(step, active, lost=None):
            grid.verify_pair(step, active, *lines, lost=lost)

        def command(step, slot, text, *output):
            grid.type(text + "\n")
            lines[slot][-1] += text
            lines[slot] = (lines[slot] + [*output, PROMPT])[-8:]
            both(step, slot)

        grid.type("echo left")
        lines[0][-1] += "echo left"
        grid.lines = lines[0]
        grid.verify("draft")
        grid.key("ctrl", "ret")
        both("open", 1)
        command("right", 1, "echo right", "right")
        grid.type("echo secondx")
        lines[1][-1] += "echo secondx"
        both("two-drafts", 1)
        # Cancel the hold during the switch. The trailing key and Enter
        # arrive in that same driver batch, before any new focus grant.
        grid.edge(True, "backspace")
        time.sleep(0.16)
        lines[1][-1] = PROMPT + "echo second"
        switch = [("ctrl", True), ("bracket_right", True), ("bracket_right", False),
                  ("ctrl", False), ("x", True), ("x", False), ("ret", True), ("ret", False)]
        grid.execute("input-send-event", events=[
            dict(type="key", data=dict(down=down, key=dict(type="qcode", data=code)))
            for code, down in switch])
        both("left", 0)
        time.sleep(0.55)
        grid.edge(False, "backspace")
        command("first", 0, "", "left")
        if recovery:
            for slot in (0, 1):
                grid.type("test-grid-fault")
                lines[slot][-1] += "test-grid-fault"
                both(f"fault-{slot}", slot)
                grid.burst("\necho old\n")
                lines[slot] = (lines[slot] + ["init: shell faulted", BANNER, PROMPT])[-8:]
                both(f"restart-{slot}", None, slot)
                grid.type("bad\n")
                grid.key("ctrl", "bracket_right")
                both(f"reactivate-{slot}", slot)
                grid.key("up")  # Replacement shells start with no history.
                command(f"new-{slot}", slot, "echo fresh", "fresh")
                if slot == 0:
                    grid.key("ctrl", "bracket_right")
                    both("sibling", 1)
                    command("preserved", 1, "", "second")
        else:
            grid.key("ctrl", "bracket_right")
            both("back", 1)
            command("second", 1, "", "second")
            # Replacing the second view must not retire the first view's grants.
            grid.key("ctrl", "t")
            both("inactive", None)
            grid.key("ctrl", "bracket_right")
            both("reattached", 1)
            grid.key("up")
            lines[1][-1] += "echo second"
            both("recall-after-view", 1)
            grid.key("ctrl", "bracket_right")
            both("recall-switch", 0)
            grid.key("up")
            lines[0][-1] += "echo left"
            both("private-histories", 0)
            grid.key("ctrl", "bracket_right")
            both("recall-back", 1)
            grid.key("down")
            lines[1][-1] = PROMPT
            command("after-view", 1, "echo view", "view")


def check_independence(image):
    name = "grid-independent"
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        left, right = [BANNER, PROMPT], [BANNER, PROMPT]

        stopped = set()

        def both(step, active, lost=None):
            grid.verify_pair(step, active, left, right, lost=lost, stopped=stopped)

        grid.key("ctrl", "ret")
        both("opened", 1)
        grid.type("test-grid-stall\n")
        right[-1] += "test-grid-stall"
        right += ["reader paused", ""]
        both("paused", 1)
        grid.type("\necho stale\n")
        for _ in range(128):
            grid.burst("ssss")
            time.sleep(0.014)
        grid.key("ctrl", "bracket_right")
        both("switched", 0)
        grid.type("echo early\n")
        left[-1] += "echo early"
        left += ["early", PROMPT]
        both("during-stall", 0)
        right[-1] = PROMPT
        both("resumed", 0)
        grid.type("echo held")
        left[-1] += "echo held"
        both("draft", 0)
        grid.key("ctrl", "bracket_right")
        both("return", 1)
        for attempt in range(4):
            grid.type("test-exit\n")
            right[-1] += "test-exit"
            if attempt < 3:
                right = (right + ["init: shell exited", BANNER, PROMPT])[-8:]
                both(f"retry-{attempt}", None, 1)
                grid.key("ctrl", "bracket_right")
                both(f"ready-{attempt}", 1)
            else:
                right = (right + ["init: shell exited", "init: automatic restarts stopped", ""])[-8:]
                stopped.add(1)
                both("exhausted", 1)
        grid.key("ctrl", "bracket_right")
        both("still-live", 0)
        grid.key("ret")
        left += ["held", PROMPT]
        both("unaffected", 0)
        grid.type("test-grid-fault\n")
        left[-1] += "test-grid-fault"
        left = (left + ["init: shell faulted", BANNER, PROMPT])[-8:]
        both("separate-budget", None, 0)


def check_desktop(pressure=False):
    name = "grid-capacity" if pressure else "grid-desktop"
    image = BUILD / f"{name}.img"
    programs = {p: p for p in ("console", "display", "keyboard", "echo", "filesystem", "files", "grid-view")}
    programs.update(init="init" if pressure else "desktop-init", grid="desktop-grid",
                    shell="gpu-recovery-shell" if pressure else "desktop-shell", park="gpu-recovery-shell")
    make_image(image, programs)
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        if pressure:
            # Exhaust the ordinary pool before the second view even starts.
            grid.submit("pressure", "test-grid-full", "slots full")
        grid.type("echo draft")
        grid.lines[-1] += "echo draft"
        grid.verify("draft")
        left, right = grid.lines, [BANNER, PROMPT]

        def both(step, active, lost=None):
            grid.verify_pair(step, active, left, right, lost=lost)

        grid.key("ctrl", "ret")
        both("opened", 1)
        if pressure:
            grid.type("test-grid-fault\n")
            right[-1] += "test-grid-fault"
            right += ["init: shell faulted", BANNER, PROMPT]
            both("recovered", None, 1)
            grid.key("ctrl", "bracket_right")
            both("reactivated", 1)
            grid.type("sibling")
            right[-1] += "sibling"
        else:
            grid.type("test-grid-away\n")
            right[-1] += "test-grid-away"
            right += ["watching desktop", ""]
        both("ready", 1)
        # Only desktop-grid faults on a second open. The surviving scene
        # keeps the placement. The successor must attach two fresh views.
        grid.key("ctrl", "ret")
        if not pressure:
            right[-1] = "while away"
            right += ["init: shell exited", BANNER, PROMPT]
        both("restored", None)
        grid.type("bad\n")
        grid.key("ctrl", "bracket_right")
        both("refocused", 0)
        if pressure:
            grid.type("x")
            left[-1] += "x"
            both("resumed", 0)
            for attempt in (2, 3):
                grid.key("ctrl", "ret")
                both(f"restored-{attempt}", None)
                grid.key("ctrl", "bracket_right")
                both(f"refocused-{attempt}", 0)
        else:
            grid.key("ret")
            left += ["draft", PROMPT]
            both("running", 0)
            # The supervisor exits after recording a close but before
            # collecting the old reader or changing the two-window scene.
            grid.key("ctrl", "w")
            grid.centered("close-takeover", right, False)
            grid.key("ctrl", "ret")
            both("reattached", None)
            grid.key("ctrl", "bracket_right")
            both("resumed", 0)


def service_image(name, shell, **extra):
    image = BUILD / f"{name}.img"
    programs = {p: p for p in ("init", "console", "display", "keyboard", "echo", "filesystem", "files", "grid-view")}
    make_image(image, {**programs, "shell": shell, "grid": "service-grid", **extra})
    return image


def check_paged_completion():
    name = "grid-paged-completion"
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"volume-0.img"
        devices = prepare_display(folder, image)
        v = append(Volume(disk), "home/b")
        for i in range(239):
            v = append(v, f"home/b/x{i:03d}", b"")
        append(v, "home/b/note", b"found").verify()
        with monitor() as (flags, execute), boot(name, image, devices + flags):
            g = Grid(execute, name)
            # First page suggests x0. Only the full result rules that out.
            g.type("read b/x")
            g.key("tab")
            g.lines[-1] += "read b/x"
            g.lines = (g.lines + ["x000", "x001", "x002", "x003", "...", PROMPT+"read b/x"])[-8:]
            g.verify("all-pages")
            g.burst(["backspace"] + ["z"]*2 + ["tab"]*10 + ["x"])
            g.lines[-1] = PROMPT+"read b/zzx"
            g.verify("typing-after-misses")
            g.burst(["backspace"]*3 + ["n", "e", "left", "tab"])
            g.lines[-1] = PROMPT+"read b/note "
            g.verify("suffix")
            g.submit("matched", "", "found")
            g.submit("listed", "ls b", *[f"x{i:03d}" for i in range(239)], "note")


def check_completion():
    name = "grid-completion"
    with monitor() as (flags, execute), boot(name, BUILD / "zosimos.img", DEVICES + flags):
        grid = Grid(execute, name)

        def tab(step, typed, expected, *choices):
            grid.type(typed)
            grid.lines[-1] += typed
            grid.key("tab")
            if choices:
                grid.lines = (grid.lines + [*choices, PROMPT])[-8:]
            grid.lines[-1] = PROMPT + expected
            grid.verify(step)

        tab("command", "ec", "echo ")
        grid.submit("run", "hello", "hello")
        tab("ambiguous", "e", "e", "echo", "edit")
        tab("narrowed", "c", "echo ")
        tab("literal", "ec", "echo ec")
        grid.submit("literal-run", "", "ec")
        grid.type("ec hi")
        for _ in range(3):
            grid.key("left")
        grid.key("tab")
        grid.lines[-1] += "echo hi"
        grid.verify("middle", caret=(len(grid.lines)-1, len(PROMPT+"echo ")))
        grid.submit("suffix", "", "hi")
        tab("hidden", "ex", "ex")
        grid.submit("private", "", "Unknown command. Type help for a list.")
        tab("topic", "help wr", "help write ")
        grid.submit("show-topic", "", 'write path "text"', "Create or replace a document.")

        saved = "saved revision 1 (volatile)"
        grid.submit("folder", "mkdir docs")
        grid.submit("sibling", "write dog outside", saved)
        grid.submit("alpha", "write docs/alpha first", saved)
        grid.submit("alpine", "write docs/alpine second", saved)
        grid.submit("spaced", 'write "docs/my file" third', saved)
        tab("folder-only", "cd do", "cd docs/")
        grid.submit("change", "")
        # More scans than available handles. An unmatched prefix must
        # leave the line editable and release both directory and cursor.
        grid.type("read z")
        for _ in range(40):
            grid.key("tab")
        grid.key("backspace")
        grid.lines[-1] += "read "
        tab("common", "a", "read alp")
        tab("options", "", "read alp", "alpha", "alpine")
        tab("file", "h", "read alpha ")
        grid.submit("read", "", "first")
        tab("escaped", "read my", r"read my\ file ")
        grid.submit("read-escaped", "", "third")
        tab("quoted", 'read "my', 'read "my file" ')
        grid.submit("read-quoted", "", "third")
        tab("parent", "read ../dog", "read ../dog ")
        grid.submit("read-parent", "", "outside")
        tab("binding", "read @ho", "read @home/")
        tab("absolute", "do", "read @home/do", "docs/", "dog")
        tab("subdir", "c", "read @home/docs/")
        tab("nested-file", "alpi", "read @home/docs/alpine ")
        grid.submit("nested-read", "", "second")
        grid.submit("bind", "bind @mine .")
        grid.submit("roots", "ls @", "@home      @mine", "@documents", "@projects",
                    "@downloads", "@archive", "@temporary")
        tab("alias", "read @mi", "read @mine/")
        grid.submit("alias-read", "alpha", "first")
        grid.submit("limited", "workspace .", BANNER)
        grid.submit("workspace-roots", "ls @", "@project")
        tab("scoped", "read @pro", "read @project/")
        grid.submit("limited-read", "alpha", "first")
        tab("no-home", "read @ho", "read @ho")
        grid.submit("no-root", "me/dog", "not found", "Check names with ls or collections.")
        tab("no-traversal", "read ../do", "read ../do")
        grid.submit("no-escape", "g", "At collection root. Use collections.")
        tab("return", "ex", "exit ")
        grid.submit("resumed", "")
        grid.submit("location", "pwd", "@home/docs")
        # A full alias table must still fit alongside all six roots.
        for alias in ("a", "b", "c", "d", "e"):
            grid.submit("bind-" + alias, "bind @" + alias + " .")
        grid.submit("all-roots", "ls @", "@home      @mine", "@documents @a",
                    "@projects  @b", "@downloads @c", "@archive   @d", "@temporary @e")


def check_history():
    name = "grid-history"
    with monitor() as (flags, execute), boot(name, BUILD / "zosimos.img", DEVICES + flags):
        grid = Grid(execute, name)
        grid.key("up")
        grid.submit("first", "echo one", "one")
        grid.submit("second", "echo two", "two")
        grid.type("echo drft")
        grid.key("left")
        grid.key("left")
        for step, key, text in [("newest", "up", "echo two"), ("oldest", "up", "echo one"),
                                ("bounded", "up", "echo one"), ("newer", "down", "echo two")]:
            grid.key(key)
            grid.lines[-1] = PROMPT + text
            grid.verify(step)
        grid.key("down")
        grid.lines[-1] = PROMPT + "echo drft"
        grid.verify("restore", caret=(len(grid.lines)-1, len(PROMPT+"echo dr")))
        grid.key("a")
        grid.lines[-1] = PROMPT + "echo draft"
        grid.submit("insert", "", "draft")
        grid.key("up")
        grid.lines[-1] = PROMPT + "echo draft"
        grid.submit("edited-recall", "s", "drafts")
        grid.submit("workspace", "workspace .", BANNER)
        grid.key("up")
        grid.submit("inside", "pwd", "@project")
        grid.submit("exit", "exit")
        grid.key("up")
        grid.lines[-1] += "workspace ."
        grid.verify("parent-history")
        grid.key("down")
        grid.lines[-1] = PROMPT
        grid.submit("keys", "help keys", "Left/Right move. Home/End jump.",
                    "Backspace erases left. Delete erases right.",
                    "Up recalls. Down past newest shows draft.",
                    "Tab completes. Enter runs. Ctrl+C stops.",
                    "Ctrl+Enter opens. Ctrl+W closes a window.", "Hold Ctrl and tap ] to switch focus.")
        grid.submit("help-workspace", "workspace .", BANNER)
        grid.submit("help", "help", "help [command]   show usage", "echo [words]     print words",
                    "ls @  collections  storage  bind  workspace", "pwd  cd  ls  mkdir  info  read  write",
                    "edit  copy  move  remove  open", "exit             return to parent shell",
                    "clear  clear screen    help keys  editing")
        grid.submit("help-exit", "help exit", "exit", "Return to the parent shell.")


def check_errors():
    name = "grid-errors"
    with monitor() as (flags, execute), boot(name, BUILD / "zosimos.img", DEVICES + flags):
        grid = Grid(execute, name)
        grid.submit("quote", 'echo "unfinished', 'Close the double quote with ".')
        grid.key("up")
        grid.lines[-1] += 'echo "unfinished'
        grid.submit("corrected", '"', "unfinished")
        grid.submit("empty-name", '""', "Use a command name of 1 to 255 bytes.")
        grid.submit("unknown", "absent extra", "Unknown command. Type help for a list.")
        grid.submit("missing", "read absent", "not found", "Check names with ls or collections.")
        grid.submit("root", "cd ..", "At collection root. Use collections.")
        grid.submit("absolute", "cd /", "Start with @collection or a relative path.")
        grid.submit("empty-path", 'read ""', "Empty path. Supply a name or use .")
        grid.submit("recovered", "echo ready", "ready")


def check_clear():
    name = "grid-clear"
    with monitor() as (flags, execute), boot(name, BUILD / "zosimos.img", DEVICES + flags):
        grid = Grid(execute, name)
        grid.submit("usage", "clear extra", "clear", "Clear this screen. Keep command history.")
        grid.submit("before", "echo keep", "keep")
        grid.type("cl")
        grid.key("tab")
        grid.lines[-1] += "clear "
        grid.verify("completed")
        grid.key("ret")
        grid.lines = [PROMPT]
        grid.verify("cleared")
        grid.key("up")
        grid.key("up")
        grid.lines[-1] += "echo keep"
        grid.verify("recalled")
        grid.submit("again", "", "keep")
        grid.burst("clear\necho x\n")
        grid.lines = [PROMPT + "echo x", "x", PROMPT]
        grid.verify("queued")
        grid.submit("workspace", "workspace .", BANNER)
        grid.type("clear\n")
        grid.lines = [PROMPT]
        grid.verify("nested")
        grid.submit("project", "pwd", "@project")
        grid.submit("parent", "exit")
        left = grid.lines
        grid.key("ctrl", "ret")
        grid.verify_pair("second", 1, left, [BANNER, PROMPT])
        grid.type("clear\n")
        grid.verify_pair("independent", 1, left, [PROMPT])


def check_operation_lifetime():
    name = "grid-operations"
    image = service_image(name, "shell", grid="grid", filesystem="operation-filesystem")
    cancelled = "Command cancelled before launch."
    missing = ("not found", "Check names with ls or collections.")
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)

        def interrupt(operation, command, message, *, editor=False):
            grid.type(command + "\n")
            grid.lines[-1] += command
            grid.lines = (grid.lines + [""])[-8:]
            grid.verify(operation + "-waiting")
            # A short head start lets the provider accept this call. An
            # ordinary return after the eight-second delay cannot pass.
            time.sleep(0.45)
            grid.key("ctrl", "c")
            if not editor:
                grid.lines.pop()
            grid.lines = (grid.lines + [message, PROMPT])[-8:]
            grid.verify(operation + "-cancelled", timeout=3)

        interrupt("before", "write slow after", cancelled)
        # A second request is queued behind the accepted, abandoned Open.
        # Cancel it remotely while the provider still holds the first one.
        grid.type("write queued extra\n")
        grid.lines[-1] += "write queued extra"
        left = (grid.lines + [""])[-8:]
        grid.lines = left
        grid.verify("queued")
        grid.key("ctrl", "ret")
        right = [BANNER, PROMPT]
        grid.verify_pair("second", 1, left, right)
        grid.type("ps\n")
        right[-1] += "ps"
        right += ["ID  State    Program", "2   preparing  write", PROMPT]
        grid.verify_pair("preparing", 1, left, right)
        grid.type("stop 2\n")
        right[-1] += "stop 2"
        right += ["Command stopped. Check for changes.", PROMPT]
        left = (left[:-1] + [cancelled, PROMPT])[-8:]
        grid.verify_pair("withdrawn", 1, left, right)
        grid.key("ctrl", "w")
        grid.centered("closed", left, True)
        grid.submit("live", "echo fresh", "fresh")
        grid.submit("no-write", "read slow", *missing)
        grid.submit("no-queued", "read queued", *missing)

        grid.submit("seed-startup", "write startup before", "saved revision 1 (volatile)")
        interrupt("startup", "edit startup", "Command stopped. Check for changes.", editor=True)
        grid.submit("after-editor", "echo ready", "ready")
        grid.submit("drain-stat", "read startup", "before")
        # An accepted payload chunk alone cannot publish a new name.
        interrupt("staging", "write staging data", "Command stopped. Check for changes.")
        grid.submit("abandoned", "read staging", *missing)
        # The running tool has submitted Commit. Stopping it cannot
        # undo an accepted request or let its late answer reach the shell.
        interrupt("accepted", "write uncertain payload", "Command stopped. Check for changes.")
        grid.submit("accepted-save", "read uncertain", "payload")
        grid.submit("next", "write complete ok", "saved revision 1 (volatile)")
        grid.type("read comp")
        grid.key("tab")
        time.sleep(0.45)
        grid.key("ctrl", "c")
        grid.lines[-1] += "read comp"
        grid.verify("draft-restored", timeout=3)
        grid.submit("draft-usable", "lete", "ok")


DRAFT_NOTICE = "Draft kept. Type edit or edit discard draft"
RECOVERED = "Recovered. ^S Save As  ^Q Quit"


def check_editor_stop():
    name = "grid-editor-stop"
    stopped = "Command stopped. Check for changes."
    with monitor() as (flags, execute), boot(name, BUILD / "zosimos.img", DEVICES + flags):
        grid = Grid(execute, name)
        grid.submit("help", "help", "help [command]   show usage", "echo [words]     print words",
                    "ls @  collections  storage  bind  workspace", "pwd  cd  ls  mkdir  info  read  write",
                    "edit  copy  move  remove  open", "ps  stop ID      shutdown  reboot",
                    "clear  clear screen    help keys  editing")
        grid.submit("invalid", "stop 0", "Use stop ID. Find the ID with ps.")
        grid.submit("write", "write note old", "saved revision 1 (volatile)")
        grid.edit("edit", "edit note", "old")
        grid.type("left")
        left = grid.lines
        left[-6:] = editor_rows("leftold", column=4)
        grid.verify("first")
        grid.key("ctrl", "ret")
        right = [BANNER, PROMPT]
        grid.verify_pair("second", 1, left, right)
        grid.type("edit note\n")
        right[-1] += "edit note"
        right = (right + editor_rows("old"))[-8:]
        grid.verify_pair("editors", 1, left, right)
        grid.type("right")
        right[-6:] = editor_rows("rightold", column=5)
        grid.verify_pair("drafts", 1, left, right)
        # Both editors are waiting for input. Only the focused launch stops.
        grid.key("ctrl", "c")
        right = (right + [stopped, DRAFT_NOTICE, PROMPT])[-8:]
        grid.verify_pair("local", 1, left, right)
        grid.type("ps\n")
        right[-1] += "ps"
        right = (right + ["ID  State    Program", "2   blocked  files", PROMPT])[-8:]
        grid.verify_pair("survivor", 1, left, right)
        grid.type("stop 2\n")
        right[-1] += "stop 2"
        left = (left + [stopped, DRAFT_NOTICE, PROMPT])[-8:]
        right = (right + [stopped, PROMPT])[-8:]
        grid.verify_pair("remote", 1, left, right)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("refocused", 0, left, right)
        grid.type("read note\n")
        left[-1] += "read note"
        grid.verify_pair("unchanged", 0, (left + ["old", PROMPT])[-8:], right)


def check_processes():
    name = "grid-processes"
    image = service_image(name, "gpu-recovery-shell", grid="grid", busy="gpu-recovery-shell", park="gpu-recovery-shell")
    stopped = "Command stopped. Check for changes."
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        grid.submit("empty", "ps", "No running commands.")
        grid.type("busy\n")
        grid.lines[-1] += "busy"
        grid.lines += ["running", ""]
        grid.verify("running")
        grid.burst("echo old\n")
        grid.key("ctrl", "c")
        grid.lines = (grid.lines[:-1] + [stopped, PROMPT])[-8:]
        grid.verify("interrupted")
        grid.submit("fresh", "echo fresh", "fresh")
        grid.submit("workspace", "workspace .", BANNER)
        grid.submit("restricted", "ps", "Process control needs a desktop shell.")
        grid.submit("restricted-stop", "stop 1", "Process control needs a desktop shell.")
        grid.submit("write", "write note old", "saved revision 1 (volatile)")
        grid.edit("edit", "edit note", "old")
        grid.type("draft")
        grid.lines[-6:] = editor_rows("draftold", column=5)
        grid.verify("draft")
        grid.key("ctrl", "c")
        grid.lines = (grid.lines + [stopped, DRAFT_NOTICE, PROMPT])[-8:]
        grid.verify("editor-stopped")
        grid.submit("blocked-exit", "exit", DRAFT_NOTICE)
        grid.submit("discard", "edit discard draft", "Draft discarded.")
        grid.submit("unchanged", "read note", "old")
        grid.submit("parent", "exit")
        grid.type("busy\n")
        grid.lines[-1] += "busy"
        left = (grid.lines + ["running", ""])[-8:]
        grid.lines = left
        grid.verify("running-again")
        grid.key("ctrl", "ret")
        right = [BANNER, PROMPT]
        grid.verify_pair("two", 1, left, right)

        def other(step, command, *output):
            grid.type(command+"\n")
            right[-1] += command
            right[:] = (right + [*output, PROMPT])[-8:]
            grid.verify_pair(step, 1, left, right)

        # IDs include preparation of the workspace and both file opens.
        # A live workspace controller itself is never a stop target.
        other("inspect", "ps", "ID  State    Program", "7   running  busy")
        other("stale", "stop 1", "No such command. Check ps again.")
        other("still-running", "ps", "ID  State    Program", "7   running  busy")
        left[:] = (left[:-1] + [stopped, PROMPT])[-8:]
        other("remote", "stop 7", stopped)
        other("retired", "ps", "No running commands.")
        other("right-alive", "echo ok", "ok")
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("back", 0, left, right)
        grid.type("park\n")
        left[-1] += "park"
        left[:] = (left + [""])[-8:]
        grid.verify_pair("park", 0, left, right)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("inspect-focus", 1, left, right)
        other("blocked", "ps", "ID  State    Program", "9   blocked  park")
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("return", 0, left, right)
        grid.key("ctrl", "c")
        left[:] = (left[:-1] + [stopped, PROMPT])[-8:]
        grid.verify_pair("park-stopped", 0, left, right)
        grid.type("echo ok\n")
        left[-1] += "echo ok"
        grid.verify_pair("left-alive", 0, (left + ["ok", PROMPT])[-8:], right)


def check_jobs():
    name = "grid-jobs"
    with monitor() as (flags, execute), boot(name, BUILD / "zosimos.img", DEVICES + flags):
        grid = Grid(execute, name)
        grid.submit("folder", "mkdir work")
        grid.handoff("workspace", "workspace work . . .", BANNER)
        grid.submit("directory", "mkdir sub")
        grid.submit("inside", "cd sub")
        grid.submit("document", "write note old", "saved revision 1 (volatile)")
        grid.handoff("nested", "workspace .", BANNER)
        grid.edit("editor", "edit note", "old")
        for _ in range(3):
            grid.key("delete")
        grid.type("nw")
        grid.key("left")
        grid.lines[-6:] = editor_rows("nw", column=1)
        before = grid.verify("draft")
        grid.key("ctrl", "t")
        grid.verify("detached", focused=False)
        grid.key("ctrl", "bracket_right")
        if grid.verify("returned") != before:
            raise AssertionError("view replacement changed the nested editor")
        grid.type("e\n")
        grid.lines[-6:] = editor_rows("ne\nw", line=1)
        grid.verify("save-split")
        grid.key("backspace")
        grid.key("end")
        grid.key("ret")
        grid.save("save", "saved revision 2 (volatile)")
        # Each shell must still have its own history and working directory.
        for step, last, path in (("inner", "edit note", "@project"),
                                 ("outer", "workspace .", "@project/sub"),
                                 ("root", "workspace work . . .", "@home")):
            grid.key("up")
            grid.lines[-1] = PROMPT + last
            grid.verify(step + "-history")
            grid.key("down")
            grid.lines[-1] = PROMPT
            grid.submit(step + "-location", "pwd", path)
            if step != "root":
                grid.handoff(step + "-exit", "exit")
        grid.submit("shared-file", "read work/sub/note", "new", "")
        grid.burst("echo a\necho b\n")
        grid.lines = (grid.lines[:-1] + [PROMPT+"echo a", "a", PROMPT+"echo b", "b", PROMPT])[-8:]
        grid.verify("same-activation")
        # Two sessions use the same controller method numbers. Retiring
        # the right workspace must leave the left one able to launch.
        grid.handoff("left-workspace", "workspace work/sub", BANNER)
        grid.type("edit note")
        left = grid.lines
        left[-1] += "edit note"
        grid.verify("left-draft")
        grid.key("ctrl", "ret")
        right = [BANNER, PROMPT]
        grid.verify_pair("second", 1, left, right)
        grid.type("workspace .\n")
        right[-1] += "workspace ."
        right += [BANNER, PROMPT]
        grid.verify_pair("two-workspaces", 1, left, right)
        grid.type("exit\n")
        right[-1] += "exit"
        right += [PROMPT]
        grid.verify_pair("right-return", 1, left, right)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("left-return", 0, left, right)
        grid.key("ret")
        left = (left + editor_rows("new\n"))[-8:]
        grid.verify_pair("left-editor", 0, left, right)
        grid.key("ctrl", "q")
        grid.verify_pair("left-resume", 0, left[:-6]+["Closed without saving.", PROMPT], right)


def check_command_output():
    name = "grid-command-output"
    image = service_image(name, "shell", grid="grid", workspace="recovery-shell", late="recovery-shell")
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        grid.submit("workspace", "workspace .", BANNER)
        grid.submit("return", "test-writer", "writer ready")
        grid.type("echo left")
        grid.lines[-1] += "echo left"
        grid.verify("draft")
        time.sleep(1.3)
        grid.key("x")
        grid.lines[-1] += "x"
        grid.verify("late")
        grid.submit("submitted", "", "leftx")
        # The helper checks both output copies and its old job grants.
        grid.submit("proof", "cd closed")
        grid.submit("location", "pwd", "@home/closed")


def recovery_panel(x, *, session=None):
    # Inspect every pixel, including the old text, border and cursor.
    font = Path("user/console/ascii.bin").read_bytes()
    bg, amber, white = (14, 21, 32), (255, 180, 72), (224, 234, 245)
    pixels = bytearray(bytes(bg) * (660*344))
    pixels[:660*2*3] = bytes(amber) * (660*2)
    lines = (("Terminal view unavailable", "Your session is still running.", "Ctrl+T to retry") if session is None
             else ("Terminal session ended", "Unsaved changes may have been lost.", f"Ctrl+{session} to start fresh"))
    for y, text, ink in zip((106, 150, 210), lines, (amber, white, white)):
        colors = [bytes(b+(c-b)*a//255 for b, c in zip(bg, ink)) for a in range(256)]
        for row in range(28):
            for i, char in enumerate(text):
                mask = ((ord(char)-32)*28+row)*13
                at = ((y+row)*660+(660-len(text)*13)//2+i*13)*3
                pixels[at:at+39] = b"".join(colors[a] for a in font[mask:mask+13])
    return [(((368+y)*1920+x)*3, pixels[y*1980:(y+1)*1980]) for y in range(344)]


def check_view_budget():
    name = "grid-view-budget"
    image = service_image(name, "shell", grid="grid", **{"grid-view": "fault-view"})
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        left, right = [BANNER, PROMPT+"echo left"], [BANNER, PROMPT+"echo right"]
        grid.type("echo left")
        grid.centered("draft", left, True)
        grid.key("ctrl", "ret")
        grid.verify_pair("open", 1, left, [BANNER, PROMPT])
        grid.type("echo right")
        grid.verify_pair("drafts", 1, left, right)
        panel = recovery_panel(990)

        def failed(step, focused):
            other = terminal_grid(left, focused, area=(270, 368, 660, 344))
            return grid.verify_pixels(step, panel + other)

        for n in range(3):
            grid.key("ctrl", "t")
            grid.verify_pair(f"retry-{n}", None, left, right)
            grid.key("ctrl", "bracket_right")
            grid.verify_pair(f"selected-{n}", 1, left, right)
        grid.key("ctrl", "t")
        failed("exhausted", False)
        grid.type("bad\n")
        grid.key("ctrl", "bracket_right")
        failed("healthy", True)
        grid.key("ret")
        left += ["left", PROMPT]
        failed("submitted", True)
        # Move the panel twice without binding another renderer to it.
        grid.key("ctrl", "w")
        grid.verify_pixels("solo", recovery_panel(630))
        grid.key("ctrl", "ret")
        failed("paired", False)
        grid.key("ctrl", "bracket_right")
        failed("healthy-again", True)
        grid.key("ctrl", "t")
        grid.verify_pair("manual", 0, left, right)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("resumed", 1, left, right)
        grid.key("ctrl", "t")
        failed("still-exhausted", False)
        grid.key("ctrl", "t")
        grid.verify_pair("inactive", None, left, right)
        grid.type("bad\n")
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("right", 1, left, right)
        grid.key("ret")
        right += ["right", PROMPT]
        grid.verify_pair("both", 1, left, right)


def check_background_failure():
    name = "grid-background-failure"
    image = service_image(name, "shell", grid="budget-grid", **{"grid-view": "fault-view"})
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        left, right = [BANNER, PROMPT+"echo left"], [BANNER, PROMPT]
        grid.type("echo left")
        grid.centered("draft", left, True)
        grid.key("ctrl", "ret")
        grid.verify_pair("right", 1, left, right)
        # No further shortcut until the fourth background crash. The
        # right reader must accept new input throughout the replacements.
        grid.type("echo right")
        right[-1] += "echo right"
        panel = recovery_panel(270)

        def failed(step, active):
            other = terminal_grid(right, active, area=(990, 368, 660, 344))
            return grid.verify_pixels(step, panel + other)

        failed("background", True)
        # On the first desktop the retry lacks its required snapshot
        # name. The reader exits before it can pull its paint grant.
        grid.key("ctrl", "t")
        time.sleep(0.3)
        grid.key("ret")
        right += ["right", PROMPT]
        failed("registration", True)
        for service in ("desktop", "scene"):
            grid.key("ctrl", "ret")
            failed(service+"-restored", False)
            grid.type("bad\n")
            grid.key("ctrl", "bracket_right")
            failed(service+"-healthy", True)
        grid.key("ctrl", "t")
        grid.verify_pair("retried", 1, left, right)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("focused", 0, left, right)
        grid.key("ret")
        left += ["left", PROMPT]
        grid.verify_pair("recovered", 0, left, right)
        # The exhausted budget survives takeover and a successful retry.
        grid.key("ctrl", "t")
        failed("no-refill", False)
        for n in range(4):
            grid.key("ctrl", "bracket_right")
            failed(f"right-{n}", True)
            # This fixture turns Ctrl+W into a fault of the healthy
            # renderer so we can exercise the second budget in isolation.
            grid.key("ctrl", "w")
            if n < 3:
                failed(f"independent-{n}", False)
        both = panel + recovery_panel(990)
        grid.verify_pixels("both-down", both)
        grid.key("ctrl", "t")
        time.sleep(0.3)
        grid.verify_pixels("right-retry-failed", both)
        grid.key("ctrl", "t")
        grid.verify_pixels("left-retried", terminal_grid(left, False, area=(270, 368, 660, 344))
                           + recovery_panel(990))
        grid.key("ctrl", "t")
        grid.verify_pair("restored", None, left, right)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("fresh", 1, left, right)


def check_stalled_view(name="grid-stalled-view", image=None):
    if image is None:
        image = service_image(name, "shell", grid="grid", **{"grid-view": "stalled-view"})
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        left, right = grid.lines, [BANNER, PROMPT]
        grid.key("ctrl", "ret")
        grid.verify_pair("opened", 1, left, right)

        def use_left(step):
            start = time.monotonic()
            grid.key("ctrl", "bracket_right")
            grid.verify_pair(step+"-left", 0, left, right, timeout=2)
            switched = time.monotonic() - start
            grid.type("echo ready\n")
            left[-1] += "echo ready"
            left.extend(["ready", PROMPT])
            grid.verify_pair(step+"-echo", 0, left, right, timeout=2)
            elapsed = time.monotonic() - start
            print(f"{step}: left selected in {switched:.3f}s, echo completed in {elapsed:.3f}s")
            if elapsed >= 3:
                raise AssertionError("healthy window waited for the delayed renderer")

        # The old renderer is asleep for five seconds after activation.
        use_left("old-stalled")
        time.sleep(5)
        # Delay a tagged frame before submission. The compositor must
        # discard early Enter and retire that selection during the switch.
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("waiting", None, left, right, waiting=1, timeout=3)
        grid.type("bad\n")
        use_left("new-stalled")
        time.sleep(5)
        grid.verify_pair("late", 0, left, right)
        grid.type("draft")
        left[-1] += "draft"
        grid.verify_pair("still-left", 0, left, right)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("recovered", 1, left, right)
        # Close during another five-second sleep and immediately reopen.
        # The old task keeps its reserved slot until collection.
        start = time.monotonic()
        grid.key("ctrl", "w")
        grid.centered("closed", left, True)
        if time.monotonic()-start >= 3:
            raise AssertionError("close waited for the stalled view")
        grid.key("ctrl", "ret")
        grid.verify_pair("reopened", None, left, right)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("right-again", 1, left, right)
        # The new renderer sleeps on its first activation as well.
        # Queue a reopen for the right slot, then close the left slot.
        grid.key("ctrl", "w")
        grid.centered("closed-again", left, True)
        grid.key("ctrl", "ret")
        grid.key("ctrl", "bracket_right")
        grid.centered("left-only", left, True)
        grid.key("ctrl", "w")
        grid.verify_pixels("empty", [(0, empty_desktop())])
        grid.centered("right-only", right, False)
        grid.key("ctrl", "bracket_right")
        grid.centered("right-restored", right, True)
        grid.submit("fresh", "echo right", "right")


def check_focus_commit(name="grid-focus", *, image=None):
    image = image or service_image(name, "shell", grid="focus-grid")
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        left, right = [BANNER, PROMPT+"echo left"], [BANNER, PROMPT+"echo right"]
        grid.type("echo left")
        grid.centered("draft", left, True)
        grid.key("ctrl", "ret")
        grid.verify_pair("opened", 1, left, [BANNER, PROMPT])
        grid.type("echo right")
        for case, key in (("success", "bracket_right"), ("view", "t"), ("scene", "ret"), ("input", "i")):
            grid.verify_pair(case+"-right", 1, left, right)
            grid.key("ctrl", "bracket_right")
            # The diagnostic desktop waits after an ordinary repaint of
            # the selected view. No timing assumption releases this gate.
            grid.verify_pair(case+"-pending", None, left, right, lost=0)
            grid.type("\nx")
            grid.verify_pair(case+"-ignored", None, left, right, lost=0)
            grid.key("ctrl", key)
            if case != "success":
                grid.verify_pair(case+"-inactive", None, left, right)
                grid.type("bad\n")
                grid.key("ctrl", "bracket_right")
            grid.verify_pair(case+"-left", 0, left, right)
            grid.key("x")
            left[-1] += "x"
            grid.verify_pair(case+"-fresh", 0, left, right)
            grid.key("backspace")
            left[-1] = left[-1][:-1]
            if case != "input":
                grid.key("ctrl", "bracket_right")
        grid.key("ret")
        left += ["left", PROMPT]
        grid.verify_pair("submitted", 0, left, right)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("sibling", 1, left, right)
        grid.key("ret")
        right += ["right", PROMPT]
        grid.verify_pair("both", 1, left, right)


def check_services(name="grid-services", *, image=None):
    # Ctrl+Enter with both windows open faults the scene after its first
    # unpublished paint. Ctrl+I faults the input provider itself.
    image = image or service_image(name, "recovery-shell")
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        grid.submit("write", "write note first", "saved revision 1 (volatile)")
        grid.edit("edit", "edit note", "first")
        for _ in range(5):
            grid.key("delete")
        grid.type("drft")
        grid.key("left")
        grid.key("left")
        left, right = grid.lines, [BANNER, PROMPT]
        left[-6:] = editor_rows("drft", column=2)

        def both(step, active, caret=None):
            return grid.verify_pair(step, active, left, right, caret=caret)

        grid.key("ctrl", "ret")
        both("open", 1)
        grid.type("test-grid-stall draft\n")
        right[-1] += "test-grid-stall draft"
        right += ["reader paused", "drft"]
        before = both("paused", 1, (3, 2))
        # Leave Enter in the paused terminal. Its next read must see
        # exactly 'a' even if the physical key outlives the old scene.
        grid.burst("\necho stale\n", held="b")
        time.sleep(0.12)
        grid.key("ctrl", "ret")
        both("scene-rebuilt", None)
        grid.type("no\n")
        grid.key("ctrl", "bracket_right")
        if both("resumed", 1, (3, 2)) != before:
            raise AssertionError("recovered scene differs from the last complete frame")
        time.sleep(0.55)
        grid.edge(False, "b")
        grid.key("a")
        right[-1] = "draft"
        right += [PROMPT]
        both("fresh-read", 1)
        grid.type("echo right")
        right[-1] += "echo right"
        both("right-draft", 1)
        grid.key("ctrl", "bracket_right")
        cursor = editor_caret(left)
        before = both("editor", 0, cursor)
        # A close belongs to the window, even in a live foreground editor.
        grid.key("ctrl", "w")
        grid.centered("editor-closed", right, True)
        grid.key("ctrl", "ret")
        both("editor-reattached", None)
        grid.type("bad\n")
        grid.key("ctrl", "bracket_right")
        if both("editor-refocused", 0, cursor) != before:
            raise AssertionError("closing the editor changed its draft or caret")
        # The second and third scene faults also lose the desktop,
        # once with both service exits pending and once just after
        # the compositor replacement has consumed its report.
        for step, key in (("input", "i"), ("pending", "ret"), ("acknowledged", "ret")):
            grid.key("ctrl", key)
            both(step, None)
            grid.type("bad\n")
            grid.key("ctrl", "bracket_right")
            if both(step + "-again", 0, cursor) != before:
                raise AssertionError(f"{step} changed a draft, caret or background pixel")
        grid.type("a\n")
        left[-6:] = editor_rows("dra\nft", line=1)
        both("edited", 0)
        grid.key("backspace")
        grid.key("end")
        grid.key("ret")
        grid.save_and_quit()
        left = left[:-6] + ["saved revision 2 (volatile)", PROMPT]
        both("saved", 0)
        grid.key("ctrl", "bracket_right")
        both("sibling", 1)
        grid.key("ret")
        right += ["right", PROMPT]
        both("submitted", 1)
        grid.type("read note\n")
        right[-1] += "read note"
        right = (right + ["draft", "", PROMPT])[-8:]
        both("read-back", 1)


def check_persistent_grid():
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image = folder / "grid.img"
        devices = prepare_display(folder, image)
        disk = folder / "volume-0.img"
        missing = ("not found", "Check names with ls or collections.")
        durable = "saved revision 1 (durable)"
        with monitor() as (flags, execute), boot("grid-save", image, devices + flags):
            g = Grid(execute, "grid-save")
            g.submit("echo", "echo hello", "hello")
            g.submit("project", "mkdir @projects/demo")
            g.submit("enter", "cd @projects/demo")
            g.submit("save", "write note first", durable)
            g.submit("scratch", "write @temporary/tmp temp", "saved revision 1 (volatile)")
            g.edit("edit", "edit note", "first")
            g.key("end")
            g.type(" second")
            g.lines[-6:] = editor_rows("first second", column=12)
            g.verify("appended")
            g.save("saved", "saved revision 2 (durable)")
            g.submit("copy", "copy note spare")
            g.submit("rename", "move spare other")
            g.edit("left", "edit other", "first second")
            left, right = g.lines, [BANNER, PROMPT]
            g.key("ctrl", "ret")
            g.verify_pair("pair", 1, left, right)
            # A live editor plus the disk driver used to exhaust init's
            # handles when preparing the other terminal's first command.
            command = "open @projects/demo/note with files"
            g.type(command + "\n")
            right[-1] += command
            right.extend(["first second", PROMPT])
            g.verify_pair("right", 1, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("left-focused", 0, left, right)
            g.key("end")
            g.type(" file")
            g.save_and_quit()
            left = left[:-6] + ["saved revision 2 (durable)", PROMPT]
            g.verify_pair("second-document", 0, left, right)
            g.type("read other\n")
            left[-1] += "read other"
            left.extend(["first second file", PROMPT])
            g.verify_pair("left-only", 0, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("right-focused", 1, left, right)
            g.type("echo right\n")
            right[-1] += "echo right"
            right.extend(["right", PROMPT])
            g.verify_pair("right-only", 1, left, right)
        # Cold boot the same image and data drive, without re-provisioning.
        with monitor() as (flags, execute), boot("grid-reopen", image, devices + flags):
            g = Grid(execute, "grid-reopen")
            g.submit("enter", "cd @projects/demo")
            g.submit("list", "ls", "note", "other")
            g.submit("note", "read note", "first second")
            g.submit("other", "read other", "first second file")
            g.submit("scratch", "read @temporary/tmp", *missing)
            g.submit("remove", "remove other")
            g.submit("gone", "read other", *missing)
        volume = Volume(disk)
        volume.verify()
        assert volume.read("projects/demo/note") == b"first second"
        assert "projects/demo/other" not in volume.paths
        offline = folder / "offline.img"
        disk.rename(offline)
        detached = prepare_display(folder, image)
        assert not disk.exists()
        with monitor() as (flags, execute), boot("grid-offline", image, detached + flags):
            g = Grid(execute, "grid-offline")
            g.submit("unavailable", "write @projects/note risky", "provider unavailable",
                     "Check available volumes with storage.")
            g.submit("temporary", "write @temporary/note safe", "saved revision 1 (volatile)")
            g.submit("read", "read @temporary/note", "safe")
        assert Volume(offline).read("projects/demo/note") == b"first second"

        # A separate volume with exactly two payload pages. Replacement
        # cannot overwrite the current revision to make room for staging.
        tiny = folder / "tiny.img"
        identity = create(tiny, blocks=DATA + 2)
        state = dict(disks=[dict(id=identity, name=tiny.name, kind="virtio", serial=new_serial())],
                     bindings=dict.fromkeys(NAMES, identity))
        attached = DEVICES + prepare(folder, state, image, GRID_APPS)
        with monitor() as (flags, execute), boot("grid-full", image, attached + flags):
            g = Grid(execute, "grid-full")
            g.submit("seed", "write note original", durable)
            g.submit("fill", "write spare other", durable)
            g.submit("full", "write note replacement", "capacity exhausted", "Check size limits and free space.")
            g.submit("retained", "read note", "original")
            g.edit("editor", "edit note", "original")
            g.type("draft ")
            g.key("ctrl", "s")
            left = g.lines
            left[-6:] = editor_rows("draft original", column=6, status="No space. Ctrl+K saves elsewhere.")
            g.verify("retryable")
            g.key("ctrl", "ret")
            right = [BANNER, PROMPT]
            g.verify_pair("pair", 1, left, right)
            g.type("read note\n")
            right[-1] += "read note"
            right.extend(["original", PROMPT])
            g.verify_pair("still-durable", 1, left, right)
            g.type("remove spare\n")
            right[-1] += "remove spare"
            right.append(PROMPT)
            g.verify_pair("freed", 1, left, right)
            g.key("ctrl", "w")
            g.centered("closed", left, True)
            g.save("retry", "saved revision 2 (durable)")
            g.submit("saved", "read note", "draft original")
        assert Volume(tiny).read("home/note") == b"draft original"


def check_document_edits():
    # Preserve the selected revision across multiple Read replies, mixed
    # line endings, literal command text and an unterminated final line.
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"volume-0.img"
        devices = prepare_display(folder, image)
        data = "first\r\n.save\nthird\r\nfourth\nfifth\r\nsixth\n" + "a"*250 + "\n" + "b"*240
        text = data.replace("\r\n", "\n")
        v = append(Volume(disk), "home/note", data.encode())
        v = append(v, "home/binary", b"abc\x00xyz")
        v = append(v, "home/wide", b"a"*257)
        append(v, "home/huge", b"\n"*4097)
        name = "grid-document-edits"
        with monitor() as (flags, execute), boot(name, image, devices + flags):
            g = Grid(execute, name)
            for shortcut in "qrs":
                g.key("ctrl", shortcut)
            g.submit("usage", "help edit", "edit path   edit alone recovers a draft",
                     "Arrows move. Enter splits. Del joins.", "Ctrl+S saves and keeps editing.",
                     "Ctrl+Shift+S or Ctrl+K saves a new copy.", "Ctrl+R reloads. Ctrl+Q for quit options.",
                     "edit discard draft   forget a stopped edit")
            g.submit("binary", "edit binary", "Cannot edit. Use ASCII text and LF or CRLF.")
            g.submit("wide", "edit wide", "Cannot edit. A line exceeds 256 characters.")
            g.submit("huge", "edit huge", "Cannot edit. Document exceeds 4096 bytes.")
            g.edit("unchanged", "edit note", text)
            g.save("no-revision", "No local changes.")
            g.edit("mixed", "edit note", text)
            for _ in range(3):
                g.key("down")
            g.key("end")
            g.key("left")
            g.type("x")
            text = text.replace("fourth", "fourtxh")
            g.lines[-6:] = editor_rows(text, line=3, column=6)
            g.verify("middle")
            g.save("stored", "saved revision 2 (durable)")
            g.edit("reopen", "edit note", text)
            g.type(".save\n.reload\n.discard")
            draft = ".save\n.reload\n.discard" + text
            g.key("ctrl", "q")
            g.lines[-6:] = editor_rows(draft, 2, 8, "^S Save & quit ^Q Discard Esc Cancel")
            g.verify("confirm")
            g.key("ctrl", "q")
            g.lines = g.lines[:-6] + ["Closed without saving.", PROMPT]
            g.verify("discarded")
            g.submit("create", "write shared old", "saved revision 1 (durable)")
            g.edit("concurrent", "edit shared", "old")
            g.type("my ")
            left, right = g.lines, [BANNER, PROMPT]
            left[-6:] = editor_rows("my old", column=3)
            g.key("ctrl", "ret")
            g.verify_pair("pair", 1, left, right)
            g.type("write shared other\n")
            right[-1] += "write shared other"
            right.extend(["saved revision 2 (durable)", PROMPT])
            g.verify_pair("other", 1, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("back", 0, left, right)
            g.save_and_quit()
            left[-6:] = editor_rows("my old", 0, 3, "Conflict. ^K Save As or ^R Load.")
            g.verify_pair("conflict", 0, left, right)
            g.key("ctrl", "r")
            left[-6:] = editor_rows("my old", 0, 3, "Ctrl+R again to replace draft.")
            g.verify_pair("protected", 0, left, right)
            g.key("ctrl", "r")
            left[-6:] = editor_rows("other")
            g.verify_pair("reloaded", 0, left, right)
            g.key("end")
            g.type(" edit")
            g.save_and_quit()
            left = left[:-6] + ["saved revision 3 (durable)", PROMPT]
            g.verify_pair("saved", 0, left, right)
        v = Volume(disk)
        v.verify()
        assert v.read("home/shared") == b"other edit"
        assert v.read("home/note") == data.replace("fourth", "fourtxh").encode()
        assert v.read("home/binary") == b"abc\x00xyz"
        assert v.read("home/wide") == b"a"*257
        assert v.read("home/huge") == b"\n"*4097


def check_working_directory():
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image = folder / "grid.img"
        devices = prepare_display(folder, image)
        name = "grid-directory"
        saved = "saved revision 1 (durable)"
        with monitor() as (flags, execute), boot(name, image, devices + flags):
            g = Grid(execute, name)
            g.submit("dir", "mkdir work")
            g.submit("child", "mkdir work/sub")
            g.submit("enter", "cd work")
            left, right = g.lines, [BANNER, PROMPT]
            g.key("ctrl", "ret")
            g.verify_pair("two", 1, left, right)

            def command(i, step, cmd, *output, complete=None):
                pane = (left, right)[i]
                g.type(cmd)
                if complete:
                    g.key("tab")
                g.key("ret")
                pane[-1] += complete or cmd
                pane[:] = (pane + [*output, PROMPT])[-8:]
                g.verify_pair(step, i, left, right)

            command(1, "rename", "move work old")
            command(1, "new", "mkdir work")
            command(1, "newsub", "mkdir work/sub")
            g.key("ctrl", "bracket_right")
            g.verify_pair("back", 0, left, right)
            command(0, "pwd", "pwd", "@home/old")
            command(0, "top", "write top orig", saved)
            command(0, "nested", "write sub/note nested", saved)
            command(0, "absolute", "write @home/work/abs named", saved)
            command(0, "complete", "read sub/no", "nested", complete="read sub/note ")
            command(0, "named-complete", "read @home/work/ab", "named", complete="read @home/work/abs ")
            command(0, "copy", "copy sub/note @home/work/other")
            command(0, "move", "move top @home/old/same")
            command(0, "ancestor", "cd sub")
            command(0, "renamed-parent", "pwd", "@home/old/sub")
            command(0, "up", "cd ..")
            command(0, "same", "read same", "orig")
            command(0, "empty", "mkdir empty")
            command(0, "enter-empty", "cd empty")
            g.key("ctrl", "bracket_right")
            g.verify_pair("other", 1, left, right)
            command(1, "remove", "remove old/empty")
            command(1, "replace", "mkdir old/empty")
            g.key("ctrl", "bracket_right")
            g.verify_pair("stale", 0, left, right)
            lost = ("Directory or provider unavailable.", "Use collections, then cd @name.")
            command(0, "gone", "pwd", *lost)
            command(0, "blocked", "write wrong stale", *lost)
            command(0, "no-parent", "cd ..", *lost)
            command(0, "reselect", "cd @home/old/empty")
            command(0, "fresh", "write right fresh", saved)
        v = Volume(folder / "volume-0.img")
        v.verify()
        assert v.read("home/old/same") == b"orig" and "home/old/top" not in v.paths
        assert v.read("home/old/sub/note") == v.read("home/work/other") == b"nested"
        assert v.read("home/work/abs") == b"named" and "home/old/abs" not in v.paths
        assert v.read("home/old/empty/right") == b"fresh"
        assert "home/old/empty/wrong" not in v.paths and "home/work/sub/note" not in v.paths


def picker_rows(suggestion):
    return ["Save As  Type to replace  Enter OK  Esc back", ">" + suggestion]


def slow_data_disk(devices):
    # Exercise the delayed progress frame without delaying boot or input.
    disk, = [arg for arg in devices if arg.startswith("if=none,") and "id=data0," in arg]
    return [arg + ",throttling.iops-write=30" if arg == disk else arg for arg in devices]


def check_save_as(*, slow=False):
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"volume-0.img"
        devices = prepare_display(folder, image)
        if slow:
            devices = slow_data_disk(devices)
        initial = append(Volume(disk), "home/note.txt", b"old")
        name = "grid-save-as"
        saved = "saved revision 1 (durable)"
        with monitor() as (flags, execute), boot(name, image, devices + flags):
            g = Grid(execute, name)
            # Keep room for the picker name and all six progress rows.
            g.clear("before-copy")
            g.edit("open", "edit note.txt", "old")
            g.type("my ")
            g.burst("wrong\n", shortcut="k")
            g.lines[-6:] = picker_rows("note-copy.txt")
            g.verify("fresh-picker")
            g.burst("\x1bwrong\n")
            g.lines[-2:] = editor_rows("my old", column=3, status="Save As cancelled. Draft kept.")
            g.verify("fresh-editor")
            left, right = g.lines, [BANNER, PROMPT]
            g.key("ctrl", "ret")
            g.verify_pair("pair", 1, left, right)
            for step, cmd, out in [("remove", "remove note.txt", []),
                                   ("reuse", "write note.txt winner", [saved])]:
                g.type(cmd+"\n")
                right[-1] += cmd
                right.extend(out+[PROMPT])
                g.verify_pair(step, 1, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("back", 0, left, right)
            g.key("ctrl", "s")
            left[-6:] = editor_rows("my old", column=3, status="Document lost. Ctrl+K Save As.")
            g.verify_pair("lost", 0, left, right)
            g.key("ctrl", "shift", "s")
            left[-6:] = picker_rows("note-copy.txt")
            g.verify_pair("select", 0, left, right)
            g.type("note.txt\n")
            left[-2:] = editor_rows("my old", column=3, status="Name taken. Ctrl+K for another.")
            g.verify_pair("protected", 0, left, right)
            g.key("ctrl", "k")
            left[-6:] = picker_rows("note-copy.txt")
            g.verify_pair("again", 0, left, right)
            g.burst("\nwrong\n")
            g.quit_copy("note-copy.txt", left, "note-copy.txt", "my old", 3, pane=0)
            left[-2:] = ["Save As > note-copy.txt", saved, PROMPT]
            g.verify_pair("rescued", 0, left, right)
        v = Volume(disk)
        v.verify()
        assert v.paths["home/note.txt"] != initial.paths["home/note.txt"]
        assert v.read("home/note.txt") == b"winner"
        assert v.read("home/note-copy.txt") == b"my old"
        assert "home/wrong" not in v.paths


def check_workspace_save_as():
    name = "grid-workspace-save-as"
    saved = "saved revision 1 (volatile)"
    with monitor() as (flags, execute), boot(name, BUILD/"zosimos.img", DEVICES + flags):
        g = Grid(execute, name)
        g.submit("project", "mkdir project")
        g.submit("seed", "write project/note old", saved)
        g.handoff("workspace", "workspace . . . .", BANNER)
        # Use all four roots and six aliases, plus a separate working
        # directory. Resolving a child still needs a request and reply slot.
        g.submit("inside", "cd project")
        for key in "abcdef":
            g.submit("alias-"+key, "bind @"+key+" .")
        g.edit("open", "edit note", "old")
        g.type("my ")
        for step, path, error in [
            ("unbound", "@home/escape", "Folder missing. Ctrl+K Save As."),
            ("readonly", "@source/project/escape", "Access denied. Ctrl+K Save As."),
            ("invalid", "folder/", "Invalid path. Ctrl+K to try again."),
        ]:
            g.key("ctrl", "k")
            g.lines[-6:] = picker_rows("note-copy")
            g.verify(step+"-pick")
            g.type(path+"\n")
            g.lines[-2:] = editor_rows("my old", column=3, status=error)
            g.verify(step)
        g.key("ctrl", "k")
        g.lines[-6:] = picker_rows("note-copy")
        g.verify("output")
        g.type("@output/project/my copy\n")
        g.quit_copy("my-copy", g.lines, "@output/project/my copy", "my old", 3, volatile=True)
        g.lines[-2:] = ["Save As > @output/project/my copy", saved, PROMPT]
        g.verify("copy")
        g.submit("read", 'read "@output/project/my copy"', "my old")
        g.submit("unchanged", "read note", "old")
        g.edit("stop", "edit abandoned", "")
        g.type("discard")
        g.key("ctrl", "k")
        g.lines[-6:] = picker_rows("abandoned-copy")
        g.verify("choosing")
        g.key("ctrl", "c")
        g.lines[-2:] = ["", "Command stopped. Check for changes.", DRAFT_NOTICE, PROMPT]
        g.verify("stopped")
        g.submit("discard", "edit discard draft", "Draft discarded.")
        g.submit("absent", "read abandoned-copy", "not found", "Check names with ls or collections.")
        g.edit("again", "edit note", "old")
        g.save("recovered", "No local changes.")


def check_live_save(copy=False):
    name = "grid-live-copy" if copy else "grid-live-save"
    image = service_image(name, "shell", grid="grid", filesystem="operation-filesystem")
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        g = Grid(execute, name)
        g.edit("edit", "edit scratch" if copy else "edit uncertain", "")
        g.type("mine")
        g.lines[-6:] = editor_rows("mine", column=4)
        g.verify("draft")
        if copy:
            g.key("ctrl", "k")
            g.lines[-6:] = picker_rows("scratch-copy")
            g.verify("chooser")
            g.type("uncertain")
            start = time.monotonic()
            g.burst("\nwrong\n")
            g.lines = (g.lines[:-2] + ["Save As > uncertain"] + [""]*6)[-8:]
        else:
            start = time.monotonic()
            g.key("ctrl", "s")
        progress = "Saving copy... You can keep editing." if copy else "Saving... You can keep editing."
        g.lines[-6:] = editor_rows("mine", column=4, status=progress)
        g.verify("pending", timeout=2)
        shown = time.monotonic()-start
        time.sleep(max(0, 0.75-shown))
        g.key("left")
        g.type("x")
        g.lines[-6:] = editor_rows("minxe", column=4, status=progress)
        g.verify("edited", timeout=2)
        edited = time.monotonic()-start
        for key in "skrq":
            g.key("ctrl", key)
            message = "Already saving. Keep editing." if key in "sk" else "Saving... Wait to quit or reload."
            g.lines[-6:] = editor_rows("minxe", column=4, status=message)
            g.verify("blocked-"+key, timeout=2)
        left, right = g.lines, [BANNER, PROMPT]
        g.key("ctrl", "ret")
        g.verify_pair("second", 1, left, right)
        g.type("echo ready\n")
        right[-1] += "echo ready"
        right.extend(["ready", PROMPT])
        g.verify_pair("live", 1, left, right)
        other = time.monotonic()-start
        message = "Copy r1 volatile. Unsaved edits." if copy else "Saved r1 volatile. Unsaved edits."
        left[-6:] = editor_rows("minxe", column=4, status=message)
        g.verify_pair("done", 1, left, right)
        print(f"{name} progress {shown:.3f}s, edit {edited:.3f}s, echo {other:.3f}s, "
              f"commit {time.monotonic()-start:.3f}s")
        g.type("read uncertain\n")
        right[-1] += "read uncertain"
        right.extend(["mine", PROMPT])
        g.verify_pair("snapshot", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("back", 0, left, right)
        g.save_and_quit()
        left[-6:] = ["saved revision 2 (volatile)", PROMPT]
        g.verify_pair("stored", 0, left, right)
        g.type("read uncertain\n")
        left[-1] += "read uncertain"
        left.extend(["minxe", PROMPT])
        g.verify_pair("final", 0, left, right)


def check_stopped_save():
    name = "grid-save-stop"
    image = service_image(name, "shell", grid="grid", filesystem="operation-filesystem")
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        g = Grid(execute, name)
        # Stop first during Write, then during an accepted Commit.
        for path in ("staging", "uncertain"):
            g.edit(path, "edit "+path, "")
            g.type("mine")
            g.key("ctrl", "s")
            g.lines[-6:] = editor_rows("mine", column=4, status="Saving... You can keep editing.")
            g.verify(path+"-pending", timeout=2)
            g.type("x")
            g.lines[-6:] = editor_rows("minex", column=5, status="Saving... You can keep editing.")
            g.verify(path+"-changed", timeout=2)
            g.key("ctrl", "c")
            g.lines = (g.lines + ["Command stopped. Check for changes.", DRAFT_NOTICE, PROMPT])[-8:]
            g.verify(path+"-stopped", timeout=2)
            g.submit(path+"-live", "echo ready", "ready")
            expected = ["mine"] if path == "uncertain" else ["not found", "Check names with ls or collections."]
            g.submit(path+"-result", "read "+path, *expected)
            rows = editor_rows("minex", column=5, status="Prior save unknown. ^S Save As")
            g.handoff(path+"-recover", "edit", *rows[:-1], reader=rows[-1])
            g.key("ctrl", "q")
            g.lines[-6:] = editor_rows("minex", column=5, status="^S Save As  ^Q Discard  Esc Cancel")
            g.verify(path+"-confirm")
            g.key("ctrl", "q")
            g.lines[-6:] = ["Closed. Check uncertain saves.", PROMPT]
            g.verify(path+"-quit")


def check_draft_faults():
    name = "grid-draft-faults"
    image = service_image(name, "recovery-shell", grid="grid", files="fault-editor")
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        g = Grid(execute, name)
        g.submit("clean", "edit", "No draft here. Use edit path.")
        g.edit("edit", "edit note", "")
        g.type("ac\nb")
        g.key("up")
        g.type("x")
        g.key("left")
        g.lines[-6:] = editor_rows("axc\nb", column=1)
        g.verify("dirty")
        g.key("esc")  # Diagnostic editor faults on a read-only page.
        g.lines = (g.lines + ["Command faulted. Check for changes.", DRAFT_NOTICE,
                              "Press Ctrl+] to resume input.", PROMPT])[-8:]
        g.verify("fault", focused=False, lost=True)
        g.key("ctrl", "bracket_right")
        g.verify("refocus")
        g.submit("no-clobber", "edit next", "Draft pending. Use edit in its shell.")
        g.submit("workspace", "workspace .", BANNER)
        for i, cmd in enumerate(("edit", "edit discard draft")):
            g.submit(f"private-{i}", cmd, "No draft here. Use edit path.")
        g.submit("parent", "exit")
        g.handoff("restart", "test-grid-fault", "init: shell faulted", BANNER, DRAFT_NOTICE, recovery=True)
        g.clear("fresh-screen")
        rows = editor_rows("axc\nb", column=1, status=RECOVERED)
        g.handoff("recover", "edit", *rows[:-1], reader=rows[-1])
        g.key("delete")
        g.key("ctrl", "s")
        g.lines[-6:] = picker_rows("draft-copy")
        g.verify("detached")
        g.type("rescued\n")
        g.quit_copy("rescued", g.lines, "rescued", "ac\nb", 1, volatile=True)
        g.lines[-2:] = ["Save As > rescued", "saved revision 1 (volatile)", PROMPT]
        g.verify("saved")
        g.submit("check", "read rescued", "ac", "b")
        g.submit("absent", "read note", "not found", "Check names with ls or collections.")
        g.submit("released", "edit", "No draft here. Use edit path.")
        # The parent fails while the active editor is calling its picker.
        g.edit("again", "edit lost-shell", "")
        g.type("mine")
        g.lines[-6:] = editor_rows("mine", column=4)
        g.verify("before-loss")
        g.key("ctrl", "k")
        g.lines[-6:] = ["init: shell faulted", BANNER, DRAFT_NOTICE, PROMPT]
        g.verify("shell-lost", focused=False, lost=True)
        g.key("ctrl", "bracket_right")
        g.verify("refocus-again")
        rows = editor_rows("mine", column=4, status=RECOVERED)
        g.handoff("rescued", "edit", *rows[:-1], reader=rows[-1])


def check_draft_scope():
    name = "grid-draft-scope"
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"volume-0.img"
        devices = prepare_display(folder, image, {**GRID_APPS, "workspace": "gpu-recovery-shell"})
        raw = ("a"*254+"\r\n")*16
        append(Volume(disk), "home/full", raw.encode())
        text = raw.replace("\r\n", "\n")
        with monitor() as (flags, execute), boot(name, image, devices + flags):
            g = Grid(execute, name)
            g.edit("full", "edit full", text)
            g.key("delete")
            g.type("x")
            g.key("down")
            changed = "x"+text[1:]
            g.lines[-6:] = editor_rows(changed, line=1, column=1)
            g.verify("changed")
            g.key("ctrl", "c")
            left = (g.lines + ["Command stopped. Check for changes.", DRAFT_NOTICE, PROMPT])[-8:]
            right = [BANNER, PROMPT]
            g.lines = left
            g.verify("stopped")
            g.key("ctrl", "ret")
            g.verify_pair("opened", 1, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("focused", 0, left, right)
            g.key("ctrl", "w")
            g.centered("closed", right, True)
            for i, cmd in enumerate(("edit", "edit discard draft")):
                g.submit(f"denied-{i}", cmd, "No draft here. Use edit path.")
            g.submit("blocked", "reboot", "Checking jobs and flushing storage...",
                     "Recover or discard the draft first.")
            right = g.lines
            g.key("ctrl", "ret")
            g.verify_pair("reopened", None, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("owner", 0, left, right)
            g.type("clear\n")
            left = [PROMPT]
            g.verify_pair("fresh-screen", 0, left, right)
            g.type("edit\n")
            left[-1] += "edit"
            left = (left+editor_rows(changed, line=1, column=1, status=RECOVERED))[-8:]
            g.verify_pair("restored", 0, left, right)
            g.key("ctrl", "s")
            left[-6:] = picker_rows("draft-copy")
            g.verify_pair("choose", 0, left, right)
            g.type("rescued\n")
            g.quit_copy("rescued", left, "rescued", changed, 1, line=1, pane=0)
            left[-2:] = ["Save As > rescued", "saved revision 1 (durable)", PROMPT]
            g.verify_pair("saved", 0, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("switch", 1, left, right)
            g.key("ctrl", "w")
            g.centered("closed", left, True)
            g.submit("workspace", "workspace .", BANNER)
            g.edit("nested", "edit nested", "")
            g.type("secret")
            g.lines[-6:] = editor_rows("secret", column=6)
            g.verify("private")
            g.key("ctrl", "c")
            g.lines = (g.lines + ["Command stopped. Check for changes.", DRAFT_NOTICE, PROMPT])[-8:]
            g.verify("pending")
            orphan = "Workspace lost. Type edit discard draft."
            g.handoff("workspace-fault", "test-grid-fault", "", "Command faulted. Check for changes.",
                      orphan, "Press Ctrl+] to resume input.", recovery=True)
            g.submit("no-inheritance", "edit", orphan)
            g.submit("reuse", "workspace .", BANNER)
            g.submit("no-reuse", "edit", "No draft here. Use edit path.")
            g.submit("exit", "exit")
            g.submit("drop", "edit discard draft", "Draft discarded.")
        v = Volume(disk)
        v.verify()
        assert v.read("home/full") == raw.encode() and v.read("home/rescued") == b"x"+raw.encode()[1:]
        assert "home/nested" not in v.paths


def check_durable_drafts():
    name = "grid-durable-drafts"
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"volume-0.img"
        devices = prepare_display(folder, image, {**GRID_APPS, "filesystem": "operation-filesystem"})
        with monitor() as (flags, execute), boot(name, image, devices + flags) as vm:
            g = Grid(execute, name)
            for path, verdict in (("staging", "absent"), ("uncertain", "durable")):
                g.edit(path, "edit "+path, "")
                g.type("mine")
                g.key("ctrl", "s")
                g.lines[-6:] = editor_rows("mine", column=4, status="Saving... You can keep editing.")
                g.verify(path+"-saving", timeout=2)
                g.type("x")
                g.lines[-6:] = editor_rows("minex", column=5, status="Saving... You can keep editing.")
                g.verify(path+"-dirty", timeout=2)
                g.key("ctrl", "c")
                g.lines = (g.lines + ["Command stopped. Check for changes.", DRAFT_NOTICE, PROMPT])[-8:]
                g.verify(path+"-stopped", timeout=2)
                g.submit(path+"-blocked", "shutdown", "Checking jobs and flushing storage...",
                         "Recover or discard the draft first.")
                # Wait for the delayed provider without authorizing any mutation.
                expected = ["mine"] if path == "uncertain" else ["not found", "Check names with ls or collections."]
                g.submit(path+"-result", "read "+path, *expected)
                # Leave room for a six-row progress frame even on a slow copy.
                # This also proves recovery does not depend on scrollback.
                g.clear(path+"-cleared")
                rows = editor_rows("minex", column=5, status=f"Prior save {verdict}. ^S Save As")
                g.handoff(path+"-recover", "edit", *rows[:-1], reader=rows[-1])
                g.key("ctrl", "s")
                g.lines[-6:] = picker_rows("draft-copy")
                g.verify(path+"-picker")
                if path == "uncertain":
                    g.type("uncertain\n")
                    g.lines[-2:] = editor_rows("minex", column=5, status="Name taken. Ctrl+K for another.")
                    g.verify("no-overwrite")
                    g.key("ctrl", "s")
                    g.lines[-6:] = picker_rows("draft-copy")
                    g.verify("retry")
                g.type(path+"-copy\n")
                g.quit_copy(path+"-published", g.lines, path+"-copy", "minex", 5)
                g.lines[-2:] = ["Save As > "+path+"-copy", "saved revision 1 (durable)", PROMPT]
                g.verify(path+"-published")
            # This fixture also delays the first temporary-volume barrier.
            g.submit("drain", "shutdown", "Checking jobs and flushing storage...",
                     "Storage timed out. Check before retry.")
            g.type("shutdown\n")
            assert vm.process.wait(timeout=15) == 0
        v = Volume(disk)
        v.verify()
        assert "home/staging" not in v.paths and v.read("home/uncertain") == b"mine"
        for path in ("staging", "uncertain"):
            assert v.read("home/"+path+"-copy") == b"minex"


def check_live_save_fault():
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"volume-0.img"
        devices = prepare_display(folder, image, {**GRID_APPS, "filesystem": "operation-filesystem"})
        original = "seed\n" + "a"*240 + "\n" + "b"*240 + "\nend"
        v = append(Volume(disk), "home/note", original.encode())
        fault = publication_fault(folder, devices, v, after_root=True)
        name = "grid-live-save-fault"
        with monitor() as (flags, execute), boot(name, image, fault + flags):
            g = Grid(execute, name)
            g.edit("open", "edit note", original)
            g.key("ctrl", "k")
            g.lines[-6:] = picker_rows("note-copy")
            g.verify("choose")
            g.type("uncertain\n")
            progress = "Saving copy... You can keep editing."
            g.lines = (g.lines[:-2] + ["Save As > uncertain"] + editor_rows(original, status=progress))[-8:]
            g.verify("pending", timeout=2)
            g.type("my ")
            g.lines[-6:] = editor_rows("my "+original, column=3, status=progress)
            g.verify("kept", timeout=2)
            g.lines[-6:] = editor_rows("my "+original, column=3, status="Copy r1 durable. Unsaved edits.")
            g.verify("reconciled")
            g.save("continued", "saved revision 2 (durable)")
            g.edit("read", "edit @home/uncertain", "my "+original)
        v = Volume(disk)
        v.verify()
        assert v.read("home/note") == original.encode()
        assert v.read("home/uncertain") == ("my "+original).encode()
        assert v.entries[v.paths["home/uncertain"]][7] == 2


def check_guest_power():
    # Leave reboot enabled only for this VM. Require a fresh prompt,
    # persisted data and an empty temporary volume in the same process.
    flags = os.environ["QEMU_FLAGS"].replace("-no-reboot", "")
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)), patch.dict(os.environ, QEMU_FLAGS=flags):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"volume-0.img"
        devices = prepare_display(folder, image)
        name = "grid-guest-power"
        with monitor() as (qmp, execute), boot(name, image, devices+qmp) as vm:
            g = Grid(execute, name)
            g.submit("temporary", "write @temporary/note volatile", "saved revision 1 (volatile)")
            g.edit("draft", "edit note", "")
            g.type("keep")
            g.lines[-6:] = editor_rows("keep", column=4)
            g.verify("typed")
            left, right = g.lines, [BANNER, PROMPT]
            g.key("ctrl", "ret")
            g.verify_pair("second", 1, left, right)
            g.type("shutdown\n")
            right[-1] += "shutdown"
            right.extend(["Checking jobs and flushing storage...", "Busy. Finish other commands first.", PROMPT])
            g.verify_pair("busy", 1, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("back", 0, left, right)
            g.save_and_quit()
            left[-6:] = ["saved revision 1 (durable)", PROMPT]
            g.verify_pair("saved", 0, left, right)
            g.type("reboot\n")
            g.lines = [BANNER, PROMPT]
            g.verify("boot", timeout=25)
            g.submit("persisted", "read note", "keep")
            g.submit("volatile", "read @temporary/note", "not found", "Check names with ls or collections.")
            g.type("shutdown\n")
            assert vm.process.wait(timeout=12) == 0
        v = Volume(disk)
        v.verify()
        assert v.read("home/note") == b"keep"


def check_power_timeout():
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image = folder/"grid.img"
        devices = prepare_display(folder, image, {**GRID_APPS, "filesystem": "operation-filesystem"})
        name = "grid-power-timeout"
        with monitor() as (flags, execute), boot(name, image, devices+flags) as vm:
            g = Grid(execute, name)
            g.type("reboot\n")
            left = [BANNER, PROMPT+"reboot", "Checking jobs and flushing storage...", ""]
            right = [BANNER, PROMPT]
            g.key("ctrl", "ret")
            g.verify_pair("waiting", 1, left, right, timeout=3)
            g.type("echo ready\n")
            right[-1] += "echo ready"
            right.extend(["ready", PROMPT])
            g.verify_pair("responsive", 1, left, right, timeout=3)
            left[-1:] = ["Storage timed out. Check before retry.", PROMPT]
            g.verify_pair("timeout", 1, left, right, timeout=11)
            # The first hold is released on timeout. The temporary
            # provider must also undo its accepted but abandoned request.
            for path, kind in [("note", "durable"), ("@temporary/note", "volatile")]:
                g.type(f"write {path} retry\n")
                right[-1] += f"write {path} retry"
                right.extend([f"saved revision 1 ({kind})", PROMPT])
                right = right[-8:]
                g.verify_pair(kind, 1, left, right, timeout=4)
            g.type("shutdown\n")
            assert vm.process.wait(timeout=12) == 0


def check_power_flush_failure():
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"volume-0.img"
        devices = prepare_display(folder, image, {**GRID_APPS, "block": "power-test-block"})
        name = "grid-power-flush-failure"
        with monitor() as (flags, execute), boot(name, image, devices+flags) as vm:
            g = Grid(execute, name)
            g.submit("refused", "shutdown", "Checking jobs and flushing storage...",
                     "Flush failed. Check storage and retry.")
            g.submit("continue", "write note retry", "saved revision 1 (durable)")
            g.type("shutdown\n")
            assert vm.process.wait(timeout=12) == 0
        v = Volume(disk)
        v.verify()
        assert v.read("home/note") == b"retry"


def check_lost_save_reply(scoped=False):
    # The test provider exits only after both publication barriers. A new
    # provider delays the check to exercise input during reconciliation.
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"volume-0.img"
        devices = prepare_display(folder, image, {**GRID_APPS, "filesystem": "test-filesystem"})
        v = append(Volume(disk), "home/note", b"old")
        name = "grid-lost-save-scoped" if scoped else "grid-lost-save"
        with monitor() as (flags, execute), boot(name, image, devices + flags):
            g = Grid(execute, name)
            if scoped:
                g.handoff("workspace", "workspace .", BANNER)
            g.edit("edit", "edit note", "old")
            g.type("my ")
            g.key("ctrl", "s")
            if scoped:
                # No independent namespace authority survives this loss.
                g.lines[-6:] = editor_rows("my old", column=3, status="Save unknown. Use ^K Save As")
                g.verify("unknown")
                g.key("left")
                g.lines[-6:] = editor_rows("my old", column=2, status="Save unknown. Use ^K Save As")
                g.verify("kept")
                g.key("ctrl", "s")
                g.lines[-6:] = editor_rows("my old", column=2, status="Save unknown. Use ^K Save As")
                g.verify("blocked")
            else:
                progress = "Checking save... Keep editing."
                g.lines[-6:] = editor_rows("my old", column=3, status=progress)
                g.verify("checking")
                g.type("new ")
                g.lines[-6:] = editor_rows("my new old", column=7, status=progress)
                g.verify("edited")
                g.lines[-6:] = editor_rows("my new old", column=7, status="Saved r2 durable. Unsaved edits.")
                g.verify("retained")
                g.save("next", "saved revision 3 (durable)")
        final = Volume(disk)
        final.verify()
        oid = v.paths["home/note"]
        assert final.paths["home/note"] == oid and final.entries[oid][8] >> 63
        assert final.generation == v.generation + (1 if scoped else 2)
        assert final.read("home/note") == (b"my old" if scoped else b"my new old")


def check_first_publication():
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"tiny.img"
        identity = create(disk, blocks=DATA+2)
        state = dict(disks=[dict(id=identity, name=disk.name, kind="virtio", serial=new_serial())],
                     bindings=dict.fromkeys(NAMES, identity))
        devices = DEVICES + prepare(folder, state, image, GRID_APPS)
        full = ("capacity exhausted", "Check size limits and free space.")
        missing = ("not found", "Check names with ls or collections.")
        saved = "saved revision 1 (durable)"
        name = "grid-first-save"
        with monitor() as (flags, execute), boot(name, image, devices + flags):
            g = Grid(execute, name)
            g.submit("seed", "write src payload", saved)
            g.submit("fill", "write spare other", saved)
            g.submit("new-write", "write note hello", *full)
            g.submit("new-copy", "copy src dst", *full)
            g.submit("absent-write", "read note", *missing)
            g.submit("absent-copy", "read dst", *missing)
            g.submit("free", "remove spare")
            g.submit("retry", "copy src dst")
            g.submit("copied", "read dst", "payload")
            g.edit("blank", "edit blank", "")
            g.save("explicit-empty", saved)
            g.edit("temporary", "edit abandoned", "")
            g.type("draft")
            g.key("ctrl", "q")
            g.key("ctrl", "q")
            g.lines = g.lines[:-6] + ["Closed without saving.", PROMPT]
            g.verify("discard")
            g.submit("absent-draft", "read abandoned", *missing)
            g.edit("new", "edit note", "")
            g.type("mine")
            g.key("ctrl", "s")
            left, right = g.lines, [BANNER, PROMPT]
            left[-6:] = editor_rows("mine", column=4, status="No space. Ctrl+K saves elsewhere.")
            g.verify("preserved")
            g.key("ctrl", "ret")
            g.verify_pair("pair", 1, left, right)
            g.type("read note\n")
            right[-1] += "read note"
            right.extend([*missing, PROMPT])
            g.verify_pair("private", 1, left, right)
            g.type("remove dst\n")
            right[-1] += "remove dst"
            right.append(PROMPT)
            g.verify_pair("freed", 1, left, right)
            g.type("write note winner\n")
            right[-1] += "write note winner"
            right.extend([saved, PROMPT])
            g.verify_pair("other", 1, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("back", 0, left, right)
            g.key("ctrl", "s")
            left[-6:] = editor_rows("mine", column=4, status="Name taken. Ctrl+K for another.")
            g.verify_pair("collision", 0, left, right)
            g.key("ctrl", "r")
            left[-6:] = editor_rows("mine", column=4, status="No saved revision. Draft kept.")
            g.verify_pair("isolated", 0, left, right)
        v = Volume(disk)
        v.verify()
        assert v.read("home/note") == b"winner" and v.read("home/src") == b"payload"
        assert v.read("home/blank") == b"" and "home/abandoned" not in v.paths


def publication_fault(folder, devices, v, after_root, *, stage=False):
    disk = v.path
    data = publication_medium(folder, v, after_root, stage=stage)
    fault = [arg.replace(f"file={disk}", f"file={data}") for arg in devices]
    assert fault != devices
    return fault


def publication_medium(folder, v, after_root, *, stage=False):
    config = folder/"fault.conf"
    sector = ((v.generation+1) % 2)*8
    rule = f'[inject-error]\nevent = "write_aio"\nsector = "{sector}"\n'
    if after_root:
        # A stage also flushes the payload before reading it back.
        rule = '[set-state]\nevent = "write_aio"\nstate = "1"\nnew_state = "2"\n'
        final = 4 if stage else 3
        for state in range(2, final):
            rule += (f'[set-state]\nevent = "flush_to_disk"\nstate = "{state}"\n'
                     f'new_state = "{state+1}"\n')
        rule += f'[inject-error]\nevent = "flush_to_disk"\nstate = "{final}"\n'
    config.write_text(rule + 'errno = "5"\nonce = "on"\nimmediately = "on"\n')
    return f"blkdebug:{config}:{v.path}"


def check_atomic_move():
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"tiny.img"
        identity = create(disk, blocks=DATA+2)
        state = dict(disks=[dict(id=identity, name=disk.name, kind="virtio", serial=new_serial())],
                     bindings=dict.fromkeys(NAMES, identity))
        devices = DEVICES + prepare(folder, state, image, GRID_APPS)
        v = append(Volume(disk), "home/dst")
        v = append(v, "home/note", b"old")
        v = append(v, "home/spare", b"other")
        assert len(v.used) == v.blocks
        name = "grid-move"
        with monitor() as (flags, execute), boot(name, image, devices + flags):
            g = Grid(execute, name)
            g.edit("open", "edit note", "old")
            g.type("my ")
            left, right = g.lines, [BANNER, PROMPT]
            left[-6:] = editor_rows("my old", column=3)
            g.key("ctrl", "ret")
            g.verify_pair("pair", 1, left, right)

            def command(step, cmd, *output):
                g.type(cmd + "\n")
                right[-1] += cmd
                right[:] = (right + [*output, PROMPT])[-8:]
                g.verify_pair(step, 1, left, right)

            command("full", "move note dst/new")
            command("old-name", "read note", "not found", "Check names with ls or collections.")
            command("new-name", "read dst/new", "old")
            # A replacement save needs a free extent. The move needed none.
            command("free", "remove spare")
            g.key("ctrl", "bracket_right")
            g.verify_pair("back", 0, left, right)
            g.save_and_quit()
            left[-6:] = ["saved revision 2 (durable)", PROMPT]
            g.verify_pair("saved", 0, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("right-focused", 1, left, right)
            command("follow", "read dst/new", "my old")
        result = Volume(disk)
        result.verify()
        oid = v.paths["home/note"]
        assert result.paths["home/dst/new"] == oid and "home/note" not in result.paths
        assert result.read("home/dst/new") == b"my old" and result.entries[oid][7] == 2
        assert set(result.entries) == set(v.entries)-{v.paths['home/spare']} and result.generation == v.generation+3
        assert result.next_id > v.next_id and result.entries[oid][8] == (1 << 63) | (result.next_id-1)


def check_interrupted_move(after_root):
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"volume-0.img"
        devices = prepare_display(folder, image)
        v = append(Volume(disk), "home/dst")
        v = append(v, "home/note", b"original")
        v = append(v, "home/sibling", b"untouched")
        fault = publication_fault(folder, devices, v, after_root)
        name = "grid-move-cut-" + ("flush" if after_root else "root")
        with monitor() as (flags, execute), boot(name, image, fault + flags):
            g = Grid(execute, name)
            g.submit("uncertain", "move note dst/new", "Move uncertain. Check both paths.",
                     "Use ls and info before retrying.")
        recovered = Volume(disk)
        recovered.verify()
        moved = "home/dst/new" in recovered.paths
        assert (after_root or not moved) and ("home/note" in recovered.paths) != moved
        present, absent = ("dst/new", "note") if moved else ("note", "dst/new")
        oid = v.paths["home/note"]
        assert recovered.paths["home/"+present] == oid
        assert recovered.entries[oid][2:] == v.entries[oid][2:]
        assert recovered.generation == v.generation + moved and recovered.next_id == v.next_id
        for key in ("home", "home/dst"):
            parent = v.paths[key]
            assert recovered.entries[parent][7] == v.entries[parent][7] + moved
        assert recovered.read("home/sibling") == b"untouched"
        with monitor() as (flags, execute), boot(name+"-reboot", image, devices + flags):
            g = Grid(execute, name+"-reboot")
            g.submit("present", "read "+present, "original")
            g.submit("absent", "read "+absent, "not found", "Check names with ls or collections.")
            print(name, "recovered", present)


def check_interrupted_save(after_root, creating=False):
    # Keep the guest unchanged. Fail the alternate root write,
    # or refuse the flush after it was written but before acknowledgement.
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"volume-0.img"
        devices = prepare_display(folder, image)
        original = "first\nmiddle\nlast"
        changed = "first\nnew middle\nlast"
        v = Volume(disk)
        if not creating:
            v = append(v, "home/note", original.encode())
        v = append(v, "home/sibling", b"untouched")
        fault = publication_fault(folder, devices, v, after_root)
        name = ("grid-create-cut-" if creating else "grid-cut-") + ("flush" if after_root else "root")
        with monitor() as (flags, execute), boot(name, image, fault + flags):
            g = Grid(execute, name)
            g.edit("edit", "edit note", "" if creating else original)
            if creating:
                g.type(original)
                g.key("up")
                g.key("home")
            else:
                g.key("down")
            g.type("new ")
            g.save_and_quit()
            if after_root:
                # Checking a receipt must never authorize a pending quit.
                g.lines[-6:] = editor_rows(changed, 1, 4, f"Saved r{1 if creating else 2} durable.")
                g.verify("confirmed-open")
                g.key("ctrl", "q")
                g.lines[-6:] = [f"saved revision {1 if creating else 2} (durable)", PROMPT]
                g.verify("confirmed")
            else:
                g.lines[-6:] = editor_rows(changed, 1, 4, "Not saved. ^S to retry.")
                g.verify("retained")
                g.key("left")
                g.lines[-6:] = editor_rows(changed, 1, 3)
                g.verify("editable")
                # No automatic replay. Leave the old state for the cold boot.
                g.key("ctrl", "k")
                g.lines[-6:] = picker_rows("note-copy")
                g.verify("rescue")
                g.type("@temporary/rescue\n")
                g.quit_copy("rescue", g.lines, "@temporary/rescue", changed, 3, line=1, volatile=True)
                g.lines[-2:] = ["Save As > @temporary/rescue", "saved revision 1 (volatile)", PROMPT]
                g.verify("separate-outcome")
                g.submit("read-back", "read @temporary/rescue", *changed.splitlines())
            # Recovery can confirm the save without restoring the shell's
            # directory grant. Reselect it before using relative paths.
            g.submit("lost-directory", "read note", "Directory or provider unavailable.",
                     "Use collections, then cd @name.")
            g.submit("reselect", "cd @home")
            g.submit("relative", "read sibling", "untouched")
        recovered = Volume(disk)
        recovered.verify()
        prior = None if creating else original
        expected = changed.replace("\n", "\r\n") if creating else changed
        saved = recovered.read("home/note").decode() if "home/note" in recovered.paths else None
        assert saved == (expected if after_root else prior)
        assert recovered.identity == v.identity and recovered.generation == v.generation + after_root
        if not creating:
            assert recovered.paths["home/note"] == v.paths["home/note"]
        if after_root:
            # The editor's token and allocation counter share one root.
            revision, token = recovered.entries[recovered.paths["home/note"]][7:9]
            assert revision == (1 if creating else 2)
            assert recovered.next_id > v.next_id and token == (1 << 63) | (recovered.next_id - 1)
        else:
            assert recovered.next_id == v.next_id and recovered.index == v.index
        assert recovered.read("home/sibling") == b"untouched"
        with monitor() as (flags, execute), boot(name+"-reboot", image, devices + flags):
            g = Grid(execute, name+"-reboot")
            output = saved.splitlines() if saved is not None else ["not found", "Check names with ls or collections."]
            g.submit("document", "read note", *output)
            g.submit("sibling", "read sibling", "untouched")
            print(name, "recovered", "absent" if saved is None else "old" if saved == original else "new")


def check_document_action():
    name = "grid-document-action"
    # The reader is a separate app. A second selector exercises the same
    # binary with no shell changes. Neither selector is in the shell table.
    image = service_image(name, "shell", grid="grid", checknote="checknote", verify="checknote")
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        g = Grid(execute, name)
        g.submit("save", 'write note "hello world"', "saved revision 1 (volatile)")
        g.submit("literal", "checknote note", "argument only")
        g.submit("reader", "open note with checknote", "read matched, write denied")
        g.submit("mismatch", "open note with echo", "Choose an app that reads documents.")
        g.submit("missing", "open note with missing", "Unknown command. Type help for a list.")
        g.submit("source", "open absent with checknote", "not found", "Check names with ls or collections.")
        g.submit("files", "open note with files", "hello world")
        g.handoff("workspace", "workspace .", BANNER)
        g.submit("nested", "checknote note", "argument only")
        g.submit("alias", "open note with verify", "read matched, write denied")
        g.submit("unchanged", "read note", "hello world")


# The pressure fixtures share one application image for the parked jobs
# and workspace. A third shell ELF with debug data exceeds the boot limit.
def capacity_image(name):
    return service_image(name, "recovery-shell", park="recovery-shell", workspace="recovery-shell")


def check_command_capacity():
    name = "grid-command-capacity"
    image = capacity_image(name)
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        editor = editor_rows("old")
        grid.submit("pressure", "test-grid-full", "slots full")
        grid.submit("seed", "write note old", "saved revision 1 (volatile)")
        grid.edit("edit", "edit note", "old")
        grid.type("left")
        left, right = grid.lines, [BANNER, PROMPT]
        left[-6:] = editor_rows("leftold", column=4)
        grid.verify("left")
        grid.key("ctrl", "ret")
        grid.verify_pair("right", 1, left, right)

        def command(step, text, *output, reader=PROMPT):
            grid.type(text + "\n")
            right[-1] += text
            right[:] = (right + [*output, reader])[-8:]
            grid.verify_pair(step, 1, left, right)

        command("echo", "echo hello", "hello")
        command("write", "write budgetnote payload", "saved revision 1 (volatile)")
        command("read", "read budgetnote", "payload")
        command("editor", "edit note", *editor[:-1], reader=editor[-1])
        grid.type("right")
        right[-6:] = editor_rows("rightold", column=5)
        grid.verify_pair("both", 1, left, right)
        # Both command monitors are live. Rebuild each service while
        # ordinary tasks and both protected commands occupy every slot.
        for key in ("i", "ret"):
            grid.key("ctrl", key)
            grid.verify_pair("lost-" + key, None, left, right)
            grid.key("ctrl", "bracket_right")
            grid.verify_pair("restored-" + key, 1, left, right)
        grid.key("ctrl", "c")
        right[:] = (right + ["Command stopped. Check for changes.", DRAFT_NOTICE, PROMPT])[-8:]
        grid.verify_pair("stopped", 1, left, right)
        command("reuse", "echo again", "again")
        restored = editor_rows("rightold", column=5, status=RECOVERED)
        command("resume", "edit", *restored[:-1], reader=restored[-1])
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("left-again", 0, left, right)
        grid.type("x")
        left[-6:] = editor_rows("leftxold", column=5)
        grid.verify_pair("still-editing", 0, left, right)


def check_refused_creation():
    # An oversized app under the usual selector has no right to exceed
    # the per-command budget. Exhaust the ordinary pool before lookup.
    name = "grid-refused-creation"
    image = service_image(name, "recovery-shell", grid="grid", park="recovery-shell", files="recovery-shell")
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        grid.submit("pressure", "test-grid-full", "slots full")
        for action, text in (("write", "write absent data"), ("edit", "edit absent"), ("mkdir", "mkdir absent")):
            grid.submit(action, text, "Cannot start. Wait for a program to exit.")
            # A file would reach launch and a directory would fail with
            # WRONG_TYPE. Only a missing name gives this lookup result.
            grid.submit(action + "-missing", "read absent", "not found", "Check names with ls or collections.")
        grid.submit("still-live", "echo done", "done")


def check_service_capacity():
    name = "grid-service-capacity"
    image = capacity_image(name)
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        grid.submit("pressure", "test-grid-full", "slots full")
        grid.submit("program-full", "echo x", "x")
        grid.submit("files-full", "write note old", "saved revision 1 (volatile)")
        grid.submit("read-full", "read note", "old")
        grid.submit("workspace-full", "workspace .", "Cannot start. Wait for a program to exit.")
        grid.submit("still-active", "pwd", "@home")
        grid.type("leftx")
        grid.lines[-1] += "leftx"
        grid.verify("draft")
        # Lose the first provider mid-hold with the second session hidden.
        grid.edge(True, "backspace")
        time.sleep(0.08)
        grid.key("ctrl", "i")
        grid.lines[-1] = PROMPT + "left"
        grid.verify("inactive", focused=False)
        time.sleep(0.6)
        grid.edge(False, "backspace")
        left, right = grid.lines, [BANNER, PROMPT]
        grid.key("ctrl", "ret")
        grid.verify_pair("open-inactive", None, left, right)
        grid.type("bad\n")
        for slot in (0, 1):
            grid.key("ctrl", "bracket_right")
            grid.verify_pair(f"select-{slot}", slot, left, right)
        grid.type("right")
        right[-1] += "right"
        before = grid.verify_pair("both", 1, left, right)
        # Exercise every permitted input replacement, with a compositor
        # fault between the last two. Each role must retain its own slot.
        for i, key in enumerate(("i", "ret", "i")):
            grid.key("ctrl", key)
            grid.verify_pair(f"restored-{i}", None, left, right)
            grid.type("bad\n")
            grid.key("ctrl", "bracket_right")
            if grid.verify_pair(f"resumed-{i}", 1, left, right) != before:
                raise AssertionError("service replacement under pressure changed the scene")
        grid.type("ok")
        right[-1] += "ok"
        grid.verify_pair("fresh", 1, left, right)


def empty_desktop():
    # Compare the entire output, including the old terminal footprints.
    text = "Ctrl+Enter to reopen a terminal"
    background = (27, 40, 57)
    frame = bytearray(bytes(background)*1920*1080)
    font = Path("user/console/ascii.bin").read_bytes()
    colors = [bytes(base+(234-base)*a//255 for base in background) for a in range(256)]
    x, y = (1920-len(text)*13)//2, (1080-28)//2
    for row in range(28):
        for i, char in enumerate(text):
            mask = ((ord(char)-32)*28+row)*13
            at = ((y+row)*1920+x+i*13)*3
            frame[at:at+39] = b"".join(colors[a] for a in font[mask:mask+13])
    return frame


def check_close():
    name = "grid-close"
    with monitor() as (flags, execute), boot(name, BUILD / "zosimos.img", DEVICES + flags):
        grid = Grid(execute, name)
        grid.key("ctrl", "n")
        grid.type("echo left")
        left, right = [BANNER, PROMPT+"echo left"], [BANNER, PROMPT]
        single = grid.centered("left", left, True)
        grid.key("ctrl", "ret")
        grid.verify_pair("opened", 1, left, right)
        grid.edge(True, "ctrl")
        for i in range(4):
            grid.key("bracket_right")
            grid.verify_pair(f"held-ctrl-{i}", i % 2, left, right)
        # Taps can also reach the driver together, before the first
        # selection has been presented. The final release must survive.
        grid.burst(["bracket_right"] * 2)
        grid.edge(False, "ctrl")
        # The final frame matches the initial one. Give both requests
        # time to settle before checking where the next key lands.
        time.sleep(0.3)
        grid.verify_pair("rapid-cycle", 1, left, right)
        grid.key("bracket_right")
        right[-1] += "]"
        grid.verify_pair("literal-bracket", 1, left, right)
        grid.key("backspace")
        right[-1] = right[-1][:-1]
        grid.verify_pair("back-right", 1, left, right)
        grid.type("echo right")
        right[-1] += "echo right"
        pair = grid.verify_pair("drafts", 1, left, right)
        grid.key("ctrl", "ret")
        # Refusal starts a fresh input interval without a visual change.
        time.sleep(0.3)
        grid.key("x")
        right[-1] += "x"
        grid.verify_pair("third-refused", 1, left, right)
        grid.key("backspace")
        right[-1] = right[-1][:-1]
        grid.verify_pair("unchanged", 1, left, right)
        grid.key("ctrl", "w")
        if grid.centered("closed-right", left, True) != single:
            raise AssertionError("closing right changed the left image")
        grid.key("x")
        left[-1] += "x"
        grid.centered("type-after-close", left, True)
        grid.key("backspace")
        left[-1] = left[-1][:-1]
        grid.centered("undo", left, True)
        grid.key("ctrl", "ret")
        grid.verify_pair("reopened", None, left, right)
        grid.type("bad\n")
        grid.key("ctrl", "bracket_right")
        if grid.verify_pair("restored", 1, left, right) != pair:
            raise AssertionError("reopening changed the original pair")
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("switch", 0, left, right)
        grid.key("ctrl", "w")
        grid.centered("closed", right, True)
        # A reader exit must still be watched when slot zero is absent.
        grid.key("ctrl", "t")
        grid.centered("replaced", right, False)
        grid.key("ctrl", "bracket_right")
        grid.centered("refocused", right, True)
        grid.key("ctrl", "w")
        grid.verify_pixels("empty", [(0, empty_desktop())])
        grid.type("bad\n")
        grid.key("ctrl", "bracket_right")
        grid.key("ctrl", "ret")
        grid.centered("right-only", right, False)
        grid.key("ctrl", "bracket_right")
        grid.centered("right-again", right, True)
        grid.key("ret")
        right += ["right", PROMPT]
        grid.centered("run-right", right, True)
        grid.key("ctrl", "ret")
        grid.verify_pair("reopen-left", None, left, right)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("select-left", 0, left, right)
        grid.key("ret")
        left += ["left", PROMPT]
        grid.verify_pair("run-left", 0, left, right)


def check_close_capacity():
    name = "grid-close-capacity"
    image = capacity_image(name)
    with monitor() as (flags, execute), boot(name, image, DEVICES + flags):
        grid = Grid(execute, name)
        grid.submit("pressure", "test-grid-full", "slots full")
        left, right = grid.lines, [BANNER, PROMPT]
        grid.key("ctrl", "ret")
        grid.verify_pair("opened", 1, left, right)
        grid.type("test-grid-stall\n")
        right[-1] += "test-grid-stall"
        right += ["reader paused", ""]
        grid.verify_pair("paused", 1, left, right)
        grid.burst("\necho stale\n", held="b")
        time.sleep(0.12)
        grid.key("ctrl", "w")
        grid.centered("closed", left, True)
        grid.edge(False, "b")
        grid.type("draft")
        left[-1] += "draft"
        grid.centered("draft", left, True)
        # The stalled shell prints its next prompt without a view.
        time.sleep(6.8)
        right[-1] = PROMPT
        grid.key("ctrl", "ret")
        grid.verify_pair("reattached", None, left, right)
        grid.key("ctrl", "bracket_right")
        grid.verify_pair("reactivated", 1, left, right)
        grid.type("fresh")
        right[-1] += "fresh"
        before = grid.verify_pair("fresh", 1, left, right)
        # Cross the crash retry limit with normal exits in each slot.
        # The instrumented desktop holds stale grants across every reuse.
        for slot in (1, 0):
            if slot == 0:
                grid.key("ctrl", "bracket_right")
                before = grid.verify_pair("switch", 0, left, right)
            for i in range(4):
                grid.key("ctrl", "w")
                grid.centered(f"closed-{slot}-{i}", [right, left][slot], True)
                grid.key("ctrl", "ret")
                grid.verify_pair(f"opened-{slot}-{i}", None, left, right)
                grid.key("ctrl", "bracket_right")
                if grid.verify_pair(f"selected-{slot}-{i}", slot, left, right) != before:
                    raise AssertionError("reusing a window changed the scene")


def check_wrapped_recovery():
    name = "grid-wrapped"
    with monitor() as (flags, execute), boot(name, service_image(name, "shell"), DEVICES + flags):
        grid = Grid(execute, name)
        lines = [[BANNER, PROMPT], [BANNER, PROMPT]]
        grid.key("ctrl", "ret")
        grid.verify_pair("open", 1, *lines)
        for slot, letter in ((1, "r"), (0, "l")):
            if slot == 0:
                grid.key("ctrl", "bracket_right")
                grid.verify_pair("switch", 0, *lines)
            for _ in range(64):
                grid.burst(letter * 4)
                time.sleep(0.025)
            command = PROMPT + letter * 256
            lines[slot] = [BANNER] + [command[i:i+44] for i in range(0, len(command), 44)]
            grid.verify_pair(f"full-{slot}", slot, *lines)
            grid.key("left")
            grid.key("left")
            before = grid.verify_pair(f"caret-{slot}", slot, *lines, caret=(6, 43))
            for key in ("t", "ret"):
                grid.key("ctrl", key)
                grid.verify_pair(f"inactive-{slot}-{key}", None, *lines)
                grid.type("x\n")
                grid.key("ctrl", "bracket_right")
                after = grid.verify_pair(f"resume-{slot}-{key}", slot, *lines, caret=(6, 43))
                if after != before:
                    raise AssertionError("wrapped command or cursor changed across replacement")


def check_routing():
    image = BUILD / "grid-routing.img"
    make_image(image, {"init": "routing-init", "grid": "routing-grid", "grid-view": "grid-view",
                       "display": "display", "keyboard": "keyboard"})
    with monitor() as (flags, execute), boot("grid-routing", image, DEVICES + flags):
        grid = Grid(execute, "grid-routing", single=False)

        def both(step, active, left, right):
            windows = [[f"Window {label}   {count:02} events", *text]
                       for label, (count, *text) in zip("AB", (left, right))]
            grid.verify_pair(step, active, *windows)

        both("boot", 0, (0, ""), (0, ""))
        grid.type("ax")
        grid.key("backspace")
        grid.key("shift", "b")
        both("left", 0, (4, "aB"), (0, ""))
        grid.edge(True, "ctrl", "bracket_right")
        both("right", 1, (4, "aB"), (0, ""))
        time.sleep(0.55)
        grid.edge(False, "ctrl", "bracket_right")
        grid.type("cd")
        grid.key("left")
        grid.type("e")
        grid.key("end")
        both("drafts", 1, (4, "aB"), (5, "ced"))
        # While Alt is down, a highlight cannot transfer keyboard delivery.
        grid.edge(True, "alt")
        grid.key("tab")
        grid.key("x")
        both("switch-held", 1, (4, "aB"), (5, "ced"))
        grid.key("esc")
        grid.edge(False, "alt")
        both("switch-cancel", 1, (4, "aB"), (5, "ced"))
        grid.edge(True, "alt")
        grid.key("tab")
        grid.key("shift", "tab")
        grid.edge(False, "alt")
        both("switch-reverse", 1, (4, "aB"), (5, "ced"))
        grid.key("alt", "tab")
        both("switch-commit", 0, (4, "aB"), (5, "ced"))
        grid.key("alt", "shift", "tab")
        both("switch-back", 1, (4, "aB"), (5, "ced"))
        # Each focus change tries a third window before switching.
        grid.key("ctrl", "bracket_right")
        both("refused", 0, (4, "aB"), (5, "ced"))
        grid.key("ctrl", "bracket_right")
        both("resumed", 1, (4, "aB"), (5, "ced"))
        grid.key("ret")
        both("edited", 1, (4, "aB"), (6, "ced", ""))
        grid.key("ctrl", "bracket_right")
        both("back", 0, (4, "aB"), (6, "ced", ""))
        grid.type("f\n")
        both("fresh", 0, (6, "aBf", ""), (6, "ced", ""))


def check_verified_reads():
    damaged = ("damaged volume", "Stop writes and check the volume offline.")
    programs = {**GRID_APPS, "filesystem": "operation-filesystem"}
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"volume-0.img"
        devices = prepare_display(folder, image, programs)
        v = append(Volume(disk), "home/retry.note", b"total 100")
        v = append(v, "home/late.bin", b"a"*4096+b"total 100")
        name = "grid-read-retry"
        with monitor() as (flags, execute), boot(name, image, devices+flags):
            g = Grid(execute, name)
            # The first returned block says 900. Only the retry says 100.
            g.edit("original", "edit retry.note", "total 100")
            g.type("ok ")
            g.lines[-6:] = editor_rows("ok total 100", column=3)
            g.verify("draft")
            g.save("saved", "saved revision 2 (durable)")
            # The second page is wrong on both attempts. The independent
            # writable destination must never publish the first page alone.
            g.submit("copy", "copy late.bin @temporary/partial", *damaged)
            g.submit("absent", "read @temporary/partial", "not found", "Check names with ls or collections.")
            g.submit("sibling", "read retry.note", "ok total 100")
            g.submit("locked", "write new blocked", "access denied", "Check access or choose another path.")
        after = Volume(disk)
        after.verify()
        assert after.generation == v.generation+1 and after.read("home/retry.note") == b"ok total 100"
        assert after.read("home/late.bin") == v.read("home/late.bin")
        devices = prepare_display(folder, image)
        with monitor() as (flags, execute), boot(name+"-reboot", image, devices+flags):
            g = Grid(execute, name+"-reboot")
            g.submit("reopen", "read retry.note", "ok total 100")

    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"volume-0.img"
        devices = prepare_display(folder, image, programs)
        v = append(Volume(disk), "home/draft.note", b"total 100")
        name = "grid-read-draft"
        with monitor() as (flags, execute), boot(name, image, devices+flags):
            g = Grid(execute, name)
            g.edit("open", "edit draft.note", "total 100")
            g.type("my ")
            left, right = g.lines, [BANNER, PROMPT]
            left[-6:] = editor_rows("my total 100", column=3)
            g.key("ctrl", "ret")
            g.verify_pair("pair", 1, left, right)
            g.type("read draft.note\n")
            right = [BANNER, PROMPT+"read draft.note", *damaged, PROMPT]
            g.verify_pair("damaged", 1, left, right)
            g.key("ctrl", "w")
            g.centered("closed", left, True)
            g.lines = left
            for step, status in [("confirm", "Ctrl+R again to replace draft."),
                                 ("kept", "Damaged volume. ^K Save As elsewhere")]:
                g.key("ctrl", "r")
                g.lines[-6:] = editor_rows("my total 100", column=3, status=status)
                g.verify(step)
            g.key("ctrl", "k")
            g.lines[-6:] = picker_rows("draft-copy.note")
            g.verify("choose")
            g.type("@temporary/rescue\n")
            g.quit_copy("rescue", g.lines, "@temporary/rescue", "my total 100", 3, volatile=True)
            g.lines[-2:] = ["Save As > @temporary/rescue", "saved revision 1 (volatile)", PROMPT]
            g.verify("rescued")
            g.submit("read", "read @temporary/rescue", "my total 100")
        after = Volume(disk)
        after.verify()
        assert after.generation == v.generation and after.read("home/draft.note") == b"total 100"


def check_power_readonly():
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, exclusive(Path(tmp)):
        folder = Path(tmp)
        image, disk = folder/"grid.img", folder/"volume-0.img"
        devices = prepare_display(folder, image)
        v = Volume(disk)
        packet = encode_mounts([v.identity, 0, 0], [v.identity]*5,
                               [(v.blocks, 0, v.blocks, 1), (0,)*4, (0,)*4],
                               [encode_drive(json.loads((folder/"mounts.json").read_text())["disks"][0]["serial"])])
        make_image(image, GRID_APPS, mounts=packet)
        original = disk.read_bytes()
        name = "grid-power-readonly"
        with monitor() as (flags, execute), boot(name, image, devices+flags) as vm:
            g = Grid(execute, name)
            g.submit("refused", "write note denied", "access denied", "Check access or choose another path.")
            g.type("shutdown\n")
            assert vm.process.wait(timeout=12) == 0
        assert disk.read_bytes() == original


if __name__ == "__main__":
    configure_q35(serial="none")
    check("grid", BUILD / "zosimos.img")
    recovery_image = BUILD / "grid-recovery.img"
    programs = {p: p for p in ("init", "console", "display", "keyboard", "grid", "echo", "filesystem", "files", "probe")}
    make_image(recovery_image, {**programs, "shell": "recovery-shell", "grid-view": "fault-view"})
    check("grid-recovery", recovery_image, True)
    check_sessions("grid-sessions", BUILD / "zosimos.img")
    check_sessions("grid-shells", recovery_image, True)
    check_independence(recovery_image)
    check_command_output()
    check_history()
    check_completion()
    check_paged_completion()
    check_clear()
    check_errors()
    check_jobs()
    check_processes()
    check_editor_stop()
    check_operation_lifetime()
    check_desktop()
    check_desktop(pressure=True)
    check_focus_commit()
    check_stalled_view()
    check_view_budget()
    check_background_failure()
    check_services()
    check_service_capacity()
    check_document_action()
    check_persistent_grid()
    check_working_directory()
    check_document_edits()
    check_verified_reads()
    check_save_as()
    check_workspace_save_as()
    check_live_save()
    check_live_save(copy=True)
    check_stopped_save()
    check_draft_faults()
    check_draft_scope()
    check_durable_drafts()
    check_live_save_fault()
    check_lost_save_reply()
    check_lost_save_reply(scoped=True)
    check_guest_power()
    check_power_flush_failure()
    check_power_readonly()
    check_power_timeout()
    check_interrupted_save(after_root=False)
    check_interrupted_save(after_root=True)
    check_first_publication()
    check_atomic_move()
    check_interrupted_move(after_root=False)
    check_interrupted_move(after_root=True)
    check_interrupted_save(after_root=False, creating=True)
    check_interrupted_save(after_root=True, creating=True)
    check_command_capacity()
    check_refused_creation()
    check_close()
    check_close_capacity()
    check_wrapped_recovery()
    check_status()
    check_queued_release()
    check_repeat()
    check_routing()
