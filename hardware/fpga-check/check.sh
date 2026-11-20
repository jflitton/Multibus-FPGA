#!/bin/sh
# Check fpga-pins.csv with the open-source ECP5 tools. Run it after any pin swap.
# Needs (once):  python3 -m venv venv && venv/bin/pip install yowasp-yosys yowasp-nextpnr-ecp5
# then:          PATH=$PWD/venv/bin:$PATH ./check.sh
set -e
here=$(cd "$(dirname "$0")" && pwd)
csv="$here/../fpga-pins.csv"
out="${TMPDIR:-/tmp}/Multibus-FPGA-fpga-check"
mkdir -p "$out"

python3 "$here/xcheck.py" "$csv"
python3 "$here/gen.py" "$csv" "$out"
cd "$out"
yowasp-yosys -q -p 'synth_ecp5 -top top -json top.json' top.v 2>&1 | grep -v 'limited support for tri-state' || true
yowasp-nextpnr-ecp5 --25k --package CABGA256 --speed 6 --json top.json --lpf top.lpf --textcfg top.config \
    > pnr.log 2>&1 || { tail -20 pnr.log; echo 'FAIL: place and route'; exit 1; }
if grep -iE '^(warning|error)' pnr.log; then echo 'FAIL: nextpnr warnings'; exit 1; fi
echo "place and route: $(grep -c LOCATE top.lpf) pins placed, no warnings"

# BCLK/ (SO-DIMM 51, PCLKT0_0) and CCLK/ (103, PCLKT7_1) must reach the clock network on their dedicated routes.
clocks=$(grep -cE '^arc: G_.DCC.CLKI G_JPCLK' top.config || true)
[ "$clocks" = 2 ] || { echo "FAIL: $clocks of 2 clock inputs on dedicated clock routes"; exit 1; }
echo 'clocks: BCLK_IN and CCLK_IN on dedicated clock routes'
grep 'Max delay <async> *-> <async>' pnr.log | tail -1 | sed 's/^Info: Max delay.*: /command to DAT_DIR or XACK_EN, inside the FPGA without pad buffers: /'

yowasp-ecppack top.config top.bit
echo "bitstream: built ($out/top.bit)"
