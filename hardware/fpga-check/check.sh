#!/bin/sh
# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

# Check fpga-pins.csv with the open-source ECP5 tools. Run it after any pin swap.
# Needs OSS CAD Suite (github.com/YosysHQ/oss-cad-suite-build) on PATH; checked with the 2026-11-25 build:
#   PATH=<oss-cad-suite>/bin:$PATH hardware/fpga-check/check.sh
set -e
command -v nextpnr-ecp5 > /dev/null || { echo "FAIL: OSS CAD Suite's bin is not on PATH (see the top of $0)"; exit 1; }
here=$(cd "$(dirname "$0")" && pwd)
csv="$here/../fpga-pins.csv"
out="${TMPDIR:-/tmp}/Multibus-FPGA-fpga-check"
mkdir -p "$out"

python3 "$here/xcheck.py" "$csv"
python3 "$here/gen.py" "$csv" "$out"
cd "$out"
yosys -q -p 'synth_ecp5 -top top -json top.json' top.v 2>&1 | grep -v 'limited support for tri-state' || true
nextpnr-ecp5 --25k --package CABGA256 --speed 6 --json top.json --lpf top.lpf --textcfg top.config \
    > pnr.log 2>&1 || { tail -20 pnr.log; echo 'FAIL: place and route'; exit 1; }
if grep -iE '^(warning|error)' pnr.log; then echo 'FAIL: nextpnr warnings'; exit 1; fi
echo "place and route: $(grep -c LOCATE top.lpf) pins placed, no warnings"

# BCLK/ (SO-DIMM 51, PCLKT0_0) and CCLK/ (103, PCLKT7_1) must reach the clock network on their dedicated routes.
clocks=$(grep -cE '^arc: G_.DCC.CLKI G_JPCLK' top.config || true)
[ "$clocks" = 2 ] || { echo "FAIL: $clocks of 2 clock inputs on dedicated clock routes"; exit 1; }
echo 'clocks: BCLK_IN and CCLK_IN on dedicated clock routes'
grep 'Max delay <async> *-> <async>' pnr.log | tail -1 | sed 's/^Info: Max delay.*: /command to DAT_DIR or XACK_EN, inside the FPGA without pad buffers: /'

ecppack top.config top.bit
echo "bitstream: built ($out/top.bit)"
