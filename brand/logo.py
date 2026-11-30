"""Build the WifiOwn icon at Windows shell and high-DPI sizes."""
import math
import struct
import zlib

SIZES = (16, 24, 32, 48, 64, 128, 256)


def pixel(x, y):
    """Return a BGRA sample in the icon's 32-unit coordinate system."""
    corner_x = max(8 - x, x - 24, 0)
    corner_y = max(8 - y, y - 24, 0)
    if corner_x * corner_x + corner_y * corner_y > 7 * 7:
        return (0, 0, 0, 0)

    dx, dy = x - 10, y - 22
    radius = math.hypot(dx, dy)
    if radius <= 2.1:
        return (183, 250, 99, 255)
    for ring, color in ((7.2, (223, 239, 107, 255)), (13, (254, 243, 224, 255))):
        if ((dx >= 0 and dy <= 0 and abs(radius - ring) <= 1.2) or
                math.hypot(dx, dy + ring) <= 1.2 or math.hypot(dx - ring, dy) <= 1.2):
            return color
    return (40, 24, 15, 255)

def raster(size):
    pixels = bytearray()
    scale = 32 / size
    offsets = (1 / 6, 0.5, 5 / 6)
    for y in range(size):
        for x in range(size):
            samples = [pixel((x + dx) * scale, (y + dy) * scale)
                       for dy in offsets for dx in offsets]
            covered = [sample for sample in samples if sample[3]]
            if covered:
                bgr = [round(sum(sample[i] for sample in covered) / len(covered)) for i in range(3)]
                pixels.extend((*bgr, round(255 * len(covered) / len(samples))))
            else:
                pixels.extend((0, 0, 0, 0))

    return pixels


def bitmap(size):
    image = raster(size)
    stride = size * 4
    pixels = b''.join(image[y * stride:(y + 1) * stride] for y in reversed(range(size)))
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


def write_png(path, size):
    image = raster(size)
    # PNG stores RGBA, while the shared raster uses BGRA for the Windows icon.
    for offset in range(0, len(image), 4):
        image[offset], image[offset + 2] = image[offset + 2], image[offset]
    stride = size * 4
    scanlines = b''.join(b'\0' + image[y * stride:(y + 1) * stride] for y in range(size))

    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))

    header = struct.pack('>IIBBBBB', size, size, 8, 6, 0, 0, 0)
    path.write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header) +
                     chunk(b'IDAT', zlib.compress(scanlines)) + chunk(b'IEND', b''))
