"""Reference pixels for the two stable slots, independent of window stacking."""
from functools import lru_cache
from pathlib import Path

FONT = (Path(__file__).resolve().parents[1]/"user/console/ascii.bin").read_bytes()


@lru_cache(maxsize=128)
def label(text, paper, ink):
    palette = [bytes((a*i+b*(255-i))//255 for a, b in zip(ink, paper)) for i in range(256)]
    glyphs = [FONT[(ord(c)-32)*364:][:364] for c in text]
    return [b"".join(palette[m] for glyph in glyphs for m in glyph[y:y+13]) for y in range(0, 364, 13)]


def start_button(frame, opened=False):
    # The small Mercury mark is centred in a 52 by 28 target.
    paper, ink = bytes((44, 60, 80)), bytes((104, 221, 207))
    if opened:
        paper, ink = ink, bytes((9, 39, 48))
    mark = ("##          ##", " ##        ## ", "  ##      ##  ", "   ########   ",
            "    ######    ", "  ###    ###  ", " ##        ## ", *("##          ##",)*4,
            " ##        ## ", "  ###    ###  ", "    ######    ", *("      ##      ",)*2,
            *("  ##########  ",)*2, *("      ##      ",)*4)
    for y in range(28):
        at = (1052+y)*1920*3
        row = mark[y-3] if 3 <= y < 25 else ""
        frame[at:at+52*3] = b"".join(ink if c == "#" else paper for c in row.center(52))
    return frame


def strip(frame, live, active, *, parked=(), highlight=None, guide=False, warning=None):
    start_button(frame)
    def put(x, y, lines):
        for row, line in enumerate(lines):
            pos = ((y+row)*1920+x)*3
            frame[pos:pos+len(line)] = line

    assert active is None or active in live and active not in parked
    for i in live:
        paper, ink = (44, 60, 80), (229, 238, 248)
        state = ""
        if i == active:
            paper, ink = (104, 221, 207), (9, 39, 48)
        if i in parked:
            paper, ink = (25, 37, 54), (186, 205, 227)
            state = " - Minimized"
        if i == highlight:
            paper, ink = (255, 190, 82), (23, 30, 42)
        text = f" {i+1} Terminal {state:16}"
        assert len(text) == 28
        put(590+i*376, 1052, label(text, paper, ink))
    colors = (23, 37, 53), (227, 235, 249)
    if live and warning:
        put(1342, 1052, label(warning.ljust(20), *colors))
    if guide:
        put(590, 1024, label("  Ctrl+Space then N Minimize   X Max/Back   H Hide keys".ljust(56), *colors))

def title_point(area, button):
    x, y, width, _ = area
    return x+width-112+40*button, y+24


def title_icons(frame, area, restore, ink=(224, 234, 245)):
    """Reference strokes in the retained frame, before occlusion and cursor."""
    def stroke(button, x, y, w, h):
        cx, cy = title_point(area, button)
        for row in range(cy-8+y, cy-8+y+h):
            at = 3*(1920*row+cx-8+x)
            frame[at:at+3*w] = bytes(ink)*w

    stroke(0, 0, 12, 16, 2)
    side = 12 if restore else 16
    if restore:
        stroke(1, 4, 0, 12, 2)
        stroke(1, 4, 2, 2, 2)
        stroke(1, 14, 2, 2, 10)
        stroke(1, 12, 10, 2, 2)
    stroke(1, 0, 16-side, side, 2)
    stroke(1, 0, 14, side, 2)
    for x in (0, side-2):
        stroke(1, x, 16-side, 2, side)
    for y in range(16):
        for x in (y, 15-y):
            stroke(2, max(0, x-1), y, 2 if x in (0, 15) else 3, 1)
