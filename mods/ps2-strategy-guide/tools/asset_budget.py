#!/usr/bin/env python3
"""Reports the mod's on-disk size by group and fails when a group outgrows its budget."""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# bytes; code and text are read only while the guide is open (main.lua is the one resident file)
BUDGET = {"main.lua": 8 * 1024, "core": 96 * 1024, "chapters": 80 * 1024, "data": 16 * 1024, "assets": 8 * 1024}


def size(path):
    if os.path.isfile(path):
        return os.path.getsize(path)
    return sum(os.path.getsize(os.path.join(d, f)) for d, _, files in os.walk(path) for f in files)


def main():
    over = 0
    for name, limit in BUDGET.items():
        used = size(os.path.join(ROOT, name))
        over += used > limit
        print("%-10s %7d of %7d bytes%s" % (name, used, limit, "  OVER" if used > limit else ""))
    return 1 if over else 0


if __name__ == "__main__":
    sys.exit(main())
