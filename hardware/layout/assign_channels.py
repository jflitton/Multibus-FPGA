# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

# Assign buffer channels, '126 gates and FPGA pins from the board as placed.
#   Bus side: RX and '16245 channels in finger order (XB picks the 11 of its 16 channels that suit its fingers best);
#   the 20 '126 gates of the five chips go to the 18 drivers, the INH2/ receiver and one spare, for the shortest
#   stubs (sum of squared stub lengths, so the worst lines count most).
#   INT shift registers: the '595 drives the eight INT enables and the '165 reads the eight INT receivers, in board order.
#   Module side: the socket's outer row escapes left and its inner row right, so just past the socket's inboard end
#   the traces cross in a fixed order: outer row front to back, then inner row back to front. Bus signals take the
#   left/right-bank pins in that order, matched to their carrier pins from left to right, so they fan out without
#   crossing. The expansion pins (J5) and the '165's output must be on the hot-socket-rated top and bottom banks: the
#   '165 takes the nearest one and J5 the rest, in the same order matched to J5's pins.
# Held by rules (carrier.md, FPGA): the clocks, the pulled-up pins, INIT's enable on SN.
# usage: assign_channels.py <geometry.json> <netlist> <fpga-pins.csv> <out assignment.txt>   (rewrites the csv)
import csv, io, json, math, re, sys
import numpy as np
from scipy.optimize import linear_sum_assignment
sys.path.insert(0, __file__.rsplit('/', 1)[0] if '/' in __file__ else '.')
import netlist as nl

G = json.load(open(sys.argv[1]))
root = nl.parse(open(sys.argv[2]).read())
NET = {}
for n in nl.find(nl.find(root, 'nets')[0], 'net'):
    for x in nl.find(n, 'node'):
        NET[(nl.val(x, 'ref'), nl.val(x, 'pin'))] = nl.val(n, 'name')
def net(ref, pin):
    n = NET.get((ref, pin)); return None if n is None or n.startswith('unconnected') else n

def pad(u, k):
    o = G[u]['pos']; v = G[u]['pads'][k]; return (o[0] + v[0], o[1] + v[1])
FX = {k: v for k, v in G['finger'].items() if k not in ('GND', '+5V')}
def octo(a, c):
    dx, dy = abs(a[0] - c[0]), abs(a[1] - c[1]); return max(dx, dy) + (math.sqrt(2) - 1) * min(dx, dy)
def chain(n, pts):                                    # stub from the finger through every pad, nearest first
    cur, t, rest = (FX[n], -0.25), 0.0, list(pts)
    while rest:
        q = min(rest, key=lambda q: octo(cur, q)); t += octo(cur, q); cur = q; rest.remove(q)
    return t

out = {}                                              # (ref, pin) -> net or None (no connection)
# ---------------------------------------------------------------- bus side, 16-bit chips
CH = [('2', '47'), ('3', '46'), ('5', '44'), ('6', '43'), ('8', '41'), ('9', '40'), ('11', '38'), ('12', '37'),
      ('13', '36'), ('14', '35'), ('16', '33'), ('17', '32'), ('19', '30'), ('20', '29'), ('22', '27'), ('23', '26')]
L = {}                                                # bus net -> pads on it so far
for u in ('U4', 'U1', 'U2', 'U3'):
    sides = [(a, b) for b, a in CH] if u == 'U4' else CH      # (bus pin, FPGA pin): RX takes the bus on its A side
    lines = sorted([(net(u, b), net(u, a)) for b, a in sides if net(u, b)],   # P1's odd and even pins share a finger
                   key=lambda l: (FX[l[0]], l[0]))                             # column: break the tie by name
    chans = sorted(sides, key=lambda s: pad(u, s[0])[0])
    if len(lines) == len(chans):
        pick = chans
    else:                                             # monotone choice of channels, least sum of squared stubs
        n, m = len(lines), len(chans); INF = float('inf')
        c = [[chain(lines[i][0], [pad(u, chans[j][0])]) ** 2 for j in range(m)] for i in range(n)]
        D = [[INF] * (m + 1) for _ in range(n + 1)]; D[0] = [0.0] * (m + 1)
        for i in range(1, n + 1):
            for j in range(i, m + 1):
                D[i][j] = min(D[i][j - 1], D[i - 1][j - 1] + c[i - 1][j - 1])
        pick, i, j = [], n, m
        while i:
            if D[i][j] == D[i][j - 1] and j > i: j -= 1
            else: pick.append(chans[j - 1]); i -= 1; j -= 1
        pick.reverse()
    for b, a in sides:
        out[(u, b)] = out[(u, a)] = None
    for (bn, fn), (b, a) in zip(lines, pick):
        out[(u, b)], out[(u, a)] = bn, fn
        L.setdefault(bn, []).append(pad(u, b))

# ---------------------------------------------------------------- bus side, '126 gates
GATE = [('1', '2', '3'), ('4', '5', '6'), ('10', '9', '8'), ('13', '12', '11')]     # (OE, A, Y)
Q = ('U5', 'U6', 'U7', 'U8', 'U9')
gates = [(u, g) for u in Q for g in GATE]
def bus(r): return r[2] if r[2] and r[2].startswith('~{') else r[1] if r[1] and r[1].startswith('~{') else None
roles = sorted(((net(u, g[0]), net(u, g[1]), net(u, g[2])) for u, g in gates),   # a fixed order, so ties resolve the
               key=lambda r: (bus(r) or '~', str(r)))                             # same way on every run
recv = [i for i, r in enumerate(roles) if r[1] and r[1].startswith('~{')]
assert len(recv) == 1, recv
recv = recv[0]; rnet = roles[recv][1]
best = None
for gr in range(len(gates)):
    rest_g = [j for j in range(len(gates)) if j != gr]
    rest_r = [i for i in range(len(roles)) if i != recv]
    ra = pad(gates[gr][0], gates[gr][1][1])
    C = np.zeros((len(rest_r), len(rest_g)))
    for ii, i in enumerate(rest_r):
        n = bus(roles[i])
        if n is None:
            continue
        for jj, j in enumerate(rest_g):
            u, g = gates[j]
            C[ii, jj] = chain(n, L.get(n, []) + [pad(u, g[2])] + ([ra] if n == rnet else [])) ** 2
    ri, ci = linear_sum_assignment(C)
    tot = C[ri, ci].sum()
    if best is None or tot < best[0]:
        best = (tot, gr, {rest_r[a]: rest_g[b] for a, b in zip(ri, ci)})
_, gr, amap = best
amap[recv] = gr
for i, j in amap.items():
    u, g = gates[j]; r = roles[i]
    for k in range(3):
        out[(u, g[k])] = r[k]
    n = bus(r)
    if n:
        L.setdefault(n, []).append(pad(u, g[2] if n == r[2] else g[1]))

# ---------------------------------------------------------------- the INT shift registers
# The '595 (U12) drives the eight INT enables and the '165 (U13) reads the eight INT receivers, bits in board order so
# neither fan crosses. RX's nibbles that feed only the '165 stay enabled: a carrier part, not the FPGA, is on them.
SR_OUT = ('15', '1', '2', '3', '4', '5', '6', '7')        # '595 QA-QH
SR_IN = ('11', '12', '13', '14', '3', '4', '5', '6')      # '165 D0-D7
def at(net, refs):
    return [pad(u, p) for (u, p), n in out.items() if n == net and u in refs][0]
ens = sorted({n for n in out.values() if n and re.fullmatch(r'INT\d_EN', n)}, key=lambda n: at(n, Q)[0])
ins = sorted({n for n in out.values() if n and re.fullmatch(r'INT\d_IN', n)}, key=lambda n: at(n, ('U4',))[0])
assert len(ens) == len(ins) == 8
for p, n in zip(sorted(SR_OUT, key=lambda p: pad('U12', p)[0]), ens):
    out[('U12', p)] = n
for p, n in zip(sorted(SR_IN, key=lambda p: pad('U13', p)[0]), ins):
    out[('U13', p)] = n
NIB = {'1': ('2', '3', '5', '6'), '48': ('8', '9', '11', '12'), '25': ('13', '14', '16', '17'), '24': ('19', '20', '22', '23')}
for oe, ys in NIB.items():
    sr = [out[('U4', y)] in ins for y in ys]
    assert all(sr) or not any(sr), 'the INT receivers split an RX nibble'
    out[('U4', oe)] = 'GND' if all(sr) else 'BUF_OE_N'

# ---------------------------------------------------------------- module side
text = open(sys.argv[3], newline='').read()
rows = list(csv.DictReader(io.StringIO(text)))
attrs = {r['sodimm_pin']: {k: r[k] for k in ('sodimm_pin', 'ball', 'pad', 'bank', 'side', 'dual_function')} for r in rows}
PINNED = {'BCLK_IN', 'CCLK_IN', 'BUF_OE_N', 'BREQ_N', 'INH2_IN', 'INIT_EN'}
HOT = {'SR_DIN'}                                      # driven by an always-on carrier part
def j5sig(s): return s.startswith('EXP') or s in ('A20', 'A21', 'A22', 'A23')
def tb(pin): return attrs[pin]['side'] in ('PT', 'PB')   # top and bottom banks: hot-socket rated
def dest(sig):                                        # centroid of the carrier pins on that FPGA net, as now assigned
    pts = [pad(u, p) for (u, p), n in out.items() if n == sig and u[0] == 'U']
    pts += [pad(u, p) for (u, p), n in NET.items()    # control pins (DIR, OE, clocks) keep their nets
            if n == sig and u in G and u[0] == 'U' and (u, p) not in out]
    if not pts:                                       # INH2_IN reaches its '126 through R21
        via = [NET.get((r, '2' if p == '1' else '1')) for (r, p), n in NET.items() if n == sig and r.startswith('R')]
        return dest(via[0])
    return (sum(x for x, _ in pts) / len(pts), sum(y for _, y in pts) / len(pts))
jx = G['J4']['pos'][0]
def cut(pin):                                         # order in which the traces pass the socket's inboard end
    x, y = pad('J4', pin); return (0, -y) if x < jx else (1, y)
def escape(pin):
    x, y = pad('J4', pin); return (x - 0.15, y) if x < jx else (x + 0.15, y)
bus = [r for r in rows if r['signal'] not in PINNED | HOT and not j5sig(r['signal'])]
def crossings():                                      # pairs of chip-bound traces (pinned ones too) out of order
    chip = [r for r in rows if not j5sig(r['signal'])]
    seq = [dest(r['signal'])[0] for r in sorted(chip, key=lambda r: cut(r['sodimm_pin']))]
    return sum(1 for i in range(len(seq)) for j in range(i + 1, len(seq)) if seq[i] > seq[j] + 1e-6)
before = crossings()
old = {r['signal']: r['sodimm_pin'] for r in rows}
taken = {r['sodimm_pin'] for r in rows if r['signal'] in PINNED}
lr = sorted((p for p in attrs if p not in taken and not tb(p)), key=cut)
tbp = [p for p in attrs if p not in taken and tb(p)]
assert len(lr) == len(bus), (len(lr), len(bus))
def put_pin(r, p):
    r.update(attrs[p]); out[('J4', p)] = r['signal']
for r, p in zip(sorted(bus, key=lambda r: (dest(r['signal'])[0], r['signal'])), lr):   # bus: left/right banks, in order
    put_pin(r, p)
def config(pin): return re.match(r'D\d|SN', attrs[pin]['dual_function'])   # may pull low while the FPGA configures
for r in [r for r in rows if r['signal'] in HOT]:                        # nearest top/bottom pin, not a config pin
    p = min((p for p in tbp if not config(p)), key=lambda p: math.dist(escape(p), dest(r['signal'])))
    tbp.remove(p); put_pin(r, p)
J5 = sorted((j for j in G['J5']['pads'] if j5sig(G['J5']['pads'][j][2])), key=lambda j: (pad('J5', j)[0], pad('J5', j)[1]))
assert len(J5) == len(tbp), (len(J5), len(tbp))
bysig = {r['signal']: r for r in rows}
for j, p in zip(J5, sorted(tbp, key=cut)):                              # expansion: the rest, fanned out toward J5
    put_pin(bysig[G['J5']['pads'][j][2]], p)
after = crossings()
moved = sum(old[r['signal']] != r['sodimm_pin'] for r in rows)
w = csv.DictWriter(open(sys.argv[3], 'w', newline=''), fieldnames=list(rows[0]), lineterminator='\r\n')
w.writeheader(); w.writerows(rows)

with open(sys.argv[4], 'w') as f:
    for (u, p), n in sorted(out.items(), key=lambda a: (a[0][0], int(a[0][1]))):
        f.write('%s.%s=%s\n' % (u, p, n if n else 'NC'))
st = sorted(((chain(n, p), n) for n, p in L.items()), reverse=True)
print('bus stubs: worst %.2f in (%s); over 1 in: %d; over 1.5 in: %d' % (st[0][0], st[0][1], sum(t > 1 for t, _ in st),
      sum(t > 1.5 for t, _ in st)))
print('module side: %d of %d FPGA pins changed; crossings past the socket %d -> %d (all involve the pinned pins)'
      % (moved, len(rows), before, after))
