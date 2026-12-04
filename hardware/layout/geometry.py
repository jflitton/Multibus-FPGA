# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

# Dump what the placement search needs: pad offsets (inches, relative to footprint position) and bus-line demands.
import sys, json, pcbnew
b = pcbnew.LoadBoard(sys.argv[1])
def fin(v): return ((pcbnew.ToMM(v.x) - 38.1) / 25.4, (190.5 - pcbnew.ToMM(v.y)) / 25.4)
F = {fp.GetReference(): fp for fp in b.GetFootprints()}
def offs(ref):
    fp = F[ref]; o = fin(fp.GetPosition())
    bb = fp.GetCourtyard(pcbnew.F_CrtYd).BBox(); x0, y1 = fin(bb.GetOrigin()); x1, y0 = fin(bb.GetEnd())
    return dict(pos=o, box=[x0 - o[0], y0 - o[1], x1 - o[0], y1 - o[1]],
                pads={p.GetNumber(): [fin(p.GetPosition())[0] - o[0], fin(p.GetPosition())[1] - o[1], p.GetNetname()] for p in fp.Pads()})
out = {r: offs(r) for r in ('U1', 'U2', 'U3', 'U4', 'U6', 'U7', 'U8', 'U9', 'U10', 'U12', 'U13', 'R20', 'J4', 'J5')}
out['finger'] = {p.GetNetname(): fin(p.GetPosition())[0] for p in F['J1'].Pads() if p.GetNetname()}
json.dump(out, open(sys.argv[2], 'w'), indent=0)
