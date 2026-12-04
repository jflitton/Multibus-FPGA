# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

# Multibus P1/P2 edge-finger footprints and the ejector hole, from IEEE 796 Fig. 33 (handbook 210883-001 p. 4-6).
# Origin = Fig. 33 datum (ejector-hole column, 0.25 in above the shoulder); +y is toward the finger edge.
# Fingers stop 1.0 mm short of the edge: JLCPCB's bevel must be copper-free.
import uuid, sys
IN = 25.4
LIB = sys.argv[1]
TOP, EDGE = 0.25 * IN, 0.55 * IN          # contact top (shoulder line) and finger edge
BEVEL = 1.0                               # copper-free strip at the edge, mm
PAD_TOP, PAD_BOT = TOP, EDGE - BEVEL

def u(): return str(uuid.uuid4())
def poly(pts): return '(pts %s)' % ' '.join('(xy %.4f %.4f)' % p for p in pts)
def rect(x0, y0, x1, y1): return [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]

def zone(layers, pts, name, rules):
    return ('  (zone (layers %s) (uuid "%s") (name "%s") (hatch edge 0.5) (connect_pads (clearance 0)) (min_thickness 0.25)\n'
            '    (keepout %s)\n    (placement (enabled no) (sheetname "")) (fill (thermal_gap 0.5) (thermal_bridge_width 0.5) (island_removal_mode 0))\n'
            '    (polygon %s))\n') % (' '.join('"%s"' % l for l in layers), u(), name, rules, poly(pts))

def edge(name, n, first, pitch, width, tab0, tab1, descr):
    x0, x1 = tab0 * IN, tab1 * IN
    h = PAD_BOT - PAD_TOP
    s = ['(footprint "%s"' % name, '  (version 20240108)', '  (generator "Multibus-FPGA")', '  (layer "F.Cu")',
         '  (descr "%s")' % descr, '  (tags "Multibus IEEE-796 edge connector gold fingers")',
         '  (attr smd exclude_from_pos_files allow_soldermask_bridges)',
         '  (fp_text reference "REF**" (at %.4f 3) (layer "F.SilkS") (effects (font (size 1 1) (thickness 0.15))))' % (first * IN),
         '  (fp_text value "%s" (at %.4f 17) (layer "F.Fab") (effects (font (size 1 1) (thickness 0.15))))' % (name, first * IN),
         '  (fp_text user "Origin = IEEE 796 Fig. 33 datum. Gold fingers: ENIG, 30 deg bevel, %.1f mm copper-free at the edge" (at %.4f -2) (layer "Cmts.User") (effects (font (size 1 1) (thickness 0.15)) (justify left)))' % (BEVEL, x0)]
    for lay in ('F.CrtYd', 'B.CrtYd'):
        s.append('  (fp_rect (start %.4f %.4f) (end %.4f %.4f) (stroke (width 0.05) (type default)) (fill none) (layer "%s"))' % (x0, TOP, x1, EDGE, lay))
    # whole tab open in both masks (JLCPCB: gold-finger area fully clear of solder mask)
    for lay in ('F.Mask', 'B.Mask'):
        s.append('  (fp_poly %s (stroke (width 0) (type solid)) (fill solid) (layer "%s"))' % (poly(rect(x0, TOP - 0.25, x1, EDGE)), lay))
    s.append('  (fp_line (start %.4f %.4f) (end %.4f %.4f) (stroke (width 0.1) (type dash)) (layer "Cmts.User"))' % (x0, PAD_BOT, x1, PAD_BOT))
    for k in range(n):
        x = (first + pitch * k) * IN
        for num, lay in ((2 * k + 1, 'F'), (2 * k + 2, 'B')):
            s.append('  (pad "%d" connect rect (at %.4f %.4f) (size %.4f %.4f) (layers "%s.Cu" "%s.Mask"))'
                     % (num, x, (PAD_TOP + PAD_BOT) / 2, width * IN, h, lay, lay))
    no_copper = '(tracks not_allowed) (vias not_allowed) (pads allowed) (copperpour not_allowed) (footprints allowed)'
    s.append(zone(['In1.Cu', 'In2.Cu'], rect(x0, TOP, x1, EDGE), 'no inner planes under the fingers', no_copper))
    s.append(zone(['F.Cu', 'B.Cu'], rect(x0, PAD_BOT, x1, EDGE), 'bevel: no copper', no_copper))
    s.append(')')
    open('%s/%s.kicad_mod' % (LIB, name), 'w').write('\n'.join(s) + '\n')

edge('Multibus_P1', 43, 0.270, 0.156, 0.093, 0.128, 6.963,
     'Multibus I P1, 86 contacts on 0.156 in, odd on the component side. IEEE 796 Fig. 33 and Detail B: first contact 0.270 in from the datum, 0.093 in wide, top 0.300 in from the edge; stops 1.0 mm short of the edge for the bevel')
edge('Multibus_P2', 30, 8.120, 0.100, 0.050, 8.030, 11.110,
     'Multibus I P2, 60 contacts on 0.100 in, odd on the component side. IEEE 796 Fig. 33 and Detail A: first contact 8.120 in from the datum, 0.050 in wide, top 0.300 in from the edge; stops 1.0 mm short of the edge for the bevel')

d = 0.109 * IN
open('%s/Ejector_Hole.kicad_mod' % LIB, 'w').write('\n'.join([
    '(footprint "Ejector_Hole"', '  (version 20240108)', '  (generator "Multibus-FPGA")', '  (layer "F.Cu")',
    '  (descr "Card ejector mounting hole, IEEE 796 Fig. 33: 0.109 in, unplated")', '  (tags "Multibus ejector")',
    '  (attr exclude_from_pos_files exclude_from_bom board_only)',
    '  (fp_text reference "REF**" (at 0 -2.5) (layer "F.SilkS") hide (effects (font (size 1 1) (thickness 0.15))))',
    '  (fp_text value "Ejector_Hole" (at 0 2.5) (layer "F.Fab") (effects (font (size 1 1) (thickness 0.15))))',
    '  (pad "" np_thru_hole circle (at 0 0) (size %.4f %.4f) (drill %.4f) (layers "*.Cu" "*.Mask"))' % (d, d, d),
    ')']) + '\n')
print('ok')
