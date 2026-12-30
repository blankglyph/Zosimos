"""Reference pixels for the two stable slots, independent of window stacking."""
from functools import lru_cache
from pathlib import Path

FONT = (Path(__file__).resolve().parents[1]/"user/console/ascii.bin").read_bytes()


@lru_cache(maxsize=128)
def label(text, paper, ink):
    palette = [bytes((a*i+b*(255-i))//255 for a, b in zip(ink, paper)) for i in range(256)]
    glyphs = [FONT[(ord(c)-32)*364:][:364] for c in text]
    return [b"".join(palette[m] for glyph in glyphs for m in glyph[y:y+13]) for y in range(0, 364, 13)]


def blend(base, tint, weight):
    return bytes((a*(256-weight) + b*weight)//256 for a,b in zip(base, tint))


def bar_row(y):
    if y < 3:
        return bytes((137,163,185))
    if y >= 37:
        return bytes((15,25,39))
    return bytes((49,68,89))


def bevel(width, height, color, down):
    # Pick a uniform colour by distance to the nearest edge.
    pale, dark = (222,246,255), (4,13,25)
    top, left = blend(color,pale,140), blend(color,pale,90)
    bottom, right = blend(color,dark,210), blend(color,dark,154)
    if down:
        top, left, bottom, right = bottom, right, top, left
    def pixel(x,y):
        nearest = min(x, width-x-1, y, height-y-1)
        if nearest >= 3:
            return bytes(color)
        if nearest == y:
            return top
        if nearest == height-y-1:
            return bottom
        return left if nearest == x else right
    return [bytearray(b"".join(pixel(x,y) for x in range(width))) for y in range(height)]


horns = ("##        ##", "##        ##", " ##      ## ", "  ##    ##  ")
arc = ("   ######   ", "  ########  ", " ###    ### ", " ##      ## ")
ring = arc + ("##        ##",)*4 + arc[::-1]
stem = ("     ##     ",)
MERCURY = horns + ring + stem*2 + ("  ########  ",)*2 + stem*3


@lru_cache(maxsize=2)
def bar(opened=False):
    frame = bytearray(b"".join(bar_row(i)*1920 for i in range(40)))
    button = bevel(32, 32, (88,178,173) if opened else (112,207,199), opened)
    for offset, color in ((1, (194,251,238)), (0, (11,46,55))):
        for y, line in enumerate(MERCURY, 4+opened+offset):
            for x, c in enumerate(line, 10+opened+offset):
                if c == "#":
                    button[y][3*x:3*x+3] = bytes(color)
    for y, row in enumerate(button, 4):
        pos = (y*1920+4)*3
        frame[pos:pos+32*3] = row
    return bytes(frame)


def start_button(frame, opened=False):
    frame[1040*1920*3:] = bar(opened)
    return frame


@lru_cache(maxsize=32)
def task_rows(i, down, parked, highlight):
    paper, ink = (64,88,111), (239,246,253)
    if down:
        paper, ink = (104,221,207), (9,39,48)
    if parked:
        paper, ink = (40,55,74), (195,213,233)
    if highlight:
        paper, ink = (255,190,82), (23,30,42)
    rows = bevel(364, 28, paper, down)
    name = "3 App" if i == 2 else f"{i+1} Terminal"
    text = f" {name:12}" + ("- Minimized" if parked else "")
    for x, c in enumerate(text):
        glyph = FONT[(ord(c)-32)*364:][:364]
        for j, amount in enumerate(glyph):
            if amount:
                y, col = divmod(j, 13)
                at = 3*(13*x+col+down)
                row = rows[y+1+down]
                row[at:at+3] = bytes((a*(255-amount)+b*amount)//255 for a,b in zip(row[at:at+3], ink))
    return tuple(bytes(r) for r in rows)


def strip(frame, live, active, *, parked=(), highlight=None, guide=False, warning=None, third=False):
    start_button(frame)
    def put(x, y, lines):
        for row, line in enumerate(lines):
            pos = ((y+row)*1920+x)*3
            frame[pos:pos+len(line)] = line

    assert active is None or active in live and active not in parked
    left = 402 if third else 590
    for i in live:
        put(left+i*376, 1046, task_rows(i, i == active, i in parked, i == highlight))
    colors = (23, 37, 53), (227, 235, 249)
    if live and warning:
        put(1342, 1046, label(warning.ljust(20), *colors))
    if guide:
        put(590, 1012, label("  Ctrl+Space then N Minimize   X Max/Back   H Hide keys".ljust(56), *colors))

def title_point(area, button):
    x, y, width, _ = area
    return x+width-93+34*button, y+20


FOCUSED_TITLE = (19, 110, 111)
INACTIVE_TITLE = (52, 72, 94)


def window_edges(frame, area, paper, accent):
    x, y, w, h = area
    top, left = bytes(accent), blend(paper, (222,246,255), 90)
    bottom, right = (blend(paper, (4,13,25), n) for n in (210,154))
    def paint(col, row, run):
        at = ((y+row)*1920+x+col)*3
        frame[at:at+len(run)] = run

    for row in range(h):
        d = min(row, h-1-row, 3)
        if d < 3:
            paint(d, row, (top if row < 3 else bottom)*(w-2*d))
        if d:
            paint(0, row, left*d)
            paint(w-d, row, right*d)
    for row in range(37, h-5):
        paint(3, row, bytes(paper)*2)
        paint(w-5, row, bytes(paper)*2)
    for row in (h-5, h-4):
        paint(3, row, bytes(paper)*(w-6))
    # Walk outwards from the content bounds, reversing each facet's light.
    for layer in range(1, 4):
        col = 8-layer
        first, last = 40-layer, h-1-col
        paint(col, first, bottom*(w-2*col))
        paint(col, last, top*(w-2*col))
        for row in range(first+1, last):
            paint(col, row, right)
            paint(w-1-col, row, left)


@lru_cache(maxsize=2)
def title_face(down):
    return bevel(30, 30, (64,88,111), down)


def title_icons(frame, area, restore, pressed=None):
    """Reference strokes in the retained frame, before occlusion and cursor."""
    ink = (239,246,253)
    for button in range(3):
        cx, cy = title_point(area, button)
        for row, pixels in enumerate(title_face(button == pressed), cy-15):
            start = 3*(1920*row+cx-15)
            frame[start:start+len(pixels)] = pixels

    def stroke(button, x, y, w, h):
        cx, cy = title_point(area, button)
        if button == pressed:
            cx += 1
            cy += 1
        for row in range(cy-7+y, cy-7+y+h):
            at = 3*(1920*row+cx-7+x)
            frame[at:at+3*w] = bytes(ink)*w

    stroke(0, 0, 10, 14, 2)
    side = 10 if restore else 14
    if restore:
        stroke(1, 4, 0, 10, 2)
        stroke(1, 4, 2, 2, 2)
        stroke(1, 12, 2, 2, 8)
        stroke(1, 10, 8, 2, 2)
    stroke(1, 0, 14-side, side, 2)
    stroke(1, 0, 12, side, 2)
    for x in (0, side-2):
        stroke(1, x, 14-side, 2, side)
    for y in range(14):
        for x in (y, 13-y):
            stroke(2, max(0, x-1), y, 2 if x in (0, 13) else 3, 1)
