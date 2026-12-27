"""Reference pixels for the two stable slots, independent of window stacking."""
from functools import lru_cache
from pathlib import Path

FONT = (Path(__file__).resolve().parents[1]/"user/console/ascii.bin").read_bytes()


@lru_cache(maxsize=128)
def label(text, paper, ink):
    palette = [bytes((a*i+b*(255-i))//255 for a, b in zip(ink, paper)) for i in range(256)]
    glyphs = [FONT[(ord(c)-32)*364:][:364] for c in text]
    return [b"".join(palette[m] for glyph in glyphs for m in glyph[y:y+13]) for y in range(0, 364, 13)]


def strip(frame, live, active, *, parked=(), enlarged=(), highlight=None, guide=False, warning=None):
    def put(x, y, lines):
        for row, line in enumerate(lines):
            pos = ((y+row)*1920+x)*3
            frame[pos:pos+len(line)] = line

    assert active is None or active in live and active not in parked
    for i in live:
        paper, ink = (44, 60, 80), (229, 238, 248)
        state = "   Alt+Tab"
        if i == active:
            paper, ink = (104, 221, 207), (9, 39, 48)
            state = ">  Min  Back" if i in enlarged else ">  Min  Max"
        if i in parked:
            paper, ink = (25, 37, 54), (186, 205, 227)
            state = " - Minimized"
        if i == highlight:
            paper, ink = (255, 190, 82), (23, 30, 42)
        text = f" {i+1} Terminal {state:14}X "
        assert len(text) == 28
        put(590+i*376, 1052, label(text, paper, ink))
    colors = (23, 37, 53), (227, 235, 249)
    if live:
        put(1342, 1052, label((warning or "Alt+Tab Ctrl+Space H").ljust(20), *colors))
    if guide:
        put(590, 1024, label("  Ctrl+Space then N Minimize   X Max/Back   H Hide keys".ljust(56), *colors))
