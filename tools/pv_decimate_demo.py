# Decimation demo for PotatoVoxel headless output: cull unseen faces, merge coplanar same-colour cells, render before/after.
import sys, math
from PIL import Image, ImageDraw
src, tex, out = sys.argv[1], sys.argv[2], sys.argv[3]
A = math.radians(float(sys.argv[4]) if len(sys.argv) > 4 else 35)
im = Image.open(tex).convert("RGBA"); W, H = im.size
S = 4
quads = []
for ln in open(src):
    v = ln.split()
    if len(v) < 21: continue
    f = list(map(float, v))
    c = [f[0:3], f[3:6], f[6:9], f[9:12]]; uv = [f[12:14], f[14:16], f[16:18], f[18:20]]
    quads.append((c, uv, f[20]))
def normal(c):
    a = [c[1][i]-c[0][i] for i in range(3)]; b = [c[3][i]-c[0][i] for i in range(3)]
    return (a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0])
# winding sign: ground quads (all y == 0 lowest) should face up
g = [q for q in quads if all(abs(p[1]) < 1e-6 for p in q[0])]
sgn = 1 if sum(normal(q[0])[1] for q in g) > 0 else -1
view = (0, math.sin(A), math.cos(A))
def facing(c):
    n = normal(c); return sgn*(n[0]*view[0]+n[1]*view[1]+n[2]*view[2])
def col(q, u, v):
    # texel colour at uv (atlas fractions)
    px = min(W-1, max(0, int(u*W))); py = min(H-1, max(0, int(v*H)))
    r, g_, b, a = im.getpixel((px, py)); s = q[2]
    return (int(r*s), int(g_*s), int(b*s), a)
vis = [q for q in quads if facing(q[0]) > 1e-6]
ground = [q for q in vis if all(abs(p[1]) < 1e-6 for p in q[0])]
raised = [q for q in vis if q not in ground] if False else [q for q in vis if not all(abs(p[1]) < 1e-6 for p in q[0])]
print("quads total", len(quads), "visible", len(vis), "raised visible", len(raised), "ground", len(ground))
# cell grid per axis-aligned plane
def classify(c):
    xs = {round(p[0], 3) for p in c}; ys = {round(p[1], 3) for p in c}; zs = {round(p[2], 3) for p in c}
    if len(ys) == 1: return ("y", ys.pop())
    if len(zs) == 1: return ("z", zs.pop())
    if len(xs) == 1: return ("x", xs.pop())
    return None
planes = {}; slanted = []
for q in raised:
    k = classify(q[0])
    if k is None: slanted.append(q); continue
    planes.setdefault(k, []).append(q)
cells_all = []
rects = []  # (axis, coord, a0,a1,b0,b1, colour)
cells_orig = 0
for (ax, cv), qs in planes.items():
    cells = {}
    for q in qs:
        c = q[0]
        if ax == "y": a = [p[0] for p in c]; b = [p[2] for p in c]
        elif ax == "z": a = [p[0] for p in c]; b = [p[1] for p in c]
        else: a = [p[2] for p in c]; b = [p[1] for p in c]
        a0, a1, b0, b1 = int(round(min(a))), int(round(max(a))), int(round(min(b))), int(round(max(b)))
        na, nb = max(1, a1-a0), max(1, b1-b0)
        e1 = [c[1][i]-c[0][i] for i in range(3)]; e3 = [c[3][i]-c[0][i] for i in range(3)]
        l1 = sum(t*t for t in e1) or 1; l3 = sum(t*t for t in e3) or 1
        for i in range(na):
            for j in range(nb):
                if ax == "y": pt = (a0+i+.5, cv, b0+j+.5)
                elif ax == "z": pt = (a0+i+.5, b0+j+.5, cv)
                else: pt = (cv, b0+j+.5, a0+i+.5)
                d0 = [pt[k]-c[0][k] for k in range(3)]
                s_ = sum(d0[k]*e1[k] for k in range(3))/l1; t_ = sum(d0[k]*e3[k] for k in range(3))/l3
                u = q[1][0][0]+s_*(q[1][1][0]-q[1][0][0])+t_*(q[1][3][0]-q[1][0][0])
                v = q[1][0][1]+s_*(q[1][1][1]-q[1][0][1])+t_*(q[1][3][1]-q[1][0][1])
                cells[(a0+i, b0+j)] = col(q, u, v)
    cells_orig += len(cells)
    cells_all += [(ax, cv, i, i+1, j, j+1, c_) for (i, j), c_ in cells.items()]
    # greedy merge
    left = dict(cells)
    for (i, j) in sorted(left):
        pass
    done = set()
    for (i, j) in sorted(cells, key=lambda t: (t[1], t[0])):
        if (i, j) in done: continue
        cc = cells[(i, j)]; w = 1
        while cells.get((i+w, j)) == cc and (i+w, j) not in done: w += 1
        h = 1
        while all(cells.get((i+k, j+h)) == cc and (i+k, j+h) not in done for k in range(w)): h += 1
        for k in range(w):
            for m in range(h): done.add((i+k, j+m))
        rects.append((ax, cv, i, i+w, j, j+h, cc))
print("raised axis-aligned quads", sum(len(v) for v in planes.values()), "-> cells", cells_orig, "-> merged rects", len(rects), "| slanted kept", len(slanted))
xs = [p[0] for q in vis for p in q[0]]; zs = [p[2] for q in vis for p in q[0]]; ys = [p[1] for q in vis for p in q[0]]
x0, z0 = min(xs), min(zs); ca, sa = math.cos(A), math.sin(A)
def P(x, y, z): return ((x-x0)*S, (z*ca - y*sa - (z0*ca - max(ys)*sa))*S)
Wd = int((max(xs)-x0)*S)+2; Hd = int(((max(zs)*ca) - (z0*ca - max(ys)*sa) + 0)*S)+2
def render(items, path):
    img = Image.new("RGBA", (Wd, Hd), (40, 60, 40, 255)); d = ImageDraw.Draw(img)
    for key, poly, colr in sorted(items, key=lambda t: t[0]): d.polygon(poly, fill=colr, outline=None)
    img.convert("RGB").save(path)
def depth(x, y, z): return x*0 + y*view[1] + z*view[2]
def corners(r):
    ax, cv, a0, a1, b0, b1, cc = r
    if ax == "y": return [(a0, cv, b0), (a1, cv, b0), (a1, cv, b1), (a0, cv, b1)]
    if ax == "z": return [(a0, b0, cv), (a1, b0, cv), (a1, b1, cv), (a0, b1, cv)]
    return [(cv, b0, a0), (cv, b0, a1), (cv, b1, a1), (cv, b1, a0)]
def item(cs, colr):
    d_ = sum(depth(*p) for p in cs)/len(cs); return (d_, [P(*p) for p in cs], colr)
base = [item([tuple(p) for p in q[0]], col(q, sum(u for u, v in q[1])/4, sum(v for u, v in q[1])/4)) for q in ground]
orig_items = list(base)
for r in cells_all: orig_items.append(item(corners(r), r[6]))
for q in slanted: orig_items.append(item([tuple(p) for p in q[0]], col(q, sum(u for u, v in q[1])/4, sum(v for u, v in q[1])/4)))
dec_items = list(base) + [item(corners(r), r[6]) for r in rects]
for q in slanted: dec_items.append(item([tuple(p) for p in q[0]], col(q, sum(u for u, v in q[1])/4, sum(v for u, v in q[1])/4)))
render(orig_items, out+"_before.png"); render(dec_items, out+"_after.png")
a = Image.open(out+"_before.png"); b = Image.open(out+"_after.png")
sbs = Image.new("RGB", (a.width*2+10, a.height), (255, 255, 255)); sbs.paste(a, (0, 0)); sbs.paste(b, (a.width+10, 0)); sbs.save(out+"_sbs.png")
print("saved", out+"_sbs.png", sbs.size)
