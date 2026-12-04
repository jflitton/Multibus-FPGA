#!/bin/sh
# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

# Build a bitstream for one top level (docs/gateware.md). Needs OSS CAD Suite on PATH, as hardware/fpga-check does:
#   PATH=<oss-cad-suite>/bin:$PATH gateware/build.sh analyzer
#   ... gateware/build.sh i215 CSU=1        # top-level parameters as NAME=VALUE
#   SEED=3 gateware/build.sh ...            # nextpnr's placement seed (default 1), when a build lands short of 100 MHz
# Output in gateware/build/<top>/ (with parameters, <top>-<NAME><VALUE>.../): <top>.bit for the iCELink drive, the
# logs and nextpnr's report.
set -e
command -v nextpnr-ecp5 > /dev/null || { echo "FAIL: OSS CAD Suite's bin is not on PATH (see the top of $0)"; exit 1; }
top=${1:-analyzer}
[ $# -gt 0 ] && shift
params=""
tag=""
for p in "$@"; do
    case $p in *=*) ;; *) echo "FAIL: $p isn't NAME=VALUE"; exit 1 ;; esac
    params="$params chparam -set ${p%%=*} ${p#*=} ${top}_top;"
    tag="$tag-${p%%=*}${p#*=}"
done
here=$(cd "$(dirname "$0")" && pwd)
out="$here/build/$top$tag"
mkdir -p "$out"

yosys -q -l "$out/yosys.log" -p "$params synth_ecp5 -top ${top}_top -json $out/$top.json" "$here"/rtl/*.v "$here/$top"/*.v \
    2> "$out/yosys.err" || { cat "$out/yosys.err"; echo 'FAIL: synthesis'; exit 1; }
grep -v 'limited support for tri-state' "$out/yosys.err" || true
# a signal set from two always blocks simulates, but yosys ties the conflicting bits to a constant
if grep -q 'conflicting drivers' "$out/yosys.err"; then echo 'FAIL: a signal with more than one driver'; exit 1; fi
python3 "$here/pins.py" "$here/../hardware/fpga-pins.csv" "$here/module-pins.csv" "$out/$top.json" > "$out/pins.lpf"
nextpnr-ecp5 --25k --package CABGA256 --speed 6 --freq 100 --seed "${SEED:-1}" --json "$out/$top.json" --lpf "$out/pins.lpf" \
    --textcfg "$out/$top.config" --report "$out/report.json" > "$out/pnr.log" 2>&1 \
    || { tail -20 "$out/pnr.log"; echo 'FAIL: place and route'; exit 1; }
if grep -iE '^(warning|error)' "$out/pnr.log"; then echo 'FAIL: nextpnr warnings'; exit 1; fi
# each clock's last figure: after routing (the first is nextpnr's estimate before it)
grep -E '^Info: Max frequency for clock' "$out/pnr.log" | sed 's/^Info: //; s/  */ /g' \
    | awk -F"'" '{last[$2] = $0} END {for (c in last) print last[c]}' | sort
grep -E '^Info: +(logic LUTs|DP16KD|TRELLIS_FF|EHXPLLL):' "$out/pnr.log" | head -4 | sed 's/^Info: *//'

ecppack --compress "$out/$top.config" "$out/$top.bit"
echo "bitstream: $out/$top.bit"
