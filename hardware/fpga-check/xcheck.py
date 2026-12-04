# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

# Check fpga-pins.csv against the ECP5 toolchain's own package database (Project Trellis, LFE5U-25F, CABGA256):
# every ball exists, is used once, and has the pad name and bank the CSV says. The database is the one beside
# nextpnr-ecp5 on PATH: <suite>/bin/nextpnr-ecp5 and <suite>/share/trellis/database.
import csv, json, os, shutil, sys

nextpnr = shutil.which('nextpnr-ecp5') or sys.exit('FAIL: nextpnr-ecp5 is not on PATH')
db = json.load(open(os.path.join(os.path.dirname(nextpnr), '..',
                                 'share/trellis/database/ECP5/LFE5U-25F/iodb.json')))
pkg = db['packages']['CABGA256']
meta = {(m['row'], m['col'], m['pio']): m for m in db['pio_metadata']}
maxc = max(v['col'] for v in pkg.values())


def pad(ball):
    v = pkg[ball]
    r, c, p = v['row'], v['col'], v['pio']
    side = 'PT%d' % c if r == 0 else 'PL%d' % r if c == 0 else 'PR%d' % r if c == maxc else 'PB%d' % c
    return side + p, meta[(r, c, p)]['bank']


bad, seen = 0, set()
for row in csv.DictReader(open(sys.argv[1])):
    b = row['ball']
    if b in seen:
        print('ball used twice:', b); bad += 1
    seen.add(b)
    if b not in pkg:
        print('no such ball:', row); bad += 1
        continue
    name, bank = pad(b)
    if name != row['pad'] or str(bank) != row['bank']:
        print('%s (SO-DIMM %s, ball %s): CSV says %s bank %s, toolchain says %s bank %s'
              % (row['signal'], row['sodimm_pin'], b, row['pad'], row['bank'] or '?', name, bank)); bad += 1
# The board's rules (carrier.md, FPGA): pins an always-powered carrier part or an adapter can drive, and pins pulled up,
# go on the hot-socket-rated top and bottom banks; the clocks on their dedicated inputs; INIT's enable on SN; the
# '165's output (always driven) off the configuration pins, which can pull low while the FPGA configures.
rows = list(csv.DictReader(open(sys.argv[1])))
for row in rows:
    s = row['signal']
    if (row['group'] == 'EXP' or s in ('BUF_OE_N', 'BREQ_N', 'INIT_EN', 'SR_DIN')) and row['side'] not in ('PT', 'PB'):
        print('%s must be on a top or bottom bank, not SO-DIMM %s (%s)' % (s, row['sodimm_pin'], row['pad'])); bad += 1
    want = {'BCLK_IN': '51', 'CCLK_IN': '103', 'INIT_EN': '155'}.get(s)
    if want and row['sodimm_pin'] != want:
        print('%s must be on SO-DIMM %s' % (s, want)); bad += 1
    if s == 'SR_DIN' and row['dual_function'].startswith(('D', 'SN')):
        print('SR_DIN must not be on a configuration pin'); bad += 1
print('pin map: %d rows, %d problems (balls, pads, banks and the board rules)' % (len(seen), bad))
sys.exit(1 if bad else 0)
