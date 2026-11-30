import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from build_launcher import icon_bitmap

bitmap = icon_bitmap()
header = struct.pack('<HHHBBBBHHII', 0, 1, 1, 32, 32, 0, 0, 1, 32, len(bitmap), 22)
Path(sys.argv[1]).write_bytes(header + bitmap)
