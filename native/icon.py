"""Build the WifiOwn icon at Windows shell and high-DPI sizes."""
import math
import struct
import sys
from pathlib import Path

SIZES = (16, 24, 32, 48, 64, 128, 256)


def pixel(x, y):
    """Return a BGRA sample in the icon's 32-unit coordinate system."""
    corner_x = max(8 - x, x - 24, 0)
    corner_y = max(8 - y, y - 24, 0)
    if corner_x * corner_x + corner_y * corner_y > 7 * 7:
        return (0, 0, 0, 0)

    dx, dy = x - 16, y - 23
    radius = math.hypot(dx, dy)
    arc = dy < 0 and abs(dx) <= -dy * 1.25
    if radius < 1.65 or (arc and any(abs(radius - ring) <= 1.05 for ring in (5.8, 10, 14.2))):
        return (255, 255, 255, 255)
    return (235, 99, 37, 255)


def bitmap(size):
    pixels = bytearray()
    scale = 32 / size
    offsets = (1 / 6, 0.5, 5 / 6)
    for y in reversed(range(size)):
        for x in range(size):
            samples = [pixel((x + dx) * scale, (y + dy) * scale)
                       for dy in offsets for dx in offsets]
            covered = [sample for sample in samples if sample[3]]
            if covered:
                bgr = [round(sum(sample[i] for sample in covered) / len(covered)) for i in range(3)]
                pixels.extend((*bgr, round(255 * len(covered) / len(samples))))
            else:
                pixels.extend((0, 0, 0, 0))

    row_size = ((size + 31) // 32) * 4
    mask = bytearray(row_size * size)
    for y in range(size):
        for x in range(size):
            if pixels[(y * size + x) * 4 + 3] == 0:
                mask[y * row_size + x // 8] |= 0x80 >> (x % 8)
    header = struct.pack('<IiiHHIIiiII', 40, size, size * 2, 1, 32, 0, len(pixels), 0, 0, 0, 0)
    return header + pixels + mask


def write_icon(path):
    entries = bytearray()
    images = bytearray()
    offset = 6 + 16 * len(SIZES)
    for size in SIZES:
        image = bitmap(size)
        entries.extend(struct.pack('<BBBBHHII', size % 256, size % 256, 0, 0, 1, 32, len(image), offset))
        images.extend(image)
        offset += len(image)
    path.write_bytes(struct.pack('<HHH', 0, 1, len(SIZES)) + entries + images)


if __name__ == '__main__':
    write_icon(Path(sys.argv[1]))
