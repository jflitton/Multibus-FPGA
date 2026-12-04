# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

# Build Multibus-FPGA.kicad_pcb from the schematic netlist: outline (IEEE 796 Fig. 33), ejector holes, card-guide keep-outs,
# stackup (JLCPCB JLC04161H-3313), every footprint with its nets, and placement.
# Run with KiCad's Python:  <kicad python3> build_board.py <hardware dir> <netlist>
import sys, math, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pcbnew
from netlist import parse, find, val

HW, NETFILE = sys.argv[1], sys.argv[2]
PCB = os.path.join(HW, 'Multibus-FPGA.kicad_pcb')
SYSFP = '/Applications/KiCad/KiCad.app/Contents/SharedSupport/footprints'
LIBS = {'Multibus-FPGA': os.path.join(HW, 'lib', 'Multibus-FPGA.pretty')}
IN = 25.4
DATUM = (38.1, 190.5)                 # Fig. 33 datum on the page, mm (1.5 in, 7.5 in)

def P(x_in, y_in):                    # Fig. 33 inches (y up) -> board nm
    return pcbnew.VECTOR2I(pcbnew.FromMM(DATUM[0] + x_in * IN), pcbnew.FromMM(DATUM[1] - y_in * IN))

def to_in(v):                         # board nm -> Fig. 33 inches
    return ((pcbnew.ToMM(v.x) - DATUM[0]) / IN, (DATUM[1] - pcbnew.ToMM(v.y)) / IN)

# ---------------------------------------------------------------- netlist
root = parse(open(NETFILE).read())
comps = {}
for c in find(find(root, 'components')[0], 'comp'):
    fl = {f[1][1]: (f[2] if len(f) > 2 else '') for f in find(find(c, 'fields')[0], 'field')} if find(c, 'fields') else {}
    comps[val(c, 'ref')] = dict(value=val(c, 'value'), fp=val(c, 'footprint'), uuid=val(c, 'tstamps'), desc=val(c, 'description') or '', fields=fl)
nets = {}
for n in find(find(root, 'nets')[0], 'net'):
    nets[val(n, 'name')] = [(val(x, 'ref'), val(x, 'pin')) for x in find(n, 'node')]
pin_net = {}
for name, nodes in nets.items():
    for r, p in nodes:
        pin_net[(r, p)] = name
BUS = set(k for k, v in nets.items() if any(r in ('J1', 'J2') for r, _ in v) and k not in ('GND', '+5V'))

# ---------------------------------------------------------------- board
import shutil
shutil.copy(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'empty.kicad_pcb'), PCB)   # start from the empty board
board = pcbnew.LoadBoard(PCB)
board.SetCopperLayerCount(4)
ds = board.GetDesignSettings()
ds.SetCopperLayerCount(4)
ds.SetGridOrigin(P(0, 0))
ds.SetAuxOrigin(P(0, 0))

# ---------------------------------------------------------------- outline, IEEE 796 Fig. 33 (inches, y up)
# corners: ('c', d) = d x d chamfer, ('r', r) = radius, None = sharp
O = [((-0.25, -0.25), ('r', 0.06)), ((-0.25, 6.20), ('c', 0.25)), ((11.75, 6.20), ('c', 0.25)),
     ((11.75, -0.25), ('r', 0.06)),
     ((11.110, -0.25), ('r', 0.06)), ((11.110, -0.55), ('c', 0.04)), ((8.030, -0.55), ('c', 0.04)), ((8.030, -0.25), ('r', 0.06)),
     ((6.963, -0.25), ('r', 0.06)), ((6.963, -0.55), ('c', 0.04)), ((0.128, -0.55), ('c', 0.04)), ((0.128, -0.25), ('r', 0.06))]

def unit(a, b):
    dx, dy = b[0] - a[0], b[1] - a[1]
    l = math.hypot(dx, dy)
    return (dx / l, dy / l)

def seg(a, b):
    s = pcbnew.PCB_SHAPE(board)
    s.SetShape(pcbnew.SHAPE_T_SEGMENT)
    s.SetStart(P(*a)); s.SetEnd(P(*b))
    s.SetLayer(pcbnew.Edge_Cuts); s.SetWidth(pcbnew.FromMM(0.05))
    board.Add(s)

def arc(a, m, b):
    s = pcbnew.PCB_SHAPE(board)
    s.SetShape(pcbnew.SHAPE_T_ARC)
    s.SetArcGeometry(P(*a), P(*m), P(*b))
    s.SetLayer(pcbnew.Edge_Cuts); s.SetWidth(pcbnew.FromMM(0.05))
    board.Add(s)

n = len(O)
ends = []                              # (arrive point, leave point) per corner
for i in range(n):
    p, corner = O[i]
    prev, nxt = O[i - 1][0], O[(i + 1) % n][0]
    d1, d2 = unit(prev, p), unit(p, nxt)
    if corner is None:
        ends.append((p, p))
        continue
    kind, r = corner
    a = (p[0] - d1[0] * r, p[1] - d1[1] * r)
    b = (p[0] + d2[0] * r, p[1] + d2[1] * r)
    if kind == 'c':
        seg(a, b)
    else:
        c = (p[0] - d1[0] * r + d2[0] * r, p[1] - d1[1] * r + d2[1] * r)
        k = r / math.sqrt(2)
        m = (c[0] + (d1[0] - d2[0]) * k, c[1] + (d1[1] - d2[1]) * k)
        arc(a, m, b)
    ends.append((a, b))
for i in range(n):
    seg(ends[i][1], ends[(i + 1) % n][0])

# ---------------------------------------------------------------- stackup: JLCPCB JLC04161H-3313 (jlcpcb.com/impedance)
# (written into the saved file below; the stackup object is not exposed to Python)

# ---------------------------------------------------------------- footprints and nets
netinfo = {}
for name in nets:
    ni = pcbnew.NETINFO_ITEM(board, name)
    board.Add(ni)
    netinfo[name] = ni

def load_fp(fpid):
    lib, name = fpid.split(':')
    path = LIBS.get(lib, os.path.join(SYSFP, lib + '.pretty'))
    fp = pcbnew.FootprintLoad(path, name)
    if fp is None:
        raise SystemExit('footprint not found: ' + fpid)
    fp.SetFPID(pcbnew.LIB_ID(lib, name))
    return fp

FP = {}
for ref in sorted(comps):
    c = comps[ref]
    fp = load_fp(c['fp'])
    fp.SetReference(ref); fp.SetValue(c['value'])
    fp.SetPath(pcbnew.KIID_PATH('/' + c['uuid']))
    fp.SetSheetname('/'); fp.SetSheetfile('Multibus-FPGA.kicad_sch')
    fp.GetField(pcbnew.FIELD_T_DESCRIPTION).SetText(c['desc'])
    fp.GetField(pcbnew.FIELD_T_DATASHEET).SetText(c['fields'].get('Datasheet', ''))
    board.Add(fp)
    for pad in fp.Pads():
        nm = pin_net.get((ref, pad.GetNumber()))
        if nm:
            pad.SetNet(netinfo[nm])
    FP[ref] = fp
for i, (x, y) in enumerate(((0.0, 5.950), (11.500, 5.950)), 1):
    fp = load_fp('Multibus-FPGA:Ejector_Hole')
    fp.SetReference('H%d' % i); fp.SetValue('Ejector_Hole')
    board.Add(fp); fp.SetPosition(P(x, y)); FP['H%d' % i] = fp

# ---------------------------------------------------------------- placement helpers
def bbox_in(fp):                      # courtyard (or pads) bbox in Fig. 33 inches: x0, y0, x1, y1 (y up)
    b = fp.GetCourtyard(pcbnew.F_CrtYd).BBox() if fp.GetCourtyard(pcbnew.F_CrtYd).OutlineCount() else fp.GetBoundingBox(False)
    x0, y1 = to_in(b.GetOrigin()); x1, y0 = to_in(b.GetEnd())
    return x0, y0, x1, y1

def pads_in(fp, test):
    return [to_in(p.GetPosition()) for p in fp.Pads() if test(p)]

def put(ref, x, y, rot):
    fp = FP[ref]
    fp.SetOrientationDegrees(rot)
    fp.SetPosition(P(x, y))
    return fp

def put_bottom_at(ref, x, ybot, rot):  # place so the courtyard's lowest edge sits at ybot (inches)
    fp = put(ref, x, 0, rot)
    x0, y0, x1, y1 = bbox_in(fp)
    cx = (x0 + x1) / 2
    put(ref, x + (x - cx), -y0 + ybot, rot)
    return FP[ref]

def best_rot(ref, rots=(0, 90, 180, 270)):  # rotation that puts the bus-side pads lowest, long axis horizontal
    fp = FP[ref]; best = None
    for r in rots:
        put(ref, 0, 0, r)
        x0, y0, x1, y1 = bbox_in(fp)
        if (x1 - x0) < (y1 - y0):
            continue
        ys = [y for _, y in pads_in(fp, lambda p: p.GetNetname() in BUS)]
        score = -sum(ys) / len(ys) if ys else 0
        if best is None or score > best[0]:
            best = (score, r)
    return best[1]

placed = []
def row(refs_x, ybot):
    for ref, x in refs_x:
        r = best_rot(ref)
        if FP[ref].GetPadCount() in (14, 16):    # SOICs: all with VCC (pin 14 or 16) at the right end, so neighbours' caps never meet
            put(ref, 0, 0, r)
            vcc = str(FP[ref].GetPadCount())
            vx = [to_in(p.GetPosition())[0] for p in FP[ref].Pads() if p.GetNumber() == vcc][0]
            x0, y0, x1, y1 = bbox_in(FP[ref])
            if vx < (x0 + x1) / 2:
                r = (r + 180) % 360
        put_bottom_at(ref, x, ybot, r)
        placed.append(ref)

# ---------------------------------------------------------------- placement (inches from the Fig. 33 datum)
put('J1', 0, 0, 0); put('J2', 0, 0, 0)
ROW1 = -0.12                          # courtyard bottom: 0.13 in above the shoulder, clear of the connector housing
# Arrangement from a search over row orders with channels and gates assigned in finger order (placement_search.py):
# row 1 = two '126s, RX, two '126s; row 2 = the fifth '126, XB and the gate. Worst stub about 1.5 in (16.5 pF).
row([('U8', 0.862), ('U5', 1.386), ('U4', 2.1845), ('U7', 2.853), ('U6', 3.377), ('U1', 4.095), ('U3', 5.34)], ROW1)
ROW2 = 0.62
row([('U9', 1.52), ('U2', 2.30)], ROW2)
# the INT shift registers right of XB: the '165 over RX's INT outputs, the '595 over the INT drivers it enables
row([('U13', 3.00), ('U12', 3.52)], ROW2)
# the gate between the rows, right above RX's left-end inputs (BPRN/ goes to both), its resistors beside it
put_bottom_at('U10', 1.98, max(bbox_in(FP[r])[3] for r in ('U1', 'U3', 'U4')) + 0.035, 0)

# SO-DIMM socket: pin 1 toward the front edge, module to the right, latch tips 0.02 in inside the front edge
J4 = FP['J4']
for r in (0, 90, 180, 270):
    put('J4', 3.10, 4.69, r)
    p1 = [to_in(p.GetPosition()) for p in J4.Pads() if p.GetNumber() == '1'][0]
    p2 = [to_in(p.GetPosition()) for p in J4.Pads() if p.GetNumber() == '2'][0]
    p200 = [to_in(p.GetPosition()) for p in J4.Pads() if p.GetNumber() == '200'][0]
    if p1[1] > p200[1] and p2[0] > p1[0]:
        break
x0, y0, x1, y1 = bbox_in(J4)
put('J4', 3.10, 4.69 + (6.18 - y1), r)

# P2 socket strip: each column over its pair of P2 fingers (0.100 in pitch from 8.120), odd row nearest the fingers
J3 = FP['J3']
for r in (0, 90, 180, 270):
    put('J3', 0, 0, r)
    a = {p.GetNumber(): to_in(p.GetPosition()) for p in J3.Pads()}
    if abs(a['1'][0] - a['2'][0]) < 1e-3 and a['3'][0] > a['1'][0]:
        break
a = {p.GetNumber(): to_in(p.GetPosition()) for p in J3.Pads()}
put('J3', 8.120 - a['1'][0], 0.10 - min(a['1'][1], a['2'][1]), r)
# expansion strip above it, its pin 1 straight above J3's pin 1, on the same 0.100 in grid. An adapter plugs into both,
# its parts between them: J3's near row to J5's far row is 3.70 in (93.98 mm), so a 100 mm board spans them with 3.01 mm
# to spare at each edge. It can be 100 mm wide too, reaching left of J3 over bare board.
J5 = FP['J5']
put('J5', 0, 0, r)
a5 = {p.GetNumber(): to_in(p.GetPosition()) for p in J5.Pads()}
put('J5', 8.120 - a5['1'][0], 3.70 - min(a5['1'][1], a5['2'][1]), r)
ADP_M = (100 / IN - 3.70) / 2                          # adapter edge beyond the outer rows
ADP = (8.120 + 2.9 + ADP_M - 100 / IN, 0.10 - ADP_M, 8.120 + 2.9 + ADP_M, 3.80 + ADP_M)   # x0, y0, x1, y1

# power: regulator, diode and bulk caps by P1's +5 V pins 81-84 (x 6.51-6.67 in)
put_bottom_at('D1', 6.45, ROW1 + 0.05, 0)
put_bottom_at('U11', 6.45, 0.55, 90)
put_bottom_at('C23', 6.00, 0.60, 90)
put_bottom_at('C24', 6.92, 0.60, 90)
# module 5 V bulk cap beside the socket's 5 V pins (2-12), on the side away from the module
s5 = [to_in(p.GetPosition()) for p in J4.Pads() if p.GetNumber() in ('2', '12')]
jx0 = bbox_in(J4)[0]
put('C25', jx0 - 0.10, sum(y for _, y in s5) / 2, 90)

# decoupling: 4 per 16-bit chip (2 at each end), 1 per '126 and the gate, at the VCC-pin end
CAPS = {'U1': ['C1', 'C2', 'C3', 'C4'], 'U2': ['C5', 'C6', 'C7', 'C8'], 'U3': ['C9', 'C10', 'C11', 'C12'],
        'U4': ['C13', 'C14', 'C15', 'C16'], 'U5': ['C17'], 'U6': ['C18'], 'U7': ['C19'], 'U8': ['C20'], 'U9': ['C21'],
        'U10': ['C22'], 'U12': ['C26'], 'U13': ['C27']}
for u, cs in CAPS.items():
    x0, y0, x1, y1 = bbox_in(FP[u]); yc = (y0 + y1) / 2
    if len(cs) == 4:
        for c, (x, y) in zip(cs, ((x0 - 0.06, yc + 0.075), (x0 - 0.06, yc - 0.075), (x1 + 0.06, yc + 0.075), (x1 + 0.06, yc - 0.075))):
            put(c, x, y, 90)
    else:
        vcc = [to_in(p.GetPosition()) for p in FP[u].Pads() if p.GetNumber() == {14: '14', 16: '16'}.get(FP[u].GetPadCount(), '5')][0]
        side = x1 + 0.06 if vcc[0] > (x0 + x1) / 2 else x0 - 0.06
        put(cs[0], side, yc, 90)

# resistors: in a row above the chips, each at the x of the chip pin on its signal net, nudged right until clear
def chip_for(net):
    us = [r for r, _ in nets[net] if r.startswith('U')]
    for pref in ('U10', 'U5', 'U6', 'U7', 'U8', 'U9', 'U4', 'U2', 'U1', 'U3'):
        if pref in us:
            return pref
    return None
def overlaps(ref):
    a = bbox_in(FP[ref])
    for o, f in FP.items():
        if o == ref or o not in done:
            continue
        b = bbox_in(f)
        if a[0] < b[2] and b[0] < a[2] and a[1] < b[3] and b[1] < a[3]:
            return True
    return False
done = set(r for r in FP if not r.startswith('R'))
row1_top = max(bbox_in(FP[r])[3] for r in ('U1', 'U3', 'U4'))
for i in range(1, 22):
    ref = 'R%d' % i
    sig = [pin_net[(ref, p)] for p in ('1', '2') if pin_net.get((ref, p)) not in ('+3V3', '+5V', 'GND')]
    u = chip_for(sig[0])
    pad = [to_in(p.GetPosition()) for p in FP[u].Pads() if p.GetNetname() == sig[0]][0]
    if u == 'U10':                                   # beside the gate
        gx0, gy0, gx1, gy1 = bbox_in(FP['U10'])
        x, y = (gx1 + 0.05, (gy0 + gy1) / 2) if pad[0] > (gx0 + gx1) / 2 else (gx0 - 0.05, (gy0 + gy1) / 2)
    else:
        y = bbox_in(FP[u])[3] + 0.10 if u == 'U2' else row1_top + 0.10
        x = pad[0]
    put(ref, x, y, 90)
    while overlaps(ref):
        x += 0.025
        put(ref, x, y, 90)
    done.add(ref)


# ---------------------------------------------------------------- the module, drawn on F.Fab, and nothing else under it
# JEDEC MO-224 / Micron DDR2 SO-DIMM drawing: 67.6 x 30 mm, side notches 20 mm from the contact edge; TE C-1473149:
# latch tips 21.45 mm from the socket centreline, so the contact edge sits about 0.5 mm behind it. USB-C from photos:
# top-mounted at the pin-1 corner, just past the notch, overhanging the module end by about 0.8 mm.
jx, jy = to_in(J4.GetPosition())
def fpin(xf, yf):                      # socket footprint mm -> Fig. 33 inches (rotation chosen above: pin 1 up, module right)
    return (jx - yf / IN, jy - xf / IN)
p1 = [to_in(p.GetPosition()) for p in J4.Pads() if p.GetNumber() == '1'][0]
assert abs(p1[0] - fpin(-31.65, 4.1)[0]) < 0.01 and abs(p1[1] - fpin(-31.65, 4.1)[1]) < 0.01, (p1, fpin(-31.65, 4.1))
def fab_poly(pts, layer=pcbnew.F_Fab, w=0.12):
    for a, b in zip(pts, pts[1:] + pts[:1]):
        s = pcbnew.PCB_SHAPE(board); s.SetShape(pcbnew.SHAPE_T_SEGMENT)
        s.SetStart(P(*a)); s.SetEnd(P(*b)); s.SetLayer(layer); s.SetWidth(pcbnew.FromMM(w)); board.Add(s)
def fab_text(txt, x, y, size=1.5, angle=0):
    tx = pcbnew.PCB_TEXT(board); tx.SetText(txt); tx.SetPosition(P(x, y)); tx.SetLayer(pcbnew.F_Fab)
    tx.SetTextSize(pcbnew.VECTOR2I(pcbnew.FromMM(size), pcbnew.FromMM(size))); tx.SetTextThickness(pcbnew.FromMM(size * 0.15))
    tx.SetTextAngleDegrees(angle); board.Add(tx)
MOD = [fpin(-33.8, 0.5), fpin(33.8, 0.5), fpin(33.8, -29.5), fpin(-33.8, -29.5)]
fab_poly(MOD)
fab_poly([fpin(-34.6, -20.6), fpin(-27.3, -20.6), fpin(-27.3, -29.5), fpin(-34.6, -29.5)])
cx = sum(x for x, _ in MOD) / 4; cy = sum(y for _, y in MOD) / 4
fab_text('iCESugar-Pro module (3.4 mm up)', cx, cy, 1.5, 90)
fab_text('USB-C', fpin(-31, -25)[0], fpin(-31, -25)[1], 1.0)
fab_text('microSD underneath', fpin(29, -20)[0], fpin(29, -20)[1], 1.0, 90)
z = pcbnew.ZONE(board); z.SetIsRuleArea(True); z.SetDoNotAllowFootprints(True)
z.SetDoNotAllowTracks(False); z.SetDoNotAllowVias(False); z.SetDoNotAllowPads(False); z.SetDoNotAllowZoneFills(False)
ls = pcbnew.LSET(); ls.AddLayer(pcbnew.F_Cu); z.SetLayerSet(ls); z.SetZoneName('under the module: no parts')
ol = z.Outline(); ol.NewOutline()
for pt in (fpin(-29.9, -5.4), fpin(29.9, -5.4), fpin(29.9, -29.5), fpin(-29.9, -29.5)):   # inside the socket latch arms
    ol.Append(P(*pt))
board.Add(z)

# ---------------------------------------------------------------- keep-outs: card guides (J-K s10.1.3: no parts within 0.25 in of the guided edges)
def rule_area(x0, y0, x1, y1, name):
    z = pcbnew.ZONE(board)
    z.SetIsRuleArea(True)
    z.SetDoNotAllowFootprints(True)
    z.SetDoNotAllowTracks(False); z.SetDoNotAllowVias(False); z.SetDoNotAllowPads(False); z.SetDoNotAllowZoneFills(False)
    ls = pcbnew.LSET(); ls.AddLayer(pcbnew.F_Cu); ls.AddLayer(pcbnew.B_Cu)
    z.SetLayerSet(ls)
    z.SetZoneName(name)
    ol = z.Outline(); ol.NewOutline()
    for x, y in ((x0, y0), (x1, y0), (x1, y1), (x0, y1)):
        ol.Append(P(x, y))
    board.Add(z)
rule_area(-0.25, -0.25, 0.0, 6.20, 'card guide: no parts')
rule_area(11.50, -0.25, 11.75, 6.20, 'card guide: no parts')

# ---------------------------------------------------------------- the adapter on J3 and J5: outline on F.Fab, no parts under it
X0, Y0, X1, Y1 = ADP
fab_poly([(X0, Y0), (X1, Y0), (X1, Y1), (X0, Y1)])
fab_text('adapter on J3 and J5, up to 100 x 100 mm', (X0 + X1) / 2, (Y0 + Y1) / 2, 1.5)
c3, c5 = bbox_in(FP['J3']), bbox_in(FP['J5'])
z = pcbnew.ZONE(board); z.SetIsRuleArea(True); z.SetDoNotAllowFootprints(True)
z.SetDoNotAllowTracks(False); z.SetDoNotAllowVias(False); z.SetDoNotAllowPads(False); z.SetDoNotAllowZoneFills(False)
ls = pcbnew.LSET(); ls.AddLayer(pcbnew.F_Cu); ls.AddLayer(pcbnew.B_Cu); z.SetLayerSet(ls)
z.SetZoneName('under the adapter: no parts')
ol = z.Outline(); ol.NewOutline()
for pt in ((X0, Y0), (c3[0], Y0), (c3[0], c3[3]), (X1, c3[3]), (X1, Y1), (c5[2], Y1), (c5[2], c5[1]), (c5[0], c5[1]),
           (c5[0], Y1), (X0, Y1)):
    ol.Append(P(*pt))
board.Add(z)

for fp in FP.values():
    try:
        fp.AutoPositionFields()
    except Exception:
        pass
pcbnew.SaveBoard(PCB, board, True)
import re
txt = open(PCB).read()
txt = re.sub(r'\(paper "[^"]*"\)', '(paper "A3")', txt, count=1)
open(PCB, 'w').write(txt)
print('saved', PCB, len(FP), 'footprints', len(nets), 'nets')

# ---------------------------------------------------------------- stackup: JLCPCB JLC04161H-3313, 1 oz outer / 0.5 oz inner (jlcpcb.com/impedance)
STACK = '''	(stackup
			(layer "F.SilkS" (type "Top Silk Screen"))
			(layer "F.Paste" (type "Top Solder Paste"))
			(layer "F.Mask" (type "Top Solder Mask") (thickness 0.01) (epsilon_r 3.8))
			(layer "F.Cu" (type "copper") (thickness 0.035))
			(layer "dielectric 1" (type "prepreg") (thickness 0.0994) (material "3313") (epsilon_r 4.1) (loss_tangent 0.02))
			(layer "In1.Cu" (type "copper") (thickness 0.0152))
			(layer "dielectric 2" (type "core") (thickness 1.265) (material "FR4") (epsilon_r 4.6) (loss_tangent 0.02))
			(layer "In2.Cu" (type "copper") (thickness 0.0152))
			(layer "dielectric 3" (type "prepreg") (thickness 0.0994) (material "3313") (epsilon_r 4.1) (loss_tangent 0.02))
			(layer "B.Cu" (type "copper") (thickness 0.035))
			(layer "B.Mask" (type "Bottom Solder Mask") (thickness 0.01) (epsilon_r 3.8))
			(layer "B.Paste" (type "Bottom Solder Paste"))
			(layer "B.SilkS" (type "Bottom Silk Screen"))
			(copper_finish "ENIG")
			(dielectric_constraints no)
			(edge_connector bevelled)
		)
'''
txt = open(PCB).read()
if '(stackup' not in txt:
    i = txt.index('(setup') + len('(setup')
    txt = txt[:i] + '\n\t' + STACK.rstrip('\n') + txt[i:]
txt = re.sub(r'\(general\s*\(thickness [\d.]+\)', '(general\n\t\t(thickness 1.5842)', txt, count=1)
open(PCB, 'w').write(txt)
print('stackup written')
