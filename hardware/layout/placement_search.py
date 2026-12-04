# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

# Search row arrangements of RX ('162244) and the five '126s along P1 13-42, with channels/gates assigned optimally,
# for the shortest worst-case bus stub (finger -> devices on the line, chained, 45-degree routing).
import json, math, itertools, sys
import numpy as np
from scipy.optimize import linear_sum_assignment
G = json.load(open(sys.argv[1]))
fx = {k: v for k, v in G['finger'].items() if k not in ('GND', '+5V')}
def octo(a, c):
    dx, dy = abs(a[0] - c[0]), abs(a[1] - c[1]); return max(dx, dy) + (math.sqrt(2) - 1) * min(dx, dy)
def chain(f, pts):
    cur, t, rest = f, 0.0, list(pts)
    while rest:
        n = min(rest, key=lambda q: octo(cur, q)); t += octo(cur, n); cur = n; rest.remove(n)
    return t
BUS = set(fx) - {'GND', '+5V'}
rx = G['U4']; q = G['U5']
rxA = [k for k, v in rx['pads'].items() if v[2] in BUS]                 # RX input pins in use
rx_lines = [rx['pads'][k][2] for k in rxA]
gates = [('3', '2'), ('6', '5'), ('8', '9'), ('11', '12')]              # (Y, A) per gate
drv = sorted(set(G[u]['pads'][y][2] for u in ('U5', 'U6', 'U7', 'U8', 'U9') for y, _ in gates if G[u]['pads'][y][2] in BUS))
recv = [G['U9']['pads'][a][2] for _, a in gates if G['U9']['pads'][a][2] in BUS]
W_SO, W_SS, CAP, GAP, YB = q['box'][2] - q['box'][0], rx['box'][2] - rx['box'][0], 0.13, 0.03, -0.12
def place(kind, x, ybot):                    # absolute pad positions for a chip whose courtyard centre is at x
    d = rx if kind == 'RX' else q
    cx = (d['box'][0] + d['box'][2]) / 2
    ox, oy = x - cx, ybot - d['box'][1]
    return {k: (v[0] + ox, v[1] + oy) for k, v in d['pads'].items()}
def width(kind): return W_SS + 2 * CAP if kind == 'RX' else W_SO + CAP
def evaluate(seq1, seq2, x_left, y2):
    chips, x = [], x_left
    for k in seq1:
        w = width(k); chips.append((k, place(k, x + w / 2 - (CAP / 2 if k == 'Q' else 0), YB))); x += w + GAP
    right1 = x
    for k, xc in seq2: chips.append((k, place(k, xc, y2)))
    rxp = [c for k, c in chips if k == 'RX'][0]
    # RX channels in finger order
    pins = sorted(rxA, key=lambda k: rxp[k][0]); lines = sorted(rx_lines, key=lambda n: fx[n])
    rxpos = {n: rxp[p] for n, p in zip(lines, pins)}
    # gates: Hungarian on chain length
    gl = [(c[y], c[a]) for k, c in chips if k == 'Q' for y, a in gates]
    dem = [(n, 'Y') for n in drv] + [(n, 'A') for n in recv]
    C = np.zeros((len(dem), len(gl)))
    for i, (n, t) in enumerate(dem):
        f = (fx[n], -0.25)
        for j, (yp, ap) in enumerate(gl):
            pts = [yp if t == 'Y' else ap] + ([rxpos[n]] if n in rxpos else [])
            C[i, j] = chain(f, pts) ** 2
    r, c = linear_sum_assignment(C)
    L = {}
    for i, j in zip(r, c):
        n, t = dem[i]; L.setdefault(n, []).append(gl[j][0] if t == 'Y' else gl[j][1])
    for n, p in rxpos.items(): L.setdefault(n, []).append(p)
    res = {n: chain((fx[n], -0.25), pts) for n, pts in L.items()}
    return max(res.values()), sum(v > 1.0 for v in res.values()), sum(v > 1.5 for v in res.values()), right1, res
best = []
for a in range(6):
    for b in range(6 - a):
        seq1 = ['Q'] * a + ['RX'] + ['Q'] * b
        n2 = 5 - a - b
        w1 = sum(width(k) for k in seq1) + GAP * (len(seq1) - 1)
        for x_left in np.arange(0.22, 3.70 - w1 + 0.001, 0.02):
            # row 2: leftover '126s around XB (XB centred over the XB fingers, 2.21 in)
            seq2 = []
            if n2:
                xs = [2.21 - 0.62 - i * 0.52 for i in range((n2 + 1) // 2)] + [2.21 + 0.62 + i * 0.52 for i in range(n2 // 2)]
                seq2 = [('Q', x) for x in xs[:n2]]
            mx, n1, n15, right, res = evaluate(seq1, seq2, x_left, 0.62)
            best.append((mx, n15, n1, a, b, round(x_left, 2), right, res))
best.sort(key=lambda t: (t[0], t[1], t[2]))
for mx, n15, n1, a, b, xl, right, res in best[:6]:
    print('row1: %dQ RX %dQ (+%d in row 2), left %.2f, right edge %.2f: worst %.2f in, >1.0: %d, >1.5: %d' % (a, b, 5 - a - b, xl, right, mx, n1, n15))
mx, n15, n1, a, b, xl, right, res = best[0]
print(' '.join('%s %.2f' % (n, v) for n, v in sorted(res.items(), key=lambda t: -t[1])[:12]))
