# Multibus-FPGA: carrier board

**Status: hardware Rev A.** Everything outside the FPGA. Each part
traces to a requirement in [`requirements.md`](requirements.md) or a row of [`signals.md`](signals.md). The FPGA's
internals are a separate document, later; the carrier needs only BCLK/ and CCLK/ on clock inputs, the control-pin
pulls and bank rules in `signals.md`, and command-to-release paths of about 15 ns inside the FPGA (B8).

Sources beyond the requirements' tags: **[J-K]** Johnson and Kassel, *The Multibus Design Guidebook* (1984), §9.5
and §10.1.1; **[TE]** TE customer drawing C-1473149 rev K3; TI data sheets SCBS260Q ('162245), SCBS258N ('162244), SCBS746B
('126), SCLS414T ('LV595A), SCLSA16 ('LVC165A), SCES201N ('LVC2G32); the iCESugar-Pro v1.3 schematic.

## Parts

| Group | Part | Qty | Package | Job | Traces to |
|---|---|---|---|---|---|
| XA, XB, XD | **SN74LVTH162245** (TI) | 3 | SSOP-48 (DL) | address, BHEN, LOCK, INTA, commands, data | `signals.md` XA/XB/XD |
| RX | **SN74LVTH162244** (TI) | 1 | SSOP-48 (DL) | received control lines to the FPGA | `signals.md` RX |
| Q | **SN74LVTH126** (TI) | 4 | SOIC-14 (D) | open-collector lines, BCLK/, CCLK/ | `signals.md` Q |
| G | **SN74LVC2G32** (TI) | 1 | SSOP-8 (DCT, 0.65 mm) | BPRO/ = BPRN/ OR REQ; BREQ/ | B11, B12, B14 |
| SR | **SN74LV595A** (TI; Nexperia 74LV595D) | 1 | SOIC-16 (D) | the eight INT enables, from the FPGA serially | `signals.md` SR |
| SR | **SN74LVC165A** (TI) | 1 | SOIC-16 (D) | reads the eight INT lines straight off P1, to the FPGA serially | `signals.md` SR |
| | **NCP1117DT33T5G** (onsemi) regulator, 3.3 V 1 A; any 1117-type 3.3 V in DPAK fits (TI LM1117, Diodes AZ1117, ST LD1117) | 1 | DPAK | 3.3 V for the buffers and up to 500 mA for adapters | E5 |
| | silicon rectifier, 1 A (S1A–S1M class, any vendor) | 1 | SMA | P1 +5 V → the module's 5 V pins | E2 |
| | **TE 1473149-4** SO-DIMM socket, DDR2 200-pin, right angle, 5.2 mm stack height (module centreline 3.4 mm up) | 1 | SMD | holds the module parallel to the board | S3, E4; [TE] |
| | iCESugar-Pro v1.3 module | 1 | | the FPGA | S3 |
| | P2 socket strip, 2×30, 2.54 mm, low profile | 1 | through-hole | P2 1:1 | P1, E4 |
| | expansion socket strip, 2×25, 2.54 mm, low profile | 1 | through-hole | below | P3, P4, E4 |
| | card ejectors for 0.062 in boards (Bivar CP series) | 2 | | at [796] Fig. 33's ejector holes | E3 |
| | resistors: 16× 10 kΩ, 3× 1 kΩ, 1× 4.7 kΩ | 20 | 0805 | control-pin pulls, BPRN/ pull-up (`signals.md`) | B5, B16, B18 |
| | capacitors | 26 | 0805; C26 1206; C25 tantalum, B case | below | E8 |

**11 logic chips in six part types** [2026-11-16: four '126s, not five; a dual OR gate drives BPRO/ and BREQ/; the '165 reads the INT fingers itself]. The two shift registers free 12 FPGA pins for the expansion connector: the
INT lines are slow, and 4 pins carry all 16 of their signals (`signals.md` SR).

## Why '162245 and '162244

The module sits at the front edge so its USB port works with the card installed (E6), and the buffers sit right
behind P1. That leaves **about 3.5–6.5 in of trace between the buffers and the FPGA**: the SO-DIMM's signal pins run
from about 18 to 52 mm from the module's USB end. 74LVTH edges are 1–2 ns, and [J-K] §9.5 flags traces of 4 in or
more with edges under 2 ns for ringing and crosstalk.

- **The '162245 has 22 Ω series resistors built into its A-port outputs** and full 64 mA drive on the B port. The
  bus is on the B side, so the damped outputs face the FPGA. Same pinout as the '16245.
- **The '162244 has them on all outputs**, which suits RX: all its outputs go to the FPGA.
- Lines the FPGA drives are tamed in its own I/O settings (slow slew, low drive).

**No series resistors on the bus side:** the spec's V_OL ≤ 0.5 V holds at the rated 16–32 mA (B1), and the LVTH
output alone uses all of it. Bus stubs stay short instead (next section).

## Floor plan

As placed on 2026-11-15 (inches from the [796] Fig. 33 datum). The corner left of XA is being re-placed by hand after
the 2026-11-16 parts change, so its row details below are history:

```
 front edge (faces the front of the cage)                    ejector holes at both top corners
 ┌───────────────────────────────────────────────────────────────────────────┐
 │      D1  skt│ module (USB-C at this corner, x 3.9-4.3)                    │
 │          ║  │   socket runs front → back, pin 1 at the front              │
 │          ║  │   x 2.9-4.3, y 3.2-6.2                                      │
 │          ║  │   microSD underneath at the back end   ┌──────────────────┐ │
 │                                                      │ [expansion strip]│ │
 │                                                      │  adapter on both │ │
 │      Q5  XB 165 595                          LDO     │  strips, up to   │ │
 │     ·····G·····  resistors                           │  100 × 100 mm    │ │
 │  Q4 Q1 RX Q3 Q2  XA       XD                         │ [P2 socket strip]│ │
 └─────────────────── P1 fingers ──────────────────────────── P2 fingers ─────┘
 bus edge
```

- **Buffers beside the fingers they serve**: P1 13–42 (arbitration, commands, XACK/, INH, LOCK/, BHEN/, A16–A19,
  INT) for RX, G, the '126s and XB; 43–58 (address) for XA; 59–74 (data) for XD. Row 1 (courtyards 0.13 in above the
  shoulder, clear of the backplane connector's housing): two '126s, RX, two '126s, XA, XD. Row 2: the fifth '126 and
  XB, then the INT shift registers: the '165 over RX's INT outputs, the '595 over the INT drivers it enables. G sits
  between the rows over RX's left-end inputs, with the BPRN/ pull-up beside it.
- **Bus stubs: up to about 3 in** [decided 2026-11-15, up from 1.5 in]. On the 7628 stackup (PCB, below) the 18 pF
  limit (B3) allows about 3 in per line (`signals.md`), so the buffers can sit back from the fingers with room to
  route; the 1.5 in target had packed them against the fingers. Each line's limit depends on the chips on it: 2.5 in on
  INT0–7/, 2.9 in on the other RX + '126 lines, 3.1 in on XA/XB/XD lines (`signals.md`, Bus loading). The '595 and
  the regulator are the only chips that can sit anywhere. `../hardware/layout/stub_estimate.py` checks the board.
- **The module** inboard of the front edge, socket running front to back, pin 1 (and the module's USB-C) toward the
  front, the socket's latch arms 0.02 in inside the edge. The latch hooks the module's side notch, 20 mm from its
  contact edge (JEDEC MO-224), and the USB-C receptacle sits just past that notch, so the receptacle's mouth ends
  0.15 in inside the board edge. A plug's overmould starts about 2 mm above the carrier and so passes over the edge,
  where the carrier has nothing; its top is about 9 mm up, inside the 0.40 in limit (E4). **No notch in the edge.**
  The module outline is drawn on F.Fab.
- **Nothing on the carrier under the module** (a keep-out area enforces it). TE's drawing puts the module's
  centreline 3.4 mm above the carrier, so its underside is about 2.9 mm up, with the microSD socket and the module's
  own small parts below it. The microSD is on the underside at the back end: with the card out of the cage, unlatch
  the module (it tilts up 25°) to change it.
- **Regulator and its capacitors** by P1's +5 V pins 81–84, right of XD. **The diode** at the socket's front end,
  beside the 22 µF for the module's 5 V pins, which sits by the socket's pins 2–12 (Power).
- **P2 socket strip** directly over the P2 fingers, each column over its pair of fingers (both 0.100 in pitch), and
  the **expansion socket strip** 3.6 in above it, its pin 1 straight above J3's pin 1, on the same 0.100 in grid: an
  adapter is held along both strips' shared length, and J5 is as close to the module as it can be. J3's near row to
  J5's far row is 3.70 in (93.98 mm), so an adapter 100 mm tall spans the two with 3.01 mm to spare at each edge, its
  parts between the strips. It can be 100 mm wide as well, reaching left of J3. Nothing on the carrier under it (a
  keep-out area); traces are fine. The outline is drawn on F.Fab.
- **Card guides:** no parts within 0.25 in of the two side edges ([J-K] §10.1.3); keep-out areas enforce it.

## Connectors

**P2 socket strip (2×30):** P2 1–60, wired 1:1 from the fingers. Nothing else on the card touches P2 (P1). A socket
strip, not a header, so the adapter sits low and P2's voltages aren't on bare pins.

**Expansion socket strip (2×25):** 35 FPGA pins (3.3 V logic), four of them for A20–A23; MASTER and BUF_OE_N; +5 V;
+3.3 V (up to 500 mA, E5); 11 GND. Pin 1 +5 V, 2 +3.3 V, 3/5/7/9 A20–A23, 4 MASTER, 6 BUF_OE_N; GND on 8, 11, 18,
21, 28, 31, 38, 41 and 48–50; EXP0–EXP30 on the rest in pin order. 35 is as many as the FPGA can give (FPGA, below).
EXP0, A22, A21 and A20 are the configuration pins D6, D7, D4 and D5, which can pull low while the FPGA
configures.

**Adapters** plug in with short-tail pins, and socket strip + board + top-side parts stay ≤ 0.40 in (E4). **Adapters
keep their drivers off until BUF_OE_N goes low**, as the card does: until then the FPGA's pins are configuring. **Every
adapter plugs into both strips**, so it's held at both edges with no standoffs. An adapter that uses no P2 lines (a
radio) still fits pins into J3, wired to nothing, to hold it. Up to 100 × 100 mm, JLCPCB's cheapest size. The
**24-bit adapter** carries an SN74LVTH245A beside P2: B side to P2 55–58, A side to the four FPGA pins, DIR = MASTER,
OE = BUF_OE_N, so A20–A23 stay short on the bus and silent until ready (P3, B16). A role that needs other P2 lines or
a radio gets them through its own adapter (P4, S5).

## Power

- **+5 V from P1 in two groups** [as laid out by 2026-11-18]: pins 3–6 (+5V_A) feed the **diode** to the module's
  SO-DIMM 5 V pins (2–12 even) and R20, BPRN/'s pull-up; pins 81–84 (+5V_B) feed the regulator and J5's +5 V. The
  card's worst case of about 1.5 A is shared by the eight contacts. On the module those pins are the USB-C VBUS net, so
  the diode keeps the bus from feeding a USB host and a host from feeding the bus (E2). The module sees about 4.0–4.4 V
  from the bus, which its SY8008 regulators accept; with a cable attached it runs from USB. GND from P1 1, 2, 11, 12,
  75, 76, 85, 86 to the ground plane. Nothing else from P1's power pins (E1).
- **+5V_MOD stays in the socket corner** [decided 2026-11-21]: the diode sits at the socket, so +5V_MOD is only the
  22 mm of 1.0 mm trace from its cathode to C26 and the socket's pins 2–12, and the long run up from pins 3–6 is +5V_A.
  Electrically it makes no difference which end the diode is at. The point is to keep anything else off +5V_MOD: a
  part on it would run from a USB host while the cage is off, and get about 4.2 V with it on. Any new 5 V load
  goes on +5V_A or +5V_B. A wrong connection to +5V_MOD would also show up in layout, as an unrouted line running
  all the way to the socket corner.
- **3.3 V from the regulator**, fed from +5V_B: the 11 logic chips (tens of mA) and up to 500 mA for adapters (E5).
  It drops at most 1.2 V at 800 mA (NCP1117 p. 3), so it needs about 4.5 V in at full load. Worst case about 1.1 W,
  so its tab (3.3 V) has nine vias into the 3.3 V plane, which spreads the heat. The current the drivers sink comes
  from the bus's pull-ups, not this rail.
- **Decoupling and bulk (E8)** [checked against the NCP1117 data sheet, 2026-11-18]: 100 nF at each logic-chip VCC pin
  (4 per 16-bit chip, 1 on each of the other seven: 23); 10 µF ceramic at the regulator's input (C24), the data
  sheet's recommendation (p. 9); **22 µF tantalum** at its output (C25); 22 µF ceramic at the SO-DIMM 5 V pins (C26),
  beside the module's own decoupling. Nothing on +5V_A: the diode only conducts towards the module.
  - The output capacitor compensates the regulator: at least 4.7 µF with an ESR between 33 mΩ and 2.2 Ω (p. 9). A
    ceramic alone, at about 10 mΩ, needs about 20 µF or more (Fig. 12), more than a 22 µF part keeps at 3.3 V, hence
    the tantalum. More ceramic on the rail, an adapter's own bulk included, only adds capacitance and stays stable. A
    second-source 1117 has its own ESR window; check it against C25.
  - A 0.5 A load step moves the output about ±60 mV with 10 µF (Fig. 16); 22 µF does better, and the LVTH parts run
    down to 2.7 V. Bus edges are the 100 nF caps' job: 16 data lines charging the backplane take about 13 nC, roughly
    30 mV from one chip's four caps.

## PCB

Made at JLCPCB [decided 2026-11-15]. Their published limits:
[capabilities](https://jlcpcb.com/capabilities/pcb-capabilities), [gold fingers](https://jlcpcb.com/help/article/jlcpcb-gold-fingers),
[stackups](https://jlcpcb.com/impedance).

- **Outline and fingers** per [796] Fig. 33 (12.00 × 6.75 in): 0.25 in chamfers at the top corners, 0.04 in at the
  tab corners, 0.06 in radii at the shoulders, 0.109 in ejector holes. P1 86 fingers on 0.156 in centres, P2 60 on
  0.100 in (E3).
- **Gold fingers: JLCPCB's ENIG gold** (their fingers are gold only with the ENIG finish, and they list no hard
  gold), **30° bevel**. Thin gold wears through after many insertions; this card goes in and out a handful of times.
  The fingers stop 1.0 mm short of the edge because the bevel must be copper-free. Their tops stay 0.300 in from the
  edge, the spec's "typical" contact length, and the connector touches well above the trimmed end. The solder mask is
  open over each whole tab.
- **Four layers, JLC04161H-7628, 1.6 mm:** signals / ground / 3.3 V / signals [decided 2026-11-15]. 0.21 mm of 7628
  prepreg (εr 4.4) between each outer layer and its plane, round a 1.065 mm core [decided 2026-11-15, replacing
  JLC04161H-3313's 0.1 mm]: a 0.2 mm trace is about 2.2 pF/in (3.3 on 3313), so bus stubs can run about 3 in inside
  B3's 18 pF. Crosstalk is about twice 3313's, roughly 0.2 V between neighbouring bus traces at the spacings below,
  inside the 0.4 V noise margin; it matters only on the clocks and command strobes, which keep their spacing.
  Impedance (about 70 Ω for 0.2 mm) doesn't matter at these lengths. F.Cu, where every chip is, runs over the solid ground plane
  (In1) [J-K] §9.5; B.Cu runs over the 3.3 V plane (In2), which the decoupling caps tie to ground all over the board.
  With ground on both, the two signal layers had to carry the 3.3 V traces as well as the 48-pin chips' fan-out, and
  there wasn't room. The planes are 1.07 mm apart, too far to add decoupling of their own. In2 isn't a third signal
  layer: it's 0.21 mm from B.Cu and 1.07 mm from ground, so its traces would couple to B.Cu's. A short jumper on In2
  is fine where no B.Cu trace crosses the slot it cuts. **No inner copper under the fingers** (keep-out areas in the edge footprints), to
  keep their capacitance down (B3). 1 oz outer, 0.5 oz inner. The stack is 1.59 mm nominal; JLCPCB holds ±10%, wider
  on paper than [796]'s "typical" 0.062 ± 0.005 in.
- **Route classes** (`../hardware/Multibus-FPGA.kicad_pro`):

  | Class | Nets | Track | Trace to trace | To vias, pads, planes | Via (drill/pad) |
  |---|---|---|---|---|---|
  | Default | module to buffers, expansion | 0.15 mm | 0.15 mm | 0.15 mm | 0.3/0.5 mm |
  | Bus | every net on a P1 or P2 finger | 0.2 mm (2.2 pF/in) | 0.3 mm | 0.15 mm | 0.3/0.5 mm |
  | Clock | BCLK/, CCLK/, BCLK_IN/OUT, CCLK_IN/OUT | 0.2 mm | 0.5 mm | 0.15 mm | 0.3/0.5 mm |
  | Power | +5V, +5V_MOD | 1.0 mm | 0.15 mm | 0.15 mm | 0.3/0.5 mm |
  | 3V3 | +3V3 (the In2 plane) | 0.4 mm stubs to vias | 0.15 mm | 0.15 mm | 0.3/0.5 mm (each pin draws milliamps; the regulator's tab gets several) |
  | GND | GND (the In1 plane), stitching | 0.4 mm stubs to vias | 0.15 mm | 0.15 mm | 0.3/0.5 mm |

  The wider trace-to-trace spacings are against crosstalk between parallel traces, so they apply only between
  traces (rules in `../hardware/Multibus-FPGA.kicad_dru`) [decided 2026-11-15]; a via, a pad or the planes need only the
  base spacing. At the pins the clock spacing also falls back to the base 0.15 mm, or a clock trace couldn't reach
  a 0.635 mm pitch pin once its neighbours are routed [decided 2026-11-15]: only track pieces wholly inside the F.Cu
  rule areas named "pins" (each chip's courtyard plus 0.6 mm, and J4's two pad rows out to the end of the pin stubs),
  so clock traces are 0.5 mm from their neighbours everywhere else [2026-11-16; the courtyard test it replaces
  exempted the whole of any track that touched a courtyard, and had let BCLK_OUT run 100 mm at 0.2 mm from BUSY_EN]. The planes stay 0.2 mm clear of other nets' copper: a 0.9 mm hole around a 0.5 mm via, 0.3 mm from
  its drill (JLCPCB asks 0.2). The clocks may change layers [decided 2026-11-15]. On B.Cu their return current runs
  in the 3.3 V plane and crosses to ground at the nearest decoupling cap, which is within 10 mm of every clock via.
  The nets that change layers are the bus-side BCLK/ and CCLK/, with backplane edges into a stub of about 20 pF, so
  the detour costs millivolts. Keeping them on one layer would have roughly doubled CCLK/'s stub.
  **Power pins** [decided 2026-11-15]: every chip's GND pins have their own vias to In1. Every +3V3 pin, including
  the tie-highs, and every cap's +3V3 pad has its own via to In2, with a stub of a millimetre or less, and the space
  under each chip's body is free for signals. The regulator's tab has nine vias into In2, and C25 also joins the tab
  with a 1.0 mm trace. J5's pin 2 joins In2 through its plated hole. The chips draw at most about 130 mA (TI's
  maximum figures, all at once) and J5 up to 500 mA, which the 0.5 oz plane carries with a few millivolts of drop.
  The caps supply the fast current.
- **Board rules:** JLCPCB's limits, kept inside their no-extra-cost tier: vias ≥ 0.3 mm drill with ≥ 0.45 mm pad,
  track and spacing ≥ 0.1 mm, copper ≥ 0.3 mm from the edge, holes ≥ 0.25 mm apart, text ≥ 1.0 mm.
- **Order settings:** 4 layers, 1.6 mm, JLC04161H-7628, ENIG, gold fingers with 30° bevel.
- **Footprints for hand soldering** [decided 2026-11-15]: the 0805 and 1206 parts, the tantalum, D1 and U10 use
  KiCad's hand-solder versions, whose pads reach further past the part for the iron. The SOICs and the TO-252 are easy
  as they are; the four SSOP-48s (0.635 mm pitch) and the SO-DIMM socket (0.6 mm) have no such version and are
  drag-soldered.
- Components ≤ 0.40 in above the board (E4): the socket's latches reach 5.2 mm (6.2 max), the module's top is about
  3.9 mm up and its USB-C receptacle about 7 mm.
- **Ejectors:** Bivar CP-series for 0.062 in boards, the model matched to Fig. 33's holes at layout.
- **Grids** (KiCad's PCB editor settings): placement 0.025 in, routing 0.1 mm (the two fast grids), with magnetic
  pads so a trace starts at a pad's centre. The grid origin is the Fig. 33 datum. The parts sit where the stub search
  put them, off any coarse grid, and the fingers, J3 and J5 were placed by script from the spec's numbers.

## FPGA pin assignment

The assignment is in [`../hardware/fpga-pins.csv`](../hardware/fpga-pins.csv), checked against these rules by the
script that wrote it; pins within a group can still be swapped during layout. It becomes the FPGA's constraint file.

**Checked with the FPGA tools** (2026-11-15): [`../hardware/fpga-check/check.sh`](../hardware/fpga-check/check.sh)
runs the open-source ECP5 tools (yosys, nextpnr-ecp5, ecppack) on the CSV, and is re-run after any pin swap. Every
ball, pad name and bank matches the tools' own package data. A throwaway design using all 106 pins the way the card
does places, routes and builds a bitstream with no warnings, configuration pins 147–155 included. BCLK/ and CCLK/
reach the clock network on their dedicated routes; nextpnr doesn't warn when a clock is off its pin, so the script
checks that itself. ECP5 has no other pin pairings for plain 3.3 V signals: pairs matter only for differential and
DDR I/O, which the card doesn't use.

Rules:
- **BCLK/ and CCLK/ from RX on dedicated clock inputs:** SO-DIMM 51 (PCLKT0_0) and 103 (PCLKT7_1), for the
  shortest, most predictable clock path into the arbitration capture (B10).
- **Pins pulled up, and inputs a carrier part always drives, go on top- or bottom-bank pins** (hot-socket rated):
  BUF_OE_N, BREQ_N, the INIT enable (SO-DIMM 155, SN), and the '165's output, which also stays off the configuration
  pins D4–D7 (`signals.md`).
- **All 35 expansion pins on top- and bottom-bank pins**, so an adapter powered from the carrier's 3.3 V can't power
  the module backwards through its pins. They're every top and bottom pin not needed above, D4–D7 (SO-DIMM 147–153)
  included, hence the adapter rule (Connectors).
- **The bus pins fill all 65 left/right-bank pins.** Order, for the board as placed (`../hardware/layout/fpga_pins.py`,
  2026-11-16): the socket's left row escapes left and its right row right, so everything bound for U4, U2, the '126s,
  the gate and the pull-downs is on the left row and everything bound for U1, U3 and J5 on the right. Along each row
  the pins follow their parts' order across the board, so the fan-outs don't cross. The left row's lowest left/right
  pin carries A14, which goes to U1's nearest pin. **Two crossings are fixed by the module's banks**:
  - The right row has D0–D15 and A0–A3 at its top end, above its expansion block, so they cross the J5 lines. Route
    J5 on B.Cu there.
  - Only 21 of the expansion pins fit on the right row. The other 14 (SO-DIMM 41–71 at the left row's top end, and
    D4–D7) cross to the right under the socket on B.Cu.

  So every J5 line leaves the socket eastwards on B.Cu at its own pin's height and comes down to J5 from the
  north-west, and **the expansion pins are in that order** [2026-11-18]: the lowest one on the board (SO-DIMM 153)
  goes to J5's west end and the highest (41) to its east end, the two rows taken together. No two J5 lines cross, so
  each needs only its via at the socket and reaches J5's plated hole on B.Cu. In a J5 column with two expansion pins
  the even pin (the row further from the module) takes the lower line, and its trace passes through the gap west of
  the odd pin's pad. Before this the right row's block came first and D4–D7's four lines, the lowest on the board,
  went to J5 32–35, across all 21 of the right row's.

  SR_DIN and BUF_OE_N are on the right row's lowest top-bank pins, nearest U13, and can go straight down between the
  rows. SR_DOUT, SR_STB and SR_CLK are on the left row (137–141) but leave it eastwards into the same gap, which
  reverses their order: SR_DOUT is on the lowest pin (141), then SR_STB (139) and SR_CLK (137), so all three run
  straight onto U12's pins 14, 12 and 11 [2026-11-18; SR_DOUT and SR_CLK were the other way round and crossed with four
  vias]. BUF_OE_N drops to B.Cu above U12, passes under them and comes up beside pin 13; its branch to U2 runs down
  west of the pull-downs.
- 71 bus + 35 expansion = **106**, every usable pin (36 top, 5 bottom, 65 left/right: `signals.md`). The 41 top and
  bottom pins carry the 35 expansion pins and 6 bus pins: the four above, BCLK/'s clock input, and REQ, which sits
  beside BREQ_N at the bottom of the left row's top-bank pins. The bus fills the 65 left/right pins exactly, so **35 is the most the expansion
  connector can have**.
  `check.sh` checks these rules. All banks are 3.3 V.

## Left for the BOM and schematic

- MPNs for the socket strips and ejectors.
- Bulk capacitors (Power): C25 from a low-ESR tantalum series (AVX TPS or Kemet T495, about 0.5 Ω, 10 V or more), so
  it stays under the regulator's 2.2 Ω in the cold where a general-purpose part may not; C24 and C26 rated 25 V, since
  a 10 V ceramic keeps only about half its value at 5 V.
- Stock and second sources. The '162245 and '162244 are TI-only: the Nexperia and onsemi equivalents are obsolete.
  The 'LVC165A is TI-only too. Nexperia's 74LV595D has the same package and pinout as TI's 'LV595A; confirm from its
  data sheet (not reachable from here) that it specifies Ioff like TI's before listing it.
  Choose the DL (SSOP) or DGG (TSSOP) footprint with that check.
