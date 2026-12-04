# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

"""Write carrier.v, the bench's model of the carrier, from the schematic's netlist (docs/gateware.md, Bench).

    python3 gen_carrier.py            # exports the netlist with kicad-cli, writes carrier.v beside this file
    python3 gen_carrier.py --check    # fails if carrier.v isn't what the schematic gives

Each chip becomes an instance of its model in parts.v, wired pin by pin by package pin number, so the bench wires the
parts exactly as the board does. Two cross-checks, so a wrong symbol or pin map shows up here rather than being copied
into the bench:
  - every pin's name in the schematic symbol matches the TI pinout the model was written from (PINOUTS);
  - every SO-DIMM pin's net matches its signal in hardware/fpga-pins.csv.
Resistors to a rail become pulls; capacitors, the regulator, the diode and the connectors are left out. The ports are
the P1 lines (named as the spec does: ~{ADR0} -> ADR0_n), the FPGA's pins (as fpga-pins.csv names them) and the rails.
"""

from __future__ import annotations

import csv
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
SCH = ROOT / "hardware" / "Multibus-FPGA.kicad_sch"
PINS = ROOT / "hardware" / "fpga-pins.csv"
OUT = HERE / "carrier.v"

# Package pin -> the name the TI data sheet gives it, spelt as the schematic's symbols spell it.
_245 = {1: "1DIR", 24: "2DIR", 25: "~{2OE}", 48: "~{1OE}"}
_245.update({p: "1B%d" % (i + 1) for i, p in enumerate([2, 3, 5, 6, 8, 9, 11, 12])})
_245.update({p: "2B%d" % (i + 1) for i, p in enumerate([13, 14, 16, 17, 19, 20, 22, 23])})
_245.update({p: "1A%d" % (i + 1) for i, p in enumerate([47, 46, 44, 43, 41, 40, 38, 37])})
_245.update({p: "2A%d" % (i + 1) for i, p in enumerate([36, 35, 33, 32, 30, 29, 27, 26])})
_244 = {1: "~{1OE}", 48: "~{2OE}", 25: "~{3OE}", 24: "~{4OE}"}
for n, ys, as_ in ((1, [2, 3, 5, 6], [47, 46, 44, 43]), (2, [8, 9, 11, 12], [41, 40, 38, 37]),
                   (3, [13, 14, 16, 17], [36, 35, 33, 32]), (4, [19, 20, 22, 23], [30, 29, 27, 26])):
    _244.update({p: "%dY%d" % (n, i + 1) for i, p in enumerate(ys)})
    _244.update({p: "%dA%d" % (n, i + 1) for i, p in enumerate(as_)})
for d in (_245, _244):
    d.update({p: "GND" for p in (4, 10, 15, 21, 28, 34, 39, 45)})
    d.update({p: "VCC" for p in (7, 18, 31, 42)})
PINOUTS = {
    "SN74LVTH162245DLR": ("sn74lvth162245", 48, _245),
    "SN74LVTH162244DLR": ("sn74lvth162244", 48, _244),
    "SN74LVTH126DR": ("sn74lvth126", 14, {1: "1OE", 2: "1A", 3: "1Y", 4: "2OE", 5: "2A", 6: "2Y", 7: "GND", 8: "3Y",
                                          9: "3A", 10: "3OE", 11: "4Y", 12: "4A", 13: "4OE", 14: "VCC"}),
    # TI's 1A 1B 2Y GND 2A 2B 1Y VCC; the symbol names only the rails
    "SN74LVC2G32DCTR": ("sn74lvc2g32", 8, {4: "GND", 8: "VCC"}),
    "SN74LV595ADR": ("sn74lv595a", 16, {1: "QB", 2: "QC", 3: "QD", 4: "QE", 5: "QF", 6: "QG", 7: "QH", 8: "GND",
                                        9: "QH'", 10: "~{SRCLR}", 11: "SRCLK", 12: "RCLK", 13: "~{OE}", 14: "SER",
                                        15: "QA", 16: "VCC"}),
    # TI's SH/LD, CLK, E-H, QH/, QH, SER, A-D, CLK INH; the symbol uses the 74HC165 names
    "SN74LVC165ADR": ("sn74lvc165a", 16, {1: "~{PL}", 2: "CP", 3: "D4", 4: "D5", 5: "D6", 6: "D7", 7: "~{Q7}",
                                          8: "GND", 9: "Q7", 10: "DS", 11: "D0", 12: "D1", 13: "D2", 14: "D3",
                                          15: "~{CE}", 16: "VCC"}),
}
RAILS = {"GND": "GND", "+3V3": "VCC3V3", "+5V_A": "VCC5_A", "+5V_B": "VCC5_B", "+5V_MOD": "VCC5_MOD"}
SKIP = re.compile(r"^(C\d+|D\d+|U11|J[1-5])$")  # capacitors, diode, regulator, connectors


def kicad_cli() -> str:
    for c in (os.environ.get("KICAD_CLI"), shutil.which("kicad-cli"),
              "/Applications/KiCad/KiCad.app/Contents/MacOS/kicad-cli"):
        if c and Path(c).exists():
            return c
    sys.exit("FAIL: kicad-cli not found; set KICAD_CLI")


def netlist() -> str:
    with tempfile.TemporaryDirectory() as d:
        out = Path(d) / "carrier.net"
        subprocess.run([kicad_cli(), "sch", "export", "netlist", "--format", "kicadsexpr", "-o", str(out), str(SCH)],
                       check=True, capture_output=True)
        return out.read_text()


def parse(text: str):
    comps = dict(re.findall(r'\(comp\s+\(ref "([^"]+)"\)\s+\(value "([^"]+)"', text))
    nets = {}
    for m in re.finditer(r'\(net\s+\(code "\d+"\)\s+\(name "([^"]+)"\)(.*?)(?=\(net\s+\(code|\Z)', text, re.S):
        nets[m.group(1)] = [(r, int(p), (f or "").rsplit("_", 1)[0]) for r, p, f in re.findall(
            r'\(ref "([^"]+)"\)\s+\(pin "(\d+)"\)(?:\s+\(pinfunction "([^"]*)"\))?', m.group(2))]
    return comps, nets


def vname(net: str) -> str:
    if net in RAILS:
        return RAILS[net]
    m = re.fullmatch(r"~\{(\w+)\}", net)
    if m:
        return m.group(1) + "_n"
    if re.fullmatch(r"[A-Za-z_]\w*", net):
        return net
    return "n_" + re.sub(r"\W+", "_", net).strip("_")


def generate(text: str) -> str:
    comps, nets = parse(text)
    errors = []
    pin_net = {}  # (ref, pin) -> net
    for net, nodes in nets.items():
        for ref, pin, func in nodes:
            pin_net[(ref, pin)] = net
            part = PINOUTS.get(comps.get(ref, ""))
            if part and pin in part[2] and func and func != part[2][pin]:
                errors.append("%s pin %d is %r in the symbol, %r in TI's pinout" % (ref, pin, func, part[2][pin]))

    rows = list(csv.DictReader(open(PINS)))
    fpga = []
    for r in rows:
        net = pin_net.get(("J4", int(r["sodimm_pin"])))
        if net != r["signal"]:
            errors.append("SO-DIMM %s is %r in the schematic, %r in fpga-pins.csv" % (r["sodimm_pin"], net, r["signal"]))
        fpga.append(r["signal"])
    bus = sorted({vname(n) for (ref, _), n in pin_net.items()
                  if ref == "J1" and n not in RAILS and not n.startswith("unconnected")})
    if errors:
        sys.exit("FAIL:\n  " + "\n  ".join(errors))

    lines = ["// SPDX-FileCopyrightText: 2026 Jeff Flitton", "// SPDX-License-Identifier: CERN-OHL-S-2.0", "",
             "// The carrier, from the schematic's netlist. Written by gen_carrier.py; don't edit.", "",
             "module carrier ("]
    lines.append("    // P1\n    " + ",\n    ".join("inout wire %s" % b for b in bus) + ",")
    lines.append("    // the FPGA's pins (hardware/fpga-pins.csv)\n    " +
                 ",\n    ".join("inout wire %s" % s for s in fpga) + ",")
    lines.append("    // rails\n    " + ",\n    ".join("inout wire %s" % v for v in RAILS.values()))
    lines.append(");")
    ports = set(bus) | set(fpga) | set(RAILS.values())
    internal = sorted({vname(n) for n in nets if not n.startswith("unconnected")} - ports)
    used = {vname(pin_net[k]) for k in pin_net
            if not SKIP.match(k[0]) and comps.get(k[0], "") in PINOUTS}
    internal = [n for n in internal if n in used or any(vname(pin_net[(r, p)]) == n for r, p in pin_net
                                                        if r.startswith("R"))]
    if internal:
        lines.append("    wire " + ", ".join(internal) + ";")
    lines.append("")
    for ref in sorted(comps, key=lambda r: (re.sub(r"\d", "", r), int(re.sub(r"\D", "", r) or 0))):
        value = comps[ref]
        if SKIP.match(ref):
            continue
        if ref.startswith("R"):
            a, b = pin_net[(ref, 1)], pin_net[(ref, 2)]
            rail, sig = (a, b) if a in RAILS else (b, a)
            if rail not in RAILS or sig in RAILS:
                sys.exit("FAIL: %s isn't between a rail and a signal" % ref)
            if rail == "GND":
                lines.append("    pull_down %s (.net(%s));  // %s" % (ref, vname(sig), value))
            else:
                lines.append("    pull_up %s (.rail(%s), .net(%s));  // %s to %s" % (ref, RAILS[rail], vname(sig),
                                                                             value, rail))
            continue
        if value not in PINOUTS:
            sys.exit("FAIL: no model for %s (%s)" % (ref, value))
        model, npins, _ = PINOUTS[value]
        conns = []
        for p in range(1, npins + 1):
            net = pin_net.get((ref, p))
            conns.append(".p%d(%s)" % (p, "" if net is None or net.startswith("unconnected") else vname(net)))
        body = ", ".join(conns)
        wrapped = []
        while len(body) > 108:
            cut = body.rfind(", ", 0, 108)
            wrapped.append(body[:cut + 1])
            body = body[cut + 2:]
        wrapped.append(body)
        lines.append("    %s %s (\n        %s\n    );" % (model, ref, "\n        ".join(wrapped)))
    lines.append("endmodule")
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    v = generate(netlist())
    if "--check" in sys.argv:
        if not OUT.exists() or OUT.read_text() != v:
            sys.exit("FAIL: carrier.v doesn't match the schematic; run gen_carrier.py")
        print("carrier.v matches the schematic")
    else:
        OUT.write_text(v)
        print("wrote", OUT)
