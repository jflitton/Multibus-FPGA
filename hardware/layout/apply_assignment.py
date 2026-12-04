# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

# Rewire schematic pins from a REF.PIN=NET list (NET may be NC), by editing the global labels that sit on the pin ends:
# rename a label, add one (oriented like its neighbours on the same symbol side) or remove one, and move the no-connect
# flags to match. Then regenerate the netlist and check every listed pin; on any mismatch the schematic is restored.
# usage: apply_assignment.py <schematic> <assignment.txt>
import os, re, subprocess, sys, tempfile, uuid
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import netlist as nl

SCH, ASG = sys.argv[1], sys.argv[2]
CLI = '/Applications/KiCad/KiCad.app/Contents/MacOS/kicad-cli'
want = {}
for line in open(ASG):
    if line.strip():
        k, n = line.strip().split('='); r, p = k.rsplit('.', 1); want[(r, p)] = None if n == 'NC' else n

def block(s, i):                                       # balanced (...) starting at s[i]
    d, j, q = 0, i, False
    while True:
        c = s[j]
        if q:
            if c == '\\': j += 1
            elif c == '"': q = False
        elif c == '"': q = True
        elif c == '(': d += 1
        elif c == ')':
            d -= 1
            if d == 0: return i, j + 1
        j += 1

s = orig = open(SCH).read()
def libpins(libid):
    i = s.find('(symbol "%s"' % libid); b, e = block(s, i); blk = s[b:e]; out = {}
    for m in re.finditer(r'\(symbol "[^"]*_(\d+)_(\d+)"', blk):
        sb, se = block(blk, m.start()); sub = blk[sb:se]
        for pm in re.finditer(r'\(pin \w+ \w+\s+\(at ([-\d.]+) ([-\d.]+) (\d+)\)', sub):
            pb, pe = block(sub, pm.start()); num = re.search(r'\(number "([^"]+)"', sub[pb:pe]).group(1)
            out[num] = (int(m.group(1)), float(pm.group(1)), float(pm.group(2)), int(pm.group(3)))
    return out
insts = {}
for m in re.finditer(r'\n\t\(symbol\n\t\t\(lib_id "([^"]+)"\)\n\t\t\(at ([-\d.]+) ([-\d.]+) (\d+)\)\n\t\t\(unit (\d+)\)', s):
    b, e = block(s, m.start() + 1); ref = re.search(r'\(property "Reference" "([^"]+)"', s[b:e]).group(1)
    insts[(ref, int(m.group(5)))] = (m.group(1), float(m.group(2)), float(m.group(3)), int(m.group(4)))
cache = {}
def endpoint(ref, pin):                                # schematic = library with Y inverted (all instances at 0 deg)
    libid = [v[0] for k, v in insts.items() if k[0] == ref][0]
    lp = cache.setdefault(libid, libpins(libid))
    u, lx, ly, ang = lp[pin]
    key = (ref, u) if (ref, u) in insts else (ref, 1)
    _, X, Y, rot = insts[key]; assert rot == 0, (ref, pin)
    return (round(X + lx, 2), round(Y - ly, 2)), ang, key

def scan():
    labels, ncs = {}, {}
    for m in re.finditer(r'\t\(global_label "((?:[^"\\]|\\.)*)"', s):    # top-level items, one tab in
        b, e = block(s, m.start() + 1); a = re.search(r'\(at ([-\d.]+) ([-\d.]+) (\d+)\)', s[b:e])
        labels[(round(float(a.group(1)), 2), round(float(a.group(2)), 2))] = (b - 1, e, m.group(1))
    for m in re.finditer(r'\t\(no_connect', s):
        b, e = block(s, m.start() + 1); a = re.search(r'\(at ([-\d.]+) ([-\d.]+)\)', s[b:e])
        ncs[(round(float(a.group(1)), 2), round(float(a.group(2)), 2))] = (b - 1, e)
    return labels, ncs
labels, ncs = scan()

edits, adds, n_ren, n_add, n_del = [], [], 0, 0, 0
for (ref, pin), n in want.items():
    pt, ang, key = endpoint(ref, pin)
    lab = labels.get(pt)
    if n is None:
        if lab:
            edits.append((lab[0], lab[1], '')); n_del += 1
        if pt not in ncs:
            adds.append('\t(no_connect\n\t\t(at %g %g)\n\t\t(uuid "%s")\n\t)\n' % (pt[0], pt[1], uuid.uuid4()))
        continue
    if pt in ncs:
        edits.append((ncs[pt][0], ncs[pt][1], ''))
    if lab:
        if lab[2] != n:
            b, e, old = lab
            blk = s[b:e].replace('(global_label "%s"' % old, '(global_label "%s"' % n, 1)
            edits.append((b, e, blk)); n_ren += 1
        continue
    # new label: copy a neighbour's block (same symbol unit, same pin direction) and move it
    sib = None
    for (r2, p2) in [(r, p) for (r, p) in want if r == ref] + [(ref, q) for q in cache[insts[key][0]]]:
        pt2, ang2, key2 = endpoint(r2, p2)
        if key2 == key and ang2 == ang and pt2 in labels:
            sib = labels[pt2]; break
    b, e, old = sib
    blk = s[b:e].replace('(global_label "%s"' % old, '(global_label "%s"' % n, 1)
    blk = re.sub(r'\(at [-\d.]+ [-\d.]+ (\d+)\)', lambda m: '(at %g %g %s)' % (pt[0], pt[1], m.group(1)), blk, count=1)
    blk = re.sub(r'\(uuid "[^"]+"\)', '(uuid "%s")' % uuid.uuid4(), blk)
    adds.append(blk + '\n'); n_add += 1
for b, e, rep in sorted(edits, reverse=True):
    s = s[:b] + rep + s[e:]
body = s.rstrip(); assert body.endswith(')')
s = body[:-1] + ''.join(adds) + ')\n'
open(SCH, 'w').write(s)

tmp = tempfile.mktemp(suffix='.net')
subprocess.run([CLI, 'sch', 'export', 'netlist', '--format', 'kicadsexpr', '-o', tmp, SCH], capture_output=True, check=True)
root = nl.parse(open(tmp).read()); got = {}
for nn in nl.find(nl.find(root, 'nets')[0], 'net'):
    for x in nl.find(nn, 'node'):
        got[(nl.val(x, 'ref'), nl.val(x, 'pin'))] = nl.val(nn, 'name')
bad = [(k, v, got.get(k)) for k, v in want.items()
       if not (got.get(k) == v or (v is None and (got.get(k) or 'unconnected').startswith('unconnected')))]
if bad:
    open(SCH, 'w').write(orig)
    sys.exit('restored the schematic: %d pins wrong, e.g. %s' % (len(bad), bad[:5]))
print('%d pins checked: %d labels renamed, %d added, %d removed' % (len(want), n_ren, n_add, n_del))
