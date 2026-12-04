# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

# Write a throwaway design that uses every pin in fpga-pins.csv the way the card does, plus its constraint file.
# RX lines and the '165's output are inputs (BCLK_IN, CCLK_IN clock registers), XA/XB/XD/EXP are tri-state, the rest are
# outputs. DAT_DIR and XACK_EN come straight from the command inputs, so nextpnr times the command-to-release path
# (B8). Outputs are slow slew, 4 mA (B19).
import csv, os, sys

rows = list(csv.DictReader(open(sys.argv[1])))
out = sys.argv[2]
ins = [r for r in rows if r['group'] == 'RX' or r['signal'] == 'SR_DIN']
bid = [r for r in rows if r['group'] in ('XD', 'XA', 'XB', 'EXP')]
outs = [r for r in rows if r not in ins and r not in bid]
n = len(bid)

v = ['module top(']
v.append(',\n'.join(['  input  wire ' + r['signal'] for r in ins] +
                    ['  output wire ' + r['signal'] for r in outs] +
                    ['  inout  wire ' + r['signal'] for r in bid]))
v.append(');')
v.append('  reg [%d:0] q, oe; reg [31:0] s; reg [7:0] c; wire [%d:0] din;' % (n - 1, n - 1))
for i, r in enumerate(bid):
    v.append("  assign %s = oe[%d] ? q[%d] : 1'bz; assign din[%d] = %s;" % (r['signal'], i, i, i, r['signal']))
data_ins = ' ^ '.join(r['signal'] for r in ins if r['signal'] not in ('BCLK_IN', 'CCLK_IN'))
v.append('  always @(posedge BCLK_IN) begin s <= {s[30:0], %s ^ ^din}; q <= q ^ din ^ {%d{s[0]}}; '
         'oe <= {oe[%d:0], s[31]}; end' % (data_ins, n, n - 2))
v.append('  always @(posedge CCLK_IN) c <= c + 1;')
v.append('  assign DAT_DIR = s[1] & ~(~MRDC & s[2] | ~IORC & s[3]);')
v.append('  assign XACK_EN = s[4] & (~MWTC | ~IOWC | ~MRDC | ~IORC);')
k = 5
for r in outs:
    if r['signal'] not in ('DAT_DIR', 'XACK_EN'):
        v.append('  assign %s = s[%d] ^ c[%d];' % (r['signal'], k % 32, k % 8))
        k += 1
v.append('endmodule')
open(os.path.join(out, 'top.v'), 'w').write('\n'.join(v) + '\n')

lpf = []
for r in rows:
    lpf.append('LOCATE COMP "%s" SITE "%s";' % (r['signal'], r['ball']))
    drive = ' SLEWRATE=SLOW DRIVE=4' if r not in ins else ''
    lpf.append('IOBUF PORT "%s" IO_TYPE=LVCMOS33 PULLMODE=NONE%s;' % (r['signal'], drive))
lpf += ['FREQUENCY PORT "BCLK_IN" 10 MHZ;', 'FREQUENCY PORT "CCLK_IN" 10 MHZ;']
open(os.path.join(out, 'top.lpf'), 'w').write('\n'.join(lpf) + '\n')
print('design: %d inputs, %d outputs, %d tri-state' % (len(ins), len(outs), n))
