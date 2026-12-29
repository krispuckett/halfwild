"""sheet.py <raw folder> <out folder>: one PNG for each animal and light, and pieces.js, which says where each piece is on it."""
import json, sys
import numpy as np
from PIL import Image
src, out = sys.argv[1:3]
A, L = "wren crow whale dolphin wolf lion bat corgi".split(), ["night", "dawn", "day", "dusk"]
W, H, LAP, info = 560, 64, 60, {}
for k, name in enumerate(A):
    n = 6 if k in (2, 3) else 5
    raw = {l: [np.fromfile(f"{src}/{k}-{l}-{i}.raw", np.uint8).reshape(H, -1, 4) for i in range(n)] for l in L}
    put, boxes, y = [], {}, 0
    for i in range(2):
        # A strip that repeats: the length that meets itself best, cut where its two ends differ least.
        B = np.stack([raw[l][i] for l in L]).astype(np.int32); found = None
        if not B[..., 3].any(): continue
        for length in range(360, W - LAP + 1):
            c = np.abs(B[:, :, :LAP] - B[:, :, length:length + LAP]).sum((0, 3)); cost = c[0].copy(); back = []
            for r in range(1, H):
                pad = np.pad(cost, 2, constant_values=1 << 29); win = np.stack([pad[j:j + LAP] for j in range(5)]); b = win.argmin(0)
                back.append(np.arange(LAP) + b - 2); cost = c[r] + win.min(0)
            end = int(cost.argmin())
            if found is None or cost[end] < found[0]:
                line = [end]
                for b in reversed(back): line.append(int(b[line[-1]]))
                found = (cost[end], length, line[::-1])
        _, length, line = found; S = np.zeros((4, H, length, 4), np.uint8)
        for r in range(H):
            xs = np.arange(length); S[:, r] = B[:, r, np.where(xs < line[r], xs + length, xs)]
        rows = np.nonzero(S[..., 3].any((0, 2)))[0]; t = rows[0]; S = S[:, t:]
        if i == 1:
            # What stands by itself in front, a flower or a frond, each kept whole: where it starts and how wide it is.
            on = S[..., 3].any((0, 1)); turn = int(np.argmin(on)); S = np.roll(S, -turn, 2); on = np.roll(on, -turn)
            e = np.flatnonzero(np.diff(np.concatenate([[0], on.astype(np.int8), [0]]))); runs = [[int(a), int(b - a)] for a, b in zip(e[::2], e[1::2])]
            if max(w for _, w in runs) < 40: boxes["each"] = runs
        boxes[["ground", "front"][i]] = [0, y, length, S.shape[1], 0, int(50 - t)]; put.append((0, y, S)); y += S.shape[1]
    x, tall, things = 0, 0, []
    for i in range(2, n):
        S = np.stack([raw[l][i] for l in L]); on = S[..., 3].any(0); r, c = np.nonzero(on.any(1))[0], np.nonzero(on.any(0))[0]
        S = S[:, r[0]:r[-1] + 1, c[0]:c[-1] + 1]; box = [x, y, S.shape[2], S.shape[1], int(48 - c[0]), int(50 - r[0])]
        if i < 5: things.append(box)
        else: boxes["foam"] = box
        put.append((x, y, S)); x += S.shape[2]; tall = max(tall, S.shape[1])
    boxes["things"] = things
    for j, l in enumerate(L):
        sheet = np.zeros((y + tall, 500, 4), np.uint8)
        for X, Y, S in put: sheet[Y:Y + S.shape[1], X:X + S.shape[2]] = S[j]
        Image.fromarray(sheet).quantize(255, method=Image.Quantize.FASTOCTREE).save(f"{out}/{name}-{l}.png", optimize=True) if len(np.unique(sheet.reshape(-1, 4), axis=0)) > 255 else Image.fromarray(sheet).save(f"{out}/{name}-{l}.png", optimize=True)
    info[name] = boxes
open(f"{out}/pieces.js", "w").write("/* Where each piece is on its sheet: x, y, width, height, then the column and the row it's held by. Made by tools/land/draw.sh. */\n(window.Halfwild = window.Halfwild || {}).pieces = " + json.dumps(info) + ";\n")
