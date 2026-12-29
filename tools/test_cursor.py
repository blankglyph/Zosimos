"""Independent native RGB examples, shared by the paired guest and its two windows."""
import unittest
from unittest.mock import patch

from desktop_pixels import start_button
import test_grid as grid

# Row lengths through the stem, then the five cut-out rows. Black ink is
# 'X', white is 'o'. Coordinates are offsets from the actual hit pixel.
ARROW = tuple("X"+"o"*(n-2)+"X" if n > 1 else "X" for n in range(1, 11)) + (
    "XoooooXXXXX", "XooXooX", "XoX XooX", "XX  XooX", "     XooX", "      XX")
BEAM = ("oooo oooo", "oXXXoXXXo", "oooXXXooo", "  ooXoo  ",
        *(["   oXo   "]*7), "  ooXoo  ", "oooXXXooo", "oXXXoXXXo", "oooo oooo")
W, H = 1920, 1080
DESKTOP = bytes.fromhex("1b2839")


# Masks around the hotspot, encoded independently of guest glyph data.
EW = ("   o   o   ", "  oXo oXo  ", " oXoooooXo ", "oXXXXXXXXXo")
EW += EW[-2::-1]
NS = tuple("".join(row) for row in zip(*EW))
NW_SE = (" ooooo     ", "oXXXXXo    ", "oXXooo     ", "oXoXo      ", "oXooXo   o ",
         "oXo oXo oXo")
NW_SE += tuple(row[::-1] for row in NW_SE[-2::-1])
NE_SW = tuple(row[::-1] for row in NW_SE)


def overlay(clean, x, y, *, text=False, resize=None):
    assert len(clean) == W*H*3 and 0 <= x < W and 0 <= y < H
    wanted = bytearray(clean)
    shape, dx, dy = (BEAM, 4, 7) if text else (ARROW, 0, 0)
    if resize:
        shape, dx, dy = resize, len(resize[0])//2, len(resize)//2
    for j, row in enumerate(shape, y-dy):
        for i, cell in enumerate(row, x-dx):
            if cell != " " and 0 <= i < W and 0 <= j < H:
                at = (j*W+i)*3
                wanted[at:at+3] = bytes(3) if cell == "X" else b"\xff"*3
    return wanted


def native_pixels(g, clean, move, present=None):
    """No text changes during this sequence. Compare every pixel after each move."""
    # Cross the header, outer and inner borders, the gap and both cell
    # boundaries. The last text point covers the active shell's caret.
    path = [(0, 0), (1919, 0), (0, 1079), (1918, 1078), (1919, 1079),
            (270, 368), (929, 711), (930, 711), (989, 368), (990, 368), (1649, 711),
            (314, 459), (313, 460), (314, 460), (885, 683), (886, 683), (885, 684),
            (1034, 460), (1605, 683), (1282, 681), (1919, 1079)]
    edges = {(270, 368): NW_SE, (929, 711): NW_SE, (990, 368): NW_SE, (1649, 711): NW_SE,
             (270, 711): NE_SW, (929, 368): NE_SW, (270, 500): EW, (1600, 711): NS}
    path[11:11] = list(edges)[4:]
    # The right draft is "zosimos> echo right". Its caret is on row 7.
    for step, (x, y) in enumerate(path):
        text = 460 <= y < 684 and (314 <= x < 886 or 1034 <= x < 1606)
        move(x, y)
        expected = overlay(clean, x, y, text=text, resize=edges.get((x, y)))
        frame = g.verify_pixels(f"native-{step}-{x}-{y}", [(0, expected)], timeout=5)
        if present:
            present(frame)
    print("Native pixels verified across", len(path), "positions, six shapes and both terminals", flush=True)


def reopen_cursor(g, move, click, present=None):
    """Keep one draft and the same hotspot through the empty desktop."""
    def check(step, expected):
        frame = g.verify_pixels("reopen-"+step, [(0, expected)], timeout=5)
        if present:
            present(frame)

    # Obtain both reference frames before pointing. A layout change by
    # itself must never make a hidden cursor appear or activate the view.
    g.type("echo kept")
    g.lines[-1] += "echo kept"
    active = g.verify("reopen-draft")
    empty = start_button(grid.empty_desktop())
    g.key("ctrl", "w")
    check("hidden", empty)
    g.key("ctrl", "ret")
    inactive = g.verify("reopen-inactive", focused=False)
    g.key("ctrl", "bracket_right")
    check("hidden-active", active)

    # The text point crosses the shortcut itself and becomes an I-beam
    # again. The final pixel leaves exactly one pixel of the arrow visible.
    for label, x, y, text in (("click", 660, 505, False), ("text", 960, 540, True),
                              ("edge", 1919, 1079, False), ("keys", 660, 505, False)):
        move(x, y)
        aimed = overlay(active, x, y, text=text)
        check(label+"-aim", aimed)
        g.key("ctrl", "w")
        check(label+"-empty", overlay(empty, x, y))
        g.key("ctrl", "ret")
        check(label+"-before", overlay(inactive, x, y, text=text))
        if label == "click":
            click(x, y)
        else:
            g.key("ctrl", "bracket_right")
        check(label+"-active", aimed)
    if present:
        # Leaving the presenter withdraws the cursor. A keyboard-only
        # repaint must not resurrect it or require another pointer report.
        move(W, 505)
        check("leave", active)
        g.key("ctrl", "w")
        check("leave-empty", empty)
        g.key("ctrl", "ret")
        check("leave-inactive", inactive)
        g.key("ctrl", "bracket_right")
        check("leave-active", active)
    g.key("ret")
    g.lines += ["kept", grid.PROMPT]
    g.verify("reopen-once")
    print("Stationary cursor verified before selection, after click and keyboard activation, draft submitted once",
          flush=True)


class CursorPixels(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.clean = DESKTOP*(W*H)
        cls.g = object.__new__(grid.Grid)
        cls.g.name, cls.g.lines, cls.g.execute = "pixels", [], None

    def matches(self, frame, x, y, *, text=False):
        samples = grid.pointer_tip(x, y, text=text)
        self.assertTrue(samples)
        for at, run in samples:
            self.assertTrue(run and 0 <= at <= len(frame)-len(run))
            self.assertEqual(at//(W*3), (at+len(run)-1)//(W*3))
        with patch.object(grid, "capture", return_value=frame):
            return self.g.verify_pixels("tip", samples, timeout=-1)

    def test_clipped(self):
        for x in (0, 1, 300, 1908, 1917, 1918, 1919):
            for y in (0, 505, 1064, 1077, 1078, 1079):
                with self.subTest(x=x, y=y):
                    frame = overlay(self.clean, x, y)
                    self.assertIs(self.matches(frame, x, y), frame)
                    frame[(W*y+x)*3] ^= 1
                    with self.assertRaisesRegex(AssertionError, "pixels tip: expected"):
                        self.matches(frame, x, y)

    def test_bottom_rim(self):
        clean = start_button(bytearray(self.clean))
        for x, y in ((0, 1079), (1918, 1078), (1919, 1079), (1919, 1040)):
            frame = overlay(clean, x, y)
            for at, run in grid.pointer_tip(x, y, floating=True):
                self.assertEqual(frame[at:at+len(run)], run)

    def test_neighbor_is_not_the_corner(self):
        for a, b in (((1919, 1079), (1918, 1078)), ((1918, 1078), (1919, 1079)),
                     ((1919, 1079), (1919, 1078)), ((1919, 1079), (1918, 1079))):
            with self.assertRaisesRegex(AssertionError, "pixels tip: expected"):
                self.matches(overlay(self.clean, *b), *a)

    def test_missing_interior_and_outline(self):
        for text in (False, True):
            frame = overlay(self.clean, 700, 505, text=text)
            self.matches(frame, 700, 505, text=text)
            for at, run in grid.pointer_tip(700, 505, text=text):
                for i in range(at, at+len(run), 3):
                    frame[i] ^= 1
                    with self.assertRaisesRegex(AssertionError, "pixels tip: expected"):
                        self.matches(frame, 700, 505, text=text)
                    frame[i] ^= 1

    def test_outside(self):
        for p in ((-1, 0), (0, -1), (W, 0), (0, H)):
            with self.assertRaises(ValueError):
                grid.pointer_tip(*p)


if __name__ == "__main__":
    unittest.main()
