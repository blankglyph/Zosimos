"""Optional regeneration of the bundled diagnostic console font using Pillow.

python3 tools/console_font.py /usr/share/fonts/TTF/DejaVuSansMono.ttf
See user/console/font-license.txt. Normal OS builds use the checked-in masks.
"""
from pathlib import Path
import sys

from PIL import ImageFont


def masks(font):
    for code in range(32, 127):
        mask, (left, top) = font.getmask2(chr(code), mode="L")
        width, height = mask.size
        if not (0 <= left <= 13 - width and 0 <= top <= 28 - height):
            raise ValueError(f"glyph {code} does not fit")
        cell = bytearray(13 * 28)
        for row in range(height):
            start = (top + row) * 13 + left
            cell[start:start + width] = bytes(mask)[row * width:(row + 1) * width]
        yield cell


if __name__ == "__main__":
    face = ImageFont.truetype(sys.argv[1], 20)
    Path("user/console/ascii.bin").write_bytes(b"".join(masks(face)))
