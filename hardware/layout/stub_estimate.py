# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

# Bus stub of every P1 line on the board as wired: from the finger through every carrier pad on that net, nearest
# first, in octilinear inches (45-degree routing), checked against B3's 18 pF. Load = finger 1 pF + 2.2 pF/in of
# 0.2 mm trace on JLC04161H-7628 (0.21 mm prepreg) + each part's pin on the line (TI typicals): '162245 B pin 10 pF,
# '162244 input 4, '126 output 6.5, 'LVC165A input 4.9, 'LVC2G32 pin 5 (its output isn't specified; taken as its
# input's 5 pF), the BPRN/ pull-up's pad 0.
import json, math, sys
G = json.load(open(sys.argv[1]))
PIN = {'U1': 10, 'U2': 10, 'U3': 10, 'U4': 4, 'U6': 6.5, 'U7': 6.5, 'U8': 6.5, 'U9': 6.5, 'U13': 4.9, 'U10': 5,
       'R20': 0}
FX = {k: v for k, v in G['finger'].items() if k not in ('GND', '+5V')}
def octo(a, c):
    dx, dy = abs(a[0] - c[0]), abs(a[1] - c[1]); return max(dx, dy) + (math.sqrt(2) - 1) * min(dx, dy)
L, C = {}, {}
for u, g in G.items():
    if u in ('finger', 'J4', 'J5'):
        continue
    for v in g['pads'].values():
        if v[2] in FX:
            L.setdefault(v[2], []).append((g['pos'][0] + v[0], g['pos'][1] + v[1]))
            C[v[2]] = C.get(v[2], 1.0) + PIN[u]
def chain(n, pts):
    cur, t, rest = (FX[n], -0.25), 0.0, list(pts)
    while rest:
        q = min(rest, key=lambda q: octo(cur, q)); t += octo(cur, q); cur = q; rest.remove(q)
    return t
res = sorted(((chain(n, p), n, (18 - C[n]) / 2.2) for n, p in L.items()), key=lambda r: r[0] - r[2], reverse=True)
over = [r for r in res if r[0] > r[2]]
print('P1 lines %d: %d over their limit' % (len(res), len(over)))
for t, n, lim in res[:12]:
    print('  %-10s %.2f in of %.2f (%.1f pF)' % (n, t, lim, C[n] + 2.2 * t))
