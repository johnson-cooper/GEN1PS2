#!/usr/bin/env python3
"""Static require() closure of the Gen1 Pokemon Red boot path (dev audit tool).
Usage: closure.py <upstream_dir> [root_module ...]
Follows string-literal require("a.b") calls only; dynamic requires are reported separately."""
import os, re, sys
up = sys.argv[1]
roots = sys.argv[2:] or ["src.core.Game"]
pat = re.compile(r'require\s*\(?\s*["\']([\w.\-/]+)["\']')
dyn = re.compile(r'require\s*\(\s*[^"\')\s]')
def path(m):
    p = os.path.join(up, m.replace(".", os.sep))
    for c in (p + ".lua", os.path.join(p, "init.lua")):
        if os.path.isfile(c): return c
seen, order, dynfiles, missing = {}, [], {}, set()
ex = re.compile(os.environ["EXCLUDE"]) if os.environ.get("EXCLUDE") else None
stack = list(roots)
while stack:
    m = stack.pop()
    if m in seen or (ex and ex.search(m)): continue
    f = path(m)
    if not f: missing.add(m); continue
    s = open(f, encoding="utf-8", errors="replace").read()
    seen[m] = (f, len(s.encode()))
    if dyn.search(s): dynfiles[m] = len(dyn.findall(s))
    for r in pat.findall(s): stack.append(r)
tot = sum(v[1] for v in seen.values())
print(f"modules={len(seen)} bytes={tot:,} ({tot/1048576:.1f} MiB source)")
by = {}
for m, (f, n) in seen.items():
    k = ".".join(m.split(".")[:2]); a = by.setdefault(k, [0, 0]); a[0] += 1; a[1] += n
for k, (c, n) in sorted(by.items(), key=lambda x: -x[1][1]): print(f"  {k:28s} {c:4d} files {n/1024:9.0f} KB")
print("dynamic-require files:", len(dynfiles))
print("unresolved (non-file/builtin):", sorted(missing)[:25], len(missing))
if "--list" in os.environ.get("CLOSURE_OPTS", ""):
    for m in sorted(seen): print(m)
