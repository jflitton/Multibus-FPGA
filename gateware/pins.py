# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

# Write the constraint file (LPF) for a gateware build from the two pin lists:
#   ../hardware/fpga-pins.csv  the carrier's 106 pins (the PCB's pin map)
#   module-pins.csv            the module's own: 25 MHz clock, RGB LED, iCELink serial, SDRAM, microSD
# Names ending in a number become vector bits where the top level declares a vector (A0 -> A[0]).
#   python3 pins.py ../hardware/fpga-pins.csv module-pins.csv [design.json] > pins.lpf
# With Yosys's netlist, a clock gets its frequency only if the design has that port (nextpnr warns otherwise).
import csv, json, re, sys

VECTORS = ('A', 'D', 'EXP', 'SDRAM_A', 'SDRAM_DQ', 'SDRAM_BA', 'SDRAM_DQM', 'SD_D')
OUT = 'IO_TYPE=LVCMOS33 SLEWRATE=SLOW DRIVE=4'  # carrier outputs: low drive, slow edges (carrier.md, B19)
IN = 'IO_TYPE=LVCMOS33 PULLMODE=NONE'           # inputs a carrier part drives: no pull (the ECP5's default is DOWN)


def port(name):
    m = re.fullmatch(r'(.*?)(\d+)', name)
    return '%s[%s]' % m.groups() if m and m.group(1) in VECTORS else name


def carrier(r):
    """IOBUF settings for a carrier pin, by its group in fpga-pins.csv."""
    if r['group'] in ('RX',) or r['signal'] == 'SR_DIN':
        return IN
    if r['group'] in ('XA', 'XB', 'XD'):  # bus transceivers: inputs, or outputs when a role drives the bus
        return OUT + ' PULLMODE=NONE'
    if r['group'] == 'EXP':  # A20-A23 read 0 with no 24-bit adapter (active low); spare pins don't float
        return OUT + (' PULLMODE=UP' if r['signal'] in ('A20', 'A21', 'A22', 'A23') else ' PULLMODE=DOWN')
    return OUT  # CTL, Q, and the shift register's clock, strobe and data


def module(r):
    if r['group'] == 'SDRAM':
        return 'IO_TYPE=LVCMOS33 SLEWRATE=FAST'  # 100 MHz, as Muse Lab's demo and LiteX set them
    if r['group'] == 'SD':  # as LiteX sets them; CMD and DAT0-3 idle high (the SD spec's pull-ups)
        return 'IO_TYPE=LVCMOS33 SLEWRATE=FAST' + ('' if r['signal'] == 'SD_CLK' else ' PULLMODE=UP')
    if r['signal'] == 'UART_RX':
        return 'IO_TYPE=LVCMOS33 PULLMODE=UP'    # idle high while the iCELink's USART isn't driving it
    return 'IO_TYPE=LVCMOS33'


lines = []
for path, attrs in ((sys.argv[1], carrier), (sys.argv[2], module)):
    for r in csv.DictReader(open(path)):
        p = port(r['signal'])
        lines.append('LOCATE COMP "%s" SITE "%s";' % (p, r['ball']))
        lines.append('IOBUF PORT "%s" %s;' % (p, attrs(r)))
ports = None
if len(sys.argv) > 3:
    ports = {p for m in json.load(open(sys.argv[3]))['modules'].values() for p in m['ports']}
for p, mhz in (('CLK25', 25), ('BCLK_IN', 10)):  # BCLK/: B15, a 100 ns period at the fastest (a master's arbiter)
    if ports is None or p in ports:
        lines.append('FREQUENCY PORT "%s" %d MHZ;' % (p, mhz))
print('\n'.join(lines))
