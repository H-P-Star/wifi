import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from brand.logo import write_icon

write_icon(Path(sys.argv[1]))
