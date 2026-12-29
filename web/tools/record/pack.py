#!/usr/bin/env python3
"""pack.py <raw folder> <id> <out folder> <band>

Packs what main.swift drew into what the page plays: <id>.js (the animal, moving) and <id>/ (its home, as small PNGs).

A pixel is an index into one color table, and each color holds its value in all four lights, so every sky is in the same
frames. A frame is the last one with each row slid sideways by the best few pixels, then runs of new pixels. All little
endian, gzipped, then base64 so a page opened from a folder can load it as a script:

  u16 columns, rows, frames, colors    u8 fps, wide (1: the index is two bytes)
  colors x 16 bytes: rgba at night, dawn, day and dusk (color 0 is clear)
  u32 x 6: the length of each stream below
  shifts  i8, one a row a frame       runs    u16, how many this frame
  skips   varint, pixels kept         lengths varint, pixels new
  low, high   the new pixels' indexes, low bytes then high (high only when wide)
"""
import base64, gzip, json, os, struct, sys
import numpy as np
from PIL import Image

src, name, out, band = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
meta = json.load(open(f"{src}/meta.json")); LIGHTS = ["night", "dawn", "day", "dusk"]
w, rows, fps = meta["columns"], meta["rows"], int(meta["fps"])
J = np.concatenate([np.fromfile(f"{src}/film-{l}", np.uint8).reshape(-1, rows, w, 4) for l in LIGHTS], -1)
# The first frame is the animal at rest, for Reduce Motion: how the first landing ends.
J = np.concatenate([J[meta["loop"] + meta["landing"] - 1][None], J]); n = len(J)

# Only the rows it's ever on.
lit = np.nonzero(J[..., 3::4].any((0, 2, 3)))[0]; top, h = int(lit[0]), int(lit[-1] - lit[0] + 1); J = J[:, top:top + h]
u, ix, count = np.unique(np.ascontiguousarray(J.reshape(-1, 16)).view("V16").ravel(), return_inverse=True, return_counts=True)
ix = ix.ravel(); u = u.view(np.uint8).reshape(-1, 16).astype(np.int16)

# The commonest colors first, and one within `tol` of a color already in takes its place.
tol = int(os.environ.get("TOLERANCE", 3)); table = np.zeros((len(u) + 1, 16), np.int16); k = 1; to = np.zeros(len(u), int)
for i in np.argsort(-count):
    d = np.abs(table[:k] - u[i]).max(1); j = int(d.argmin())
    if d[j] <= tol: to[i] = j
    else: table[k] = u[i]; to[i] = k; k += 1
I = to[ix].reshape(n, h, w).astype(np.int32); wide = k > 256

# Each frame follows the one before it, and a landing follows the moment of the loop it leaves from, so the page can go
# straight there. `cues` is where each landing starts in the last three streams.
L, D = meta["loop"], meta["landing"]; before = np.arange(n) - 1; starts = [1 + L + k * D for k in range(5)]
for turn, f in enumerate(starts): before[f] = turn * L // 5 or L
P = I[before]; P[0] = 0; slides = [0, -2, -1, 1, 2, 3, 4]; preds, cost = [], []
for dx in slides:
    q = np.zeros_like(P)
    if dx > 0: q[:, :, :-dx] = P[:, :, dx:]
    elif dx < 0: q[:, :, -dx:] = P[:, :, :dx]
    else: q = P
    preds.append(q); cost.append((q != I).sum(-1) + (2 if dx else 0))
best = np.stack(cost).argmin(0); Q = np.choose(best[..., None], preds); shifts = np.array(slides, np.int8)[best]

def varint(x):
    x = np.asarray(x, int); hi = x >> 7; lo = (x & 127) | ((hi > 0) << 7)
    assert hi.max(initial=0) < 256
    return np.stack([lo, hi], -1).astype(np.uint8)[np.stack([np.ones(len(x), bool), hi > 0], -1)].tobytes()

runs, skips, lengths, vals, cues = [], [], [], [], []; seen = [0, 0, 0]
for f in range(n):
    if f in starts: cues.append(list(seen))
    a = I[f].ravel(); nz = np.nonzero(Q[f].ravel() != a)[0]
    if not len(nz): runs.append(0); continue
    cut = np.nonzero(np.diff(nz) > 1)[0]
    s = nz[np.concatenate([[0], cut + 1])]; e = nz[np.concatenate([cut, [len(nz) - 1]])] + 1
    runs.append(len(s)); skips.append(s - np.concatenate([[0], e[:-1]])); lengths.append(e - s); vals.append(a[nz])
    seen = [seen[0] + len(varint(skips[-1])), seen[1] + len(varint(lengths[-1])), seen[2] + len(nz)]
v = np.concatenate(vals)
streams = [shifts.tobytes(), np.array(runs, "<u2").tobytes(), varint(np.concatenate(skips)), varint(np.concatenate(lengths)),
           (v & 255).astype(np.uint8).tobytes(), (v >> 8).astype(np.uint8).tobytes() if wide else b""]
# The shaders hand colors over already times their alpha; a canvas wants them plain.
T = table[:k].reshape(k, 4, 4).astype(float); al = np.maximum(T[..., 3:], 1) / 255
T[..., :3] = np.clip(np.round(T[..., :3] / al), 0, 255); T[T[..., 3] == 0] = 0
body = struct.pack("<HHHHBB", w, h, n, k, fps, wide) + T.astype(np.uint8).tobytes() + struct.pack("<6I", *map(len, streams)) + b"".join(streams)
pack = gzip.compress(body, 9, mtime=0)

# How far each joint is from an ordinary step: the most any patch of 18 by 12 changes.
G = J[..., 8:11].astype(np.int16).mean(-1).astype(np.float32); bw, bh = w // 18 * 18, h // 12 * 12
def differ(a, b): return float(np.abs(G[a, :bh, :bw] - G[b, :bh, :bw]).reshape(bh // 12, 12, bw // 18, 18).mean((1, 3)).max())
steps = [differ(i, i + 1) for i in range(1, L)]
joints = [differ(L, 1)] + [differ(j * L // 5 if j else L, 1 + L + j * D) for j in range(5)]
print(f"{name}: {n} frames, {k} colors, {len(pack) / 1024:.0f} KB. An ordinary step changes {np.median(steps):.0f}, at the most {max(steps):.0f}; the joints", [round(j) for j in joints])

os.makedirs(f"{out}/{name}", exist_ok=True)
def png(a, path): Image.fromarray(a).save(path, optimize=True)
def small(a, path):  # flat pixel art: a palette of its own, and no loss
    im = Image.fromarray(a[..., :3] if a[..., 3].min() == 255 else a)
    if im.mode == "RGB" and len(np.unique(a.reshape(-1, 4), axis=0)) <= 256: im = im.convert("P", palette=Image.ADAPTIVE, colors=256)
    im.save(path, optimize=True)

land = 0
if meta["land"]:
    # The land made to repeat (CardStage.Land): the length that meets itself best, cut where its two ends differ least.
    lap, cols = 40, 322; W = np.stack([np.fromfile(f"{src}/land-{l}", np.uint8).reshape(rows, cols, 4) for l in LIGHTS])
    band = min(band, rows); B = W[:, rows - band:].astype(np.int32); found = None
    for length in range(110, min(230, cols - lap) + 1):
        c = np.abs(B[:, :, :lap] - B[:, :, length:length + lap]).sum((0, 3)); cost = c[0].copy(); back = []
        for y in range(1, band):
            pad = np.pad(cost, 2, constant_values=1 << 29); win = np.stack([pad[i:i + lap] for i in range(5)]); b = win.argmin(0)
            back.append(np.arange(lap) + b - 2); cost = c[y] + win.min(0)
        end = int(cost.argmin())
        if found is None or cost[end] < found[0]:
            line = [end]
            for b in reversed(back): line.append(int(b[line[-1]]))
            found = (cost[end], length, line[::-1])
    _, land, line = found
    for i, l in enumerate(LIGHTS):
        strip = np.zeros((band, land, 4), np.uint8)
        for y in range(band):
            xs = np.arange(land); strip[y] = B[i, y, np.where(xs < line[y], xs + land, xs)]
        small(strip, f"{out}/{name}/land-{l}.png")
for l in LIGHTS:
    small(np.fromfile(f"{src}/home-{l}", np.uint8).reshape(-1, w, 4), f"{out}/{name}/home-{l}.png")
    small(np.fromfile(f"{src}/rest-{l}", np.uint8).reshape(-1, 128, 4), f"{out}/{name}/rest-{l}.png")

# Whole lengths of the land in each turn of the loop, so it joins too.
speed = max(round(meta["land"] * 5 / land), 1) * land / meta["length"] if land else 0
info = dict(top=top, loop=L, seconds=meta["length"], landing=D, cues=cues, land=land, band=band if land else 0, speed=round(speed, 3), sink=meta["sink"])
with open(f"{out}/{name}.js", "w") as f:
    f.write(f"/* The {name}, recorded from the Halfwild app by tools/record. MIT License. */\nHalfwild.films.{name} = {{ ...{json.dumps(info)}, pack: \"{base64.b64encode(pack).decode()}\" }};\n")
