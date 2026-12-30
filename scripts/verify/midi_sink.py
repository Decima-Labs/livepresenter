#!/usr/bin/env python3
import sys
from pathlib import Path

path = Path(sys.argv[1])
print(path.read_text() if path.exists() else "", end="")
