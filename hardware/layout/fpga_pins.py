# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

# Re-sort the FPGA socket (J4) pins for the board as placed (carrier.md, FPGA pin assignment).
#   The socket's left row escapes left and its right row right; below the socket the traces pass in the order left
#   row top->bottom, right row bottom->top. Bus nets fill pins in that order, sorted by the x of their carrier pins
#   (centroid), so the fan-outs don't cross. Rules: BUF_OE_N, BREQ_N, the INIT enable (SN), the '165's output and every
#   expansion net on top/bottom-bank pins; the '165's output off the configuration pins; BCLK_IN and CCLK_IN on PCLKT
#   pins (chosen for the fewest crossings). Expansion nets take the rest. Every J5 line leaves the socket eastwards on
#   B.Cu at its own pin's height (the right row's D0-D15 and A0-A3 hold F.Cu there) and comes down to J5 from the
#   north-west, so the lines nest: the lowest pin on the board, whichever row it is in, goes to J5's west end and the
#   highest to its east end, and no two cross. In a J5 column with two expansion pins the far row's pin takes the
#   lower line, so its trace passes through the gap on the west side of the near row's pad. SR_DOUT, SR_STB and SR_CLK
#   sit on the left row but leave it eastwards and run down between the rows to U12's top row, which reverses their
#   order: the lowest of their pins takes the one whose U12 pin is furthest west (SR_DOUT, pin 14).
# Rerunning it on its own result changes nothing. Then: apply_assignment.py, renet J4's pads, ../fpga-check/check.sh.
# usage (KiCad's Python): fpga_pins.py <board.kicad_pcb> <fpga-pins.csv> <out assignment.txt>   (rewrites the csv)
import csv, io, itertools, sys
import pcbnew

mm = pcbnew.ToMM
b = pcbnew.LoadBoard(sys.argv[1])
G = {}
for f in b.GetFootprints():
    for p in f.Pads():
        q = p.GetPosition(); G.setdefault(f.GetReference(), {})[p.GetNumber()] = (mm(q.x), mm(q.y), p.GetNetname())
rows = list(csv.DictReader(io.StringIO(open(sys.argv[2], newline='').read())))
attrs = {r['sodimm_pin']: {k: r[k] for k in ('sodimm_pin', 'ball', 'pad', 'bank', 'side', 'dual_function')} for r in rows}
J4 = G['J4']
XC = sum(J4[p][0] for p in attrs) / len(attrs)
def xy(p): return J4[p][0], J4[p][1]
def outer(p): return xy(p)[0] < XC                     # the left row
def cut(p):
    x, y = xy(p); return (0, y) if outer(p) else (1, -y)
def tb(p): return attrs[p]['side'] in ('PT', 'PB')
def pclkt(p): return attrs[p]['dual_function'].startswith('PCLKT')
def config(p): return attrs[p]['dual_function'].startswith(('D', 'SN'))
def j5sig(s): return s.startswith('EXP') or s in ('A20', 'A21', 'A22', 'A23')
def key(s):
    xs = [v[0] for u, pads in G.items() if u[0] == 'U' for v in pads.values() if v[2] == s]
    return sum(xs) / len(xs)
sigs = [r['signal'] for r in rows]
old = {r['signal']: r['sodimm_pin'] for r in rows}
bus = [s for s in sigs if not j5sig(s)]
exp = [s for s in sigs if j5sig(s)]
K = {s: key(s) for s in bus}
def crossings(asg):                                    # bus traces out of order past the socket
    seq = [K[s] for s in sorted(bus, key=lambda s: cut(asg[s]))]
    return sum(1 for i in range(len(seq)) for j in range(i + 1, len(seq)) if seq[i] > seq[j] + 1e-6)

pins = sorted(attrs, key=cut)
PIN = {'INIT_EN': '155'}                               # SN
low = [p for p in sorted(attrs, key=lambda p: -xy(p)[1]) if not outer(p) and tb(p) and not config(p)]
PIN['SR_DIN'], PIN['BUF_OE_N'] = low[0], low[1]        # nearest U13 and the buffers; can drop between the rows
outer_pt = [p for p in pins if outer(p) and attrs[p]['side'] == 'PT']
NTB = 3                                                # BREQ_N + 2 more: 6 bus pins on top/bottom banks in all
lr = [p for p in pins if not tb(p)]
rest = [s for s in bus if s not in PIN]
CLK = ('BCLK_IN', 'CCLK_IN')
cands = [p for p in outer_pt + lr if pclkt(p)]
best = None
for cp in itertools.permutations(cands, 2):
    n_tb = sum(c in outer_pt for c in cp)
    if n_tb > 1: continue
    slots = [c for c in cp if c in outer_pt] + outer_pt[len(outer_pt) - (NTB - n_tb):] + lr
    free = [p for p in slots if p not in cp]
    others = sorted((s for s in rest if s not in CLK), key=lambda s: (K[s], s))
    assert len(free) == len(others), (len(free), len(others))
    asg = dict(PIN); asg.update(zip(CLK, cp)); asg.update(zip(others, free))
    if asg['BREQ_N'] not in outer_pt: continue        # pulled up: a top-bank pin
    c = crossings(asg)
    if best is None or c < best[0]: best = (c, asg)
asg = best[1]
SRO = ('SR_DOUT', 'SR_STB', 'SR_CLK')                  # left row, but east into the channel: lowest pin = leftmost U12 pin
u12x = {v[2]: v[0] for v in G['U12'].values()}
for s, p in zip(sorted(SRO, key=u12x.get), sorted((asg[s] for s in SRO), key=lambda p: -xy(p)[1])): asg[s] = p
left = [p for p in attrs if p not in set(asg.values())]
assert all(tb(p) for p in left) and len(left) == len(exp)
order = sorted(left, key=lambda p: -xy(p)[1])         # bottom -> top, both rows together
J5 = sorted((j for j, v in G['J5'].items() if j5sig(v[2])), key=lambda j: (round(G['J5'][j][0], 2), -G['J5'][j][1]))
assert len(J5) == len(order)
def j5cross(a):                                        # J5 lines that must cross: order at the socket against order at J5
    seq = [xy(a[G['J5'][j][2]])[1] for j in J5]
    return sum(1 for i in range(len(seq)) for k in range(i + 1, len(seq)) if seq[i] < seq[k])
was = j5cross(old)
for j, p in zip(J5, order): asg[G['J5'][j][2]] = p
assert sorted(asg.values(), key=int) == sorted(attrs, key=int) and len(asg) == len(sigs)

print('crossings past the socket: %d -> %d; J5 lines crossing each other: %d -> %d; %d of %d pins changed'
      % (crossings(old), crossings(asg), was, j5cross(asg), sum(old[s] != asg[s] for s in sigs), len(sigs)))
for r in rows: r.update(attrs[asg[r['signal']]])
w = csv.DictWriter(open(sys.argv[2], 'w', newline=''), fieldnames=list(rows[0]), lineterminator='\r\n')
w.writeheader(); w.writerows(rows)
with open(sys.argv[3], 'w') as f:
    for s, p in sorted(asg.items(), key=lambda a: int(a[1])): f.write('J4.%s=%s\n' % (p, s))
