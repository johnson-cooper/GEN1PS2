#!/usr/bin/env python3
"""Structural check of the guide's content (no game data needed): index, article files, objectives and section links.
Map, species and trainer ids are checked against the real game data by tests/run.lua."""
import io
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DIRECTIVES = {"map", "obj", "sprite", "leader", "team", "shop", "gift", "mon", "see", "wild", "if", "ifnot", "find", "missing"}


def read(*parts):
    with io.open(os.path.join(ROOT, *parts), encoding="utf-8") as f:
        return f.read()


def main():
    errors, articles, chapter = [], {}, None
    for line in read("data", "index.txt").splitlines():
        m = re.match(r"C (\d+) ", line)
        if m:
            chapter = int(m.group(1))
        m = re.match(r"A (\S+) ", line)
        if m:
            if m.group(1) in articles:
                errors.append("duplicate section " + m.group(1))
            articles[m.group(1)] = chapter
    objectives = {}
    for line in read("data", "objectives.txt").splitlines():
        if line and not line.startswith("#"):
            parts = line.split("|")
            if len(parts) != 5 or parts[2] not in ("R", "O"):
                errors.append("bad objective line: " + line)
                continue
            objectives[parts[0]] = parts[1]
            if parts[1] not in articles:
                errors.append("objective %s points to unknown section %s" % (parts[0], parts[1]))
    seen = set()
    for art, ch in articles.items():
        rel = "chapters/ch%02d/%s.txt" % (ch, art)
        seen.add(rel)
        if not os.path.isfile(os.path.join(ROOT, rel)):
            errors.append("missing file " + rel)
            continue
        for n, line in enumerate(read(rel).splitlines(), 1):
            m = re.match(r"@(\w+)\s*(.*)$", line)
            if not m:
                continue
            name, arg = m.groups()
            where = "%s:%d" % (rel, n)
            if name not in DIRECTIVES:
                errors.append(where + " unknown directive @" + name)
            elif name == "see":
                errors += [where + " unknown section " + a for a in re.split(r"[,\s]+", arg) if a and a not in articles]
            elif name == "obj" and arg not in objectives:
                errors.append(where + " unknown objective " + arg)
    for folder, _, files in os.walk(os.path.join(ROOT, "chapters")):
        for f in files:
            rel = os.path.relpath(os.path.join(folder, f), ROOT).replace("\\", "/")
            if rel not in seen:
                errors.append("file not in the index: " + rel)
    for e in errors:
        print("ERROR", e)
    print("%d sections, %d objectives, %d errors" % (len(articles), len(objectives), len(errors)))
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
