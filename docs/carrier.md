# Carrier board

Everything outside the FPGA: the parts, what the card does with each bus line, the FPGA's pins, power and the PCB.
Requirement IDs (B2, R2, …) are in [`requirements.md`](requirements.md). Pin numbers and driver classes are from
[796] Tables 3 and 4 ([`multibus.md`](multibus.md)).

Sources besides the requirements' tags: **[J-K]** §9.5 and §10.1; **[TE]** TE customer drawing C-1473149 rev K3; TI
data sheets SCBS260Q ('162245), SCBS258N ('162244), SCBS746B ('126), SCLS414T ('LV595A), SCLSA16 ('LVC165A) and
SCES201N ('LVC2G32); the iCESugar-Pro v1.3 schematic.

## Parts

| Group | Part | Qty | Package | Job | Req |
|---|---|---|---|---|---|
| XA, XB, XD | **SN74LVTH162245** (TI) | 3 | SSOP-48 (DL) | address, BHEN/, LOCK/, INTA/, commands, data | B1–B4 |
| RX | **SN74LVTH162244** (TI) | 1 | SSOP-48 (DL) | received control lines to the FPGA | B10 |
| Q | **SN74LVTH126** (TI) | 4 | SOIC-14 (D) | open-collector lines, BCLK/, CCLK/ | B2 |
| G | **SN74LVC2G32** (TI) | 1 | SSOP-8 (DCT, 0.65 mm) | BPRO/ = BPRN/ OR REQ; BREQ/ | B11, B12, B14 |
| SR | **SN74LV595A** (TI; Nexperia 74LV595D) | 1 | SOIC-16 (D) | the eight INT enables, from the FPGA serially | R4.2 |
| SR | **SN74LVC165A** (TI) | 1 | SOIC-16 (D) | reads the eight INT lines straight off P1, to the FPGA serially | R4.2 |
| | **NCP1117DT33T5G** (onsemi) regulator, 3.3 V 1 A; any 1117-type 3.3 V in DPAK fits (TI LM1117, Diodes AZ1117, ST LD1117) | 1 | DPAK | 3.3 V for the buffers and up to 500 mA for adapters | E5 |
| | silicon rectifier, 1 A (S1A–S1M class, any vendor) | 1 | SMA | P1 +5 V to the module's 5 V pins | E2 |
| | **TE 1473149-4** SO-DIMM socket, DDR2 200-pin, right angle, 5.2 mm stack height (module centreline 3.4 mm up) | 1 | SMD | holds the module parallel to the board | S3, E4 |
| | iCESugar-Pro v1.3 module | 1 | | the FPGA | S3 |
| | P2 socket strip, 2×30, 2.54 mm, low profile | 1 | through-hole | P2 1:1 | P1, E4 |
| | expansion socket strip, 2×25, 2.54 mm, low profile | 1 | through-hole | Connectors, below | P3, P4, E4 |
| | card ejectors for 1.6 mm boards (Bivar CP series) | 2 | | at [796] Fig. 33's ejector holes | E3 |
| | resistors: 16× 10 kΩ, 3× 1 kΩ, 1× 4.7 kΩ | 20 | 0805 | control-pin pulls, BPRN/'s pull-up | B5, B16, B18 |
| | capacitors | 26 | 0805; C26 1206; C25 tantalum, B case | Power, below | E8 |

That's 11 logic chips in six types. The FPGA does the rest: it holds the address, steers bytes, decodes everything,
samples arbitration on BCLK/, and keeps the CSU's 512 KB in the module's SDRAM. The two shift registers carry all 16
INT signals on 4 FPGA pins, since the INT lines are slow, and that leaves 12 more pins for the expansion connector.

C25 and C26 are both 22 µF and fit either footprint, so check the bag: C25 is the tantalum (Digi-Key 478-5232-1-ND),
C26 the ceramic (1276-3047-1-ND).

### Choosing parts

- **C25** comes from a low-ESR tantalum series (AVX TPS or Kemet T495, about 0.5 Ω, 10 V or more), so it stays under
  the regulator's 2.2 Ω limit in the cold, where a general-purpose part may not. A second-source 1117 has its own ESR
  window: check it against C25.
- **C24 and C26** are rated 25 V: a 10 V ceramic keeps only about half its value at 5 V.
- **TI-only parts:** the '162245, '162244 and 'LVC165A. The Nexperia and onsemi equivalents of the first two are
  obsolete. Nexperia's 74LV595D has the same package and pinout as TI's 'LV595A. Check that its data sheet specifies
  Ioff, as TI's does, before using it.

## Buffer groups

All the 74LVTH parts run from 3.3 V with 5 V-tolerant I/O, sink 64 mA and source 32 mA on the bus side, and have
bus-hold, I_off and power-up 3-state (TI SCBS260Q, SCBS258N, SCBS142U, SCBS746B). The bus always connects to the
transceivers' **B side**.

| Group | Part | Lines | Direction and enable | Notes |
|---|---|---|---|---|
| **XA** | '162245 | half 1: ADR0/–ADR7/ (A0–A7); half 2: ADR8/–ADRF/ (A8–A15) | DIR = MASTER (low = bus to FPGA), OE = BUF_OE_N | |
| **XB** | '162245 | ADR10/–ADR13/ (A16–A19), BHEN/, LOCK/, INTA/, MRDC/, MWTC/, IORC/, IOWC/, 5 spare | DIR = MASTER, OE = BUF_OE_N (both halves) | everything a master drives on P1 except data: 11 of the 16 channels, chosen for the fewest crossing lines |
| **XD** | '162245 | half 1: DAT0/–DAT7/; half 2: DAT8/–DATF/ | DIR = DAT_DIR, OE = BUF_OE_N | the FPGA steers bytes, so an 8-bit odd byte is just the FPGA putting it on DAT0–7 (B9, R3.2), with no swap transceiver. Both halves always drive together: only one board drives data in a cycle, so driving the unused lane does no harm |
| **RX** | '162244 | in finger order: BCLK/, INIT/, BPRN/, BUSY/ · XACK/, INH1/, INH2/, CBRQ/ · CCLK/, 3 unused · 4 unused | OE = BUF_OE_N; the unused fourth nibble's OE tied off | BCLK/ and the three lines it samples go through the same chip (B10). Bus-hold holds the unused inputs |
| **Q** | '126 ×4 | U8: INIT/, BCLK/, BUSY/, XACK/ · U9: INH1/, INH2/, CCLK/, CBRQ/ · U6: INT0/–INT3/ · U7: INT4/–INT7/ | open-collector lines: input grounded, enable from the FPGA (the INT enables from SR), 1 = pull low. BCLK/, CCLK/: enable from the FPGA | all 16 gates used. XACK/ is released, never driven high (B2). BCLK/ and CCLK/ come from the FPGA's PLL, so there are no oscillators (R4.3) |
| **SR** | 'LV595A, 'LVC165A | the '595's eight outputs drive the INT enables; the '165 reads INT0/–INT7/ straight off P1, through 5.5 V-tolerant inputs that switch at the bus's 0.8/2.0 V when run at 3.3 V (TI SCLSA16) | '595 OE = BUF_OE_N, SRCLR tied off; '165 clock inhibit and serial input grounded | see below |
| **G** | 'LVC2G32 | BPRO/ = BPRN/ (straight from P1) OR REQ, driving P1 16 itself; the second gate drives BREQ/ from BREQ_N (other input grounded) | | works with the FPGA unpowered, blank or configuring and the buffers off (B14). 5 V-tolerant inputs, no bus-hold. Outputs ≥ 2.4 V and ≤ 0.4 V at 16 mA (B1 needs 3.2 mA on BPRO/, 10 mA on BREQ/). A neighbour's 5 V pull-up on a high output stays within TI's ratings (SCES201N). It has no power-up 3-state, unlike the LVTH parts, but INIT/ holds the bus then |

**SR** carries 16 INT signals on 4 FPGA pins: SR_DOUT, SR_DIN, and a shared SR_CLK and SR_STB. Each frame, 8 clocks
shift the next enables into the '595 and the inputs loaded last frame out of the '165. A low pulse on SR_STB then
reloads the '165, and its rising edge latches the '595. A frame takes under 1 µs at 10 MHz, and nothing in [796]
times the INT lines closer than that (R4.2). Bits as wired: '595 QA–QH are the INT0, 1, 2, 3, 5, 7, 6 and 4 enables,
the order their lanes reach the '126s; '165 D0–D7 (A–H) are INT7, 4, 2, 0, 1, 3, 5 and 6 (D7 shifts out first), each
finger pair on facing pins. Both chips have Ioff, so a module on USB with the bus off can't power the carrier through
them.

**BUF_OE_N** is one FPGA pin driving the nine OE pins of XA, XB, XD and RX's three used nibbles, and the '595's output
enable. It's pulled up, so they stay off until the FPGA is configured. Without it, the transceivers and RX would drive
the idle bus level into the module's pins as soon as the carrier's 3.3 V passed 1.5 V, powering the module backwards
through its clamp diodes (TI SCBS260Q p. 2; ECP5 DS p. 40).

### Why '162245 and '162244

The buffers sit at P1 and the module at the front edge, so the traces between them run about 90–165 mm, long enough
for the LVTH parts' 1–2 ns edges to ring ([J-K] §9.5). The outputs facing the FPGA need series damping, so don't
substitute the plain '16245 or '16244.

- **The '162245 has 22 Ω series resistors built into its A-port outputs**, and full 64 mA drive on the B port. The
  bus is on the B side, so the damped outputs face the FPGA. It has the same pinout as the '16245.
- **The '162244 has them on all its outputs**, which suits RX: all of them go to the FPGA.
- Lines the FPGA drives are tamed in its own I/O settings (slow slew, low drive).

**No series resistors on the bus side:** the spec's V_OL ≤ 0.5 V has to hold at the rated 16–32 mA (B1), and the LVTH
output alone uses all of that. The bus stubs stay short instead (Bus loading, below).

## P1 signals

"Drives" lists the roles that drive the line: 215 (R2), CSU (R3), CPU = CPIO or SPU (R4), 550 (R6), INH = an
inhibiting slave (R7.1). Every role receives every line it doesn't drive. Pins are P1 pins ([796] Table 4).

| Signal | P1 pins | Class [796 T3] | Drives | Group | FPGA pins | Req |
|---|---|---|---|---|---|---|
| ADR0/–ADR7/ (A0–A7) | 57, 58, 55, 56, 53, 54, 51, 52 | tri-state 16 mA | 215, CPU, 550 | XA.1 | 8 | B2, B6 |
| ADR8/–ADRF/ (A8–A15) | 49, 50, 47, 48, 45, 46, 43, 44 | tri-state 16 mA | 215, CPU, 550 | XA.2 | 8 | B2, B6 |
| ADR10/–ADR13/ (A16–A19) | 28, 30, 32, 34 | tri-state 16 mA | 215, CPU, 550 | XB.1 | 4 | B2, B6 |
| BHEN/ | 27 | tri-state 16 mA | 215, CPU, 550 | XB.1 | 1 | B9 |
| LOCK/ | 25 | tri-state 32 mA | CPU | XB.1 | 1 | R4.1 |
| INTA/ | 33 | tri-state 32 mA | CPU | XB.1 | 1 | R4.1 |
| MRDC/, MWTC/ | 19, 20 | tri-state 32 mA | 215, CPU, 550 | XB.2 | 2 | B6 |
| IORC/, IOWC/ | 21, 22 | tri-state 32 mA | CPU, 550 | XB.2 | 2 | R4.1 |
| DAT0/–DAT7/ | 73, 74, 71, 72, 69, 70, 67, 68 | tri-state 16 mA | 215, CSU, CPU, 550 | XD.1 | 8 | B6, B8, B9 |
| DAT8/–DATF/ | 65, 66, 63, 64, 61, 62, 59, 60 | tri-state 16 mA | 215, CSU, CPU, 550 | XD.2 | 8 | B6, B8, B9 |
| XACK/ | 23 | tri-state 32 mA, released | 215, CSU, CPU, 550 | RX + Q | 1 in + 1 enable | B8 |
| BUSY/ | 17 | OC 20 mA | 215, CPU, 550 | RX + Q | 1 + 1 | B10, B11 |
| CBRQ/ | 29 | OC 20 mA | 215, CPU, 550 | RX + Q | 1 + 1 | B10, B11, B13 |
| INIT/ | 14 | OC 32 mA | CPU; **every role while unconfigured** (B18) | RX + Q | 1 + 1 | B17, B18, R4.3 |
| INT0/–INT7/ | 41, 42, 39, 40, 37, 38, 35, 36 | OC 16 mA | 215 (one line), CPU, 550 | SR: Q drives, the '165 reads | 4, shared (SR) | R2.7, R4.2 |
| INH1/, INH2/ | 24, 26 | OC 16 mA | INH | in: RX; out: Q | 2 + 2 | R3.3, R7.1 |
| BCLK/ | 13 | totem 48 mA, 1 place | CPU, only if it's the clock source | RX + Q | 1 in + 1 out + 1 enable | B15, R4.3 |
| CCLK/ | 31 | totem 48 mA, 1 place | CPU, only if it's the clock source | RX + Q | 1 + 1 + 1 | R4.3 |
| BPRN/ | 15 | from the previous slot or the priority module | nobody (receive only) | RX to the FPGA; G direct; 4.7 kΩ to +5 V (B5) | 1 | B5, B10, B12 |
| BPRO/ | 16 | totem 3.2 mA | **every state** (B14) | G | REQ (1) | B12, B14 |
| BREQ/ | 18 | totem 10 mA | 215, CPU, 550 | G | 1 | B11 |
| GND, +5 V, ±12 V, reserved | 1–12, 75–86 | | | | 0 | E1 |
| ADR14/–ADR17/ (A20–A23) | **P2** 57, 58, 55, 56 | tri-state 16 mA | masters in 24-bit systems | buffer on the 24-bit adapter | 4, on the expansion connector | R7.2, P3 |

That's all 62 P1 signal lines, plus A20–A23 from P2. P1 9, 10, 77 and 78 (reserved, bussed) and ±12 V stay
unconnected (E1).

## FPGA pins

| Use | Pins |
|---|---|
| XA, XB, XD (A0–A19, BHEN/, LOCK/, INTA/, commands, data) | 43 |
| Transceiver control: MASTER, DAT_DIR, BUF_OE_N | 3 |
| RX outputs (the INT lines go through SR) | 9 |
| Q enables: XACK, BUSY, CBRQ, INIT, INH1, INH2 | 6 |
| SR: the INT lines both ways (SR_DOUT, SR_DIN, SR_CLK, SR_STB) | 4 |
| BREQ_N; REQ to the gate; BCLK_OUT, CCLK_OUT and their enables BCLK_EN, CCLK_EN | 6 |
| **Bus total** | **71** |
| Expansion connector (P4), including four for A20–A23 | 35 |
| **Total** | **106 of 106** |

The module has 106 I/O on SO-DIMM 41–156 (Muse Lab's README, checked pin by pin against the v1.3 schematic and
Lattice's pinout): 36 on the top banks (0, 1), 5 on the bottom (bank 8), and 65 on the left and right (2, 3, 6, 7).
The five bottom ones, SO-DIMM 147, 149, 151, 153 and 155, are the ECP5's D6, D7, D4, D5 and SN configuration pins.
They're wired only to the SO-DIMM (the flash is on other balls), and they're general I/O once configured (ECP5 DS
pp. 92–93). Every bank's VCCIO is 3.3 V. Pin by pin: [`../hardware/fpga-pins.csv`](../hardware/fpga-pins.csv).

## Control pins at power-up (B16, B18)

The carrier's 3.3 V may come up before the module's. Until the module's rail is up, pins on the ECP5's left and right
banks (2, 3, 6, 7) clamp to it, because their PCI clamp is always on. The top and bottom banks (0, 1, 8) are rated
for hot socketing (ECP5 DS p. 40). While the FPGA configures, every user pin is pulled low (≤ 150 µA, DS Table 3.7).
So:

- a pin whose safe state is **low** gets a 10 kΩ pull-down, on any bank;
- a pin whose safe state is **high** gets a **1 kΩ** pull-up, on a top or bottom bank. 1 kΩ beats the configuration
  pull-down and an unpowered top or bottom pin's leakage (≤ ±1 mA, DS Table 3.5), leaving at least 2.3 V.

| Pin | Pull | Bank | State with the module unpowered, blank or configuring |
|---|---|---|---|
| BUF_OE_N | **1 kΩ up** | top/bottom | XA, XB, XD and RX off: nothing driven on the bus or into the FPGA |
| MASTER, DAT_DIR | none | any | don't matter while BUF_OE_N is high; the FPGA sets them before it turns the buffers on |
| Q enables: XACK, BUSY, CBRQ, INH1, INH2 (5) | 10 kΩ down | any | released |
| INT0–7 enables, from the '595 (8) | 10 kΩ down | (carrier nets) | released: the '595's outputs are off while BUF_OE_N is high, and the FPGA shifts in zeros before it turns the buffers on |
| SR_DOUT, SR_CLK, SR_STB | none | any | don't matter while BUF_OE_N is high |
| SR_DIN (the '165's output, always on) | none | top/bottom, not a configuration pin | can't power the module through a clamp, and never meets D4–D7 pulling low |
| Q enable: INIT | **1 kΩ up** | SO-DIMM 155 (SN) | **INIT/ held low until the FPGA is ready** (B18). The pull-up also keeps the ECP5's slave SPI port deselected while it configures |
| REQ | 10 kΩ down | any | not requesting: BPRO/ follows BPRN/ (B14) |
| BREQ_N | **1 kΩ up** | top/bottom | BREQ/ inactive |
| BCLK_EN, CCLK_EN | 10 kΩ down | any | not driving BCLK/ or CCLK/ |

SO-DIMM 147–153 (D4–D7) are expansion pins. They're open drain while the FPGA configures and can pull low, so
adapters keep their drivers off until BUF_OE_N goes low (Connectors, below).

That's **16 × 10 kΩ and 3 × 1 kΩ**, plus BPRN/'s 4.7 kΩ to +5 V (B5): **20 resistors**.

## Bus loading (B3)

Every P1 line meets the card at one or two chip pins: a '162245 B pin (C_io about 10 pF); a '162244 input (C_i about
4 pF) plus a '126 output (C_o 6.5 pF) on the other open-collector lines and the clocks; a '126 output plus an
'LVC165A input (4.9 pF) on INT0–7; RX, G (5 pF) and the pull-up on BPRN/; G alone on BPRO/ and BREQ/. The trace
(0.2 mm on the 7628 stackup) adds about 0.87 pF/cm, and the edge finger about 1 pF. So C_I stays under 18 pF with the
stub, from the finger to the farthest pin, up to:

| Lines | Chips on them | Stub up to |
|---|---|---|
| INT0–7/ | a '126 (U6, U7) + the '165 (U13) | 63 mm |
| BCLK/, INIT/, BUSY/, XACK/, INH1/, INH2/, CBRQ/, CCLK/ | RX (U4) + a '126 (U8, U9) | 73 mm |
| address, data, commands, BHEN/, LOCK/, INTA/ | XA, XB, XD (U1–U3) | 78 mm |
| BPRN/ | RX + G (U10) + R20 | 91 mm |
| BPRO/, BREQ/ | G | 137 mm |

The '595 and the regulator are the only chips with no P1 line. `hardware/layout/stub_estimate.py` checks the board.

## Timing paths (V1, V2)

SN74 maxima at 3.3 V: '162244 1.2–4.0 ns; '162245 A to B 3.3 ns, B to A 4.0 ns, enable ≤ 5.3 ns, disable ≤ 5.6 ns;
'126 3.9 ns, enable 5.4 ns, disable 5.5 ns; 'LVC2G32 4.8 ns. The ECP5 −6's clock-to-out is 6.8 ns (DS Table 3.22),
taken as about 8 ns with the I/O adder. A combinational path through the FPGA, pin to pin, is about 15 ns: nextpnr
put `stub_mem`'s command-to-XACK_EN path at 9.7–10.8 ns inside the FPGA, plus about 4–5 ns of pad buffers.

| Path | Limit | Estimate | Note |
|---|---|---|---|
| BPRN/ to BPRO/ | 30 ns (B12) | G 4.8 ns | outside the FPGA |
| BCLK/ edge to BREQ/; to BPRO/ via REQ | 35, 40 ns (B11) | RX 4.0 + FPGA 8 + G 4.8 ≈ 17 ns, both | |
| BCLK/ edge to BUSY/, CBRQ/ asserted | 70, 60 ns (B11) | RX 4.0 + FPGA 8 + '126 enable 5.4 ≈ 17.5 ns | |
| command end to XACK/ released | 65 ns (B8) | XB 4.0 + FPGA 15 + '126 disable 5.5 ≈ 24.5 ns | combinational in the FPGA, not through a synchroniser |
| command end to read data released | 65 ns (B8) | XB 4.0 + FPGA 15 + XD DIR 5.6 ≈ 24.6 ns | TI gives no DIR timing; taken as OE disable |
| read data valid before XACK/ | ≥ 0 (tDXL) | DAT_DIR and data a clock ahead of the XACK/ enable (B8) | data needs about 5.3 ns through XD; the '126 can enable in 1.1 ns |
| address to INH1/, INH2/ asserted | 100 ns (tID, R7.1) | XA/XB 4.0 + FPGA 15 + '126 enable 5.4 ≈ 24.5 ns | |
| address change to INH released | 100 ns (tAIZ, R7.1) | XA/XB 4.0 + FPGA 15 + '126 disable 5.5 ≈ 24.5 ns | |
| INH to XACK/ dropped | 100 ns (tIAD, R3.3) | RX 4.0 + FPGA 15 + '126 disable 5.5 ≈ 24.5 ns | |
| INT0/–INT7/ sensed and driven | none in [796] | under 1 µs a frame through SR | interrupts are asynchronous; a CPU answers in microseconds |
| BPRN/, BUSY/, CBRQ/ sampled at BCLK/ | hold 0 ns (B10) | clock and data through the same RX, skew ≤ 0.5 ns | the ECP5 −6 needs 3.3 ns hold without an input delay and 0 with it (DS Table 3.22), so these three inputs use the zero-hold input delay (`gateware.md`, Arbitration sampler) |

## Floor plan

Positions are from the [796] Fig. 33 datum.

- **Buffers beside the fingers they serve:** P1 13–42 (arbitration, commands, XACK/, INH, LOCK/, BHEN/, A16–A19,
  INT) for RX, G, the '126s, the shift registers and XB; 43–58 (address) for XA; 59–74 (data) for XD.
- **Bus stubs up to about 78 mm.** On the 7628 stackup the 18 pF limit (B3) allows about that much on each line, so
  the buffers sit back from the fingers with room to route. Each line's limit depends on the chips on it (Bus
  loading).
- **The module** sits inboard of the front edge, its socket running front to back with pin 1 and the module's USB-C
  towards the front, and the socket's latch arms 0.5 mm inside the edge. The latch hooks the module's side notch,
  20 mm from its contact edge (JEDEC MO-224), and the USB-C receptacle sits just past it, so the receptacle's mouth is
  3.8 mm inside the board edge. A plug's overmould starts about 2 mm above the carrier and passes over the edge, where
  the carrier has nothing, and its top is about 9 mm up, inside the 10.2 mm limit (E4). There's no notch in the edge.
  The module's outline is drawn on F.Fab.
- **Nothing on the carrier under the module** (a keep-out area enforces it). The module's centreline is 3.4 mm
  above the carrier ([TE]), so its underside is about 2.9 mm up, with the microSD socket and the module's own small
  parts below it. The microSD is on the underside at the back end: with the card out of the cage, unlatch the module
  (it tilts up 25°) to change it.
- **The regulator and its capacitors** sit by P1's +5 V pins 81–84, right of XD. **The diode** is at the socket's
  front end, beside the 22 µF for the module's 5 V pins (Power).
- **The P2 socket strip** sits directly over the P2 fingers, each column over its pair of fingers (both on 2.54 mm).
  **The expansion socket strip** is 91.44 mm above it, its pin 1 straight above J3's pin 1 on the same grid. J3's near
  row to J5's far row is 93.98 mm, so a 100 mm adapter spans the two with 3.01 mm to spare at each edge, its parts
  between the strips. It can be 100 mm wide too, reaching left of J3. Nothing on the carrier sits under it (a keep-out
  area), though traces are fine. Its outline is drawn on F.Fab.
- **Card guides:** no parts within 6.35 mm of the two side edges ([J-K] §10.1.3); keep-out areas enforce it.

## Connectors

**P2 socket strip (2×30):** P2 1–60, wired 1:1 from the fingers. Nothing else on the card touches P2 (P1). It's a
socket strip, not a header, so the adapter sits low and P2's voltages aren't on bare pins.

**Expansion socket strip (2×25):** 35 FPGA pins (3.3 V logic), four of them for A20–A23; MASTER and BUF_OE_N; +5 V;
+3.3 V (up to 500 mA, E5); 11 GND. Pin 1 is +5 V, 2 +3.3 V, 3/5/7/9 A20–A23, 4 MASTER and 6 BUF_OE_N; GND is on 8,
11, 18, 21, 28, 31, 38, 41 and 48–50; EXP0–EXP30 are on the rest in pin order. 35 is as many as the FPGA can give (FPGA
pin assignment, below). EXP0, A22, A21 and A20 are the configuration pins D6, D7, D4 and D5, which can pull low while
the FPGA configures.

**Adapters** plug in with short-tail pins, and socket strip, board and top-side parts stay within 10.2 mm (E4).
**Adapters keep their drivers off until BUF_OE_N goes low**, as the card does: until then the FPGA's pins are
configuring. **Every adapter plugs into both strips**, so it's held at both edges with no standoffs. An adapter that
uses no P2 lines (a radio) still fits pins into J3, wired to nothing, to hold it. Up to 100 × 100 mm, JLCPCB's
cheapest size. The **24-bit adapter** carries an SN74LVTH245A beside P2: B side to P2 55–58, A side to the four FPGA
pins, DIR = MASTER, OE = BUF_OE_N, so A20–A23 stay short on the bus and silent until ready (P3, B16). A role that needs
other P2 lines or a radio gets them through its own adapter (P4, S5).

## Power

- **+5 V comes from P1 in two groups.** Pins 3–6 (+5V_A) feed the **diode** to the module's SO-DIMM 5 V pins (2–12
  even), and R20, BPRN/'s pull-up. Pins 81–84 (+5V_B) feed the regulator and J5's +5 V. The card's worst case of
  about 1.5 A is shared by the eight contacts. On the module those pins are the USB-C VBUS net, so the diode keeps the
  bus from feeding a USB host and a host from feeding the bus (E2). The module sees about 4.0–4.4 V from the bus,
  which its SY8008 regulators accept. With a cable attached it runs from USB. GND comes from P1 1, 2, 11, 12, 75, 76,
  85 and 86 to the ground plane. Nothing else comes from P1's power pins (E1).
- **+5V_MOD stays in the socket corner.** The diode sits at the socket, so +5V_MOD is just the 22 mm of 1.0 mm trace
  from its cathode to C26 and the socket's pins 2–12. Keep anything else off +5V_MOD: a part on it would run from a USB
  host while the cage is off, and get about 4.2 V with it on. New 5 V loads go on +5V_A or +5V_B.
- **3.3 V comes from the regulator**, fed from +5V_B: the 11 logic chips (tens of mA) and up to 500 mA for adapters
  (E5). It drops at most 1.2 V at 800 mA (NCP1117 p. 3), so it needs about 4.5 V in at full load. The worst case is
  about 1.1 W, so its tab (3.3 V) has nine vias into the 3.3 V plane, which spreads the heat. The current the drivers
  sink comes from the bus's pull-ups, not this rail.
- **Decoupling and bulk (E8):** 100 nF at each logic chip's VCC pin (4 for each 16-bit chip and 1 on each of the
  other seven: 23); 10 µF ceramic at the regulator's input (C24), as its data sheet recommends (p. 9); **22 µF
  tantalum** at its output (C25); 22 µF ceramic at the SO-DIMM 5 V pins (C26), beside the module's own decoupling.
  Nothing on +5V_A: the diode only conducts towards the module.
  - The output capacitor keeps the regulator stable: at least 4.7 µF with an ESR between 33 mΩ and 2.2 Ω (p. 9). A
    ceramic alone, at about 10 mΩ, needs about 20 µF or more (Fig. 12), more than a 22 µF part keeps at 3.3 V, hence
    the tantalum. More ceramic on the rail, an adapter's own included, only adds capacitance and stays stable.
  - A 0.5 A load step moves the output about ±60 mV with 10 µF (Fig. 16). 22 µF does better, and the LVTH parts run
    down to 2.7 V. Bus edges are the 100 nF caps' job: 16 data lines charging the backplane take about 13 nC, roughly
    30 mV from one chip's four caps.

## PCB

Made at JLCPCB, inside their limits
([capabilities](https://jlcpcb.com/capabilities/pcb-capabilities),
[gold fingers](https://jlcpcb.com/help/article/jlcpcb-gold-fingers), [stackups](https://jlcpcb.com/impedance)).

- **Outline and fingers** per [796] Fig. 33: 304.8 × 171.45 mm, 6.35 mm chamfers at the top corners, 1.0 mm at the
  tab corners, 1.5 mm radii at the shoulders, 2.77 mm ejector holes. P1's 86 fingers are on 3.96 mm (0.156 in)
  centres, P2's 60 on 2.54 mm (E3).
- **Gold fingers: JLCPCB's ENIG gold** (their fingers are gold only with the ENIG finish, and they offer no hard
  gold), with a **30° bevel**. Thin gold wears through after many insertions, and this card goes in and out a handful
  of times. The fingers stop 1.0 mm short of the edge, because the bevel must be free of copper. Their tops stay
  7.62 mm (0.300 in) from the edge, the spec's "typical" contact length, so the connector touches well above the
  trimmed end. The solder mask is open over each whole tab.
- **Four layers, JLC04161H-7628, 1.6 mm:** signals, ground, 3.3 V, signals. 0.21 mm of 7628 prepreg (εr 4.4)
  separates each outer layer from its plane, around a 1.065 mm core. The thick prepreg keeps a 0.2 mm trace to about
  0.87 pF/cm, so bus stubs can run about 78 mm inside B3's 18 pF. Crosstalk is roughly 0.2 V between neighbouring bus
  traces at the spacings below, inside the 0.4 V noise margin, and it matters only on the clocks and command strobes,
  which keep their spacing. Impedance (about 70 Ω for 0.2 mm) doesn't matter at these lengths.
  - F.Cu, where every chip is, runs over the solid ground plane (In1) ([J-K] §9.5). B.Cu runs over the 3.3 V plane
    (In2), which the decoupling caps tie to ground all over the board. With ground on both, the two signal layers
    would have had to carry the 3.3 V traces as well as the 48-pin chips' fan-out, and there wasn't room.
  - The planes are 1.07 mm apart, too far to add decoupling of their own. In2 isn't a third signal layer: it's
    0.21 mm from B.Cu and 1.07 mm from ground, so its traces would couple to B.Cu's. A short jumper on In2 is fine
    where no B.Cu trace crosses the slot it cuts.
  - **No inner copper under the fingers** (keep-out areas in the edge footprints), to keep their capacitance down
    (B3). 1 oz outer, 0.5 oz inner. The stack is 1.59 mm nominal. JLCPCB holds ±10 %, wider on paper than [796]'s
    "typical" 1.57 ± 0.13 mm.
- **Route classes** (`../hardware/Multibus-FPGA.kicad_pro`):

  | Class | Nets | Track | Trace to trace | To vias, pads, planes | Via (drill/pad) |
  |---|---|---|---|---|---|
  | Default | module to buffers, expansion | 0.15 mm | 0.15 mm | 0.15 mm | 0.3/0.5 mm |
  | Bus | every net on a P1 or P2 finger | 0.2 mm | 0.3 mm | 0.15 mm | 0.3/0.5 mm |
  | Clock | BCLK/, CCLK/, BCLK_IN/OUT, CCLK_IN/OUT | 0.2 mm | 0.5 mm | 0.15 mm | 0.3/0.5 mm |
  | Power | +5V, +5V_MOD | 1.0 mm | 0.15 mm | 0.15 mm | 0.3/0.5 mm |
  | 3V3 | +3V3 (the In2 plane) | 0.4 mm stubs to vias | 0.15 mm | 0.15 mm | 0.3/0.5 mm |
  | GND | GND (the In1 plane), stitching | 0.4 mm stubs to vias | 0.15 mm | 0.15 mm | 0.3/0.5 mm |

  The wider trace-to-trace spacings guard against crosstalk between parallel traces, so they apply only between
  traces (rules in `../hardware/Multibus-FPGA.kicad_dru`). Vias, pads and the planes need only the base spacing. At
  the pins the clock spacing also falls back to 0.15 mm, or a clock trace couldn't reach a 0.635 mm-pitch pin once its
  neighbours are routed. That applies only to track pieces wholly inside the F.Cu rule areas named "pins" (each chip's
  courtyard plus 0.6 mm, and J4's two pad rows out to the end of their stubs), so clock traces keep 0.5 mm everywhere
  else. The planes stay 0.2 mm clear of other nets' copper: a 0.9 mm hole around a 0.5 mm via.
- **The clocks may change layers.** On B.Cu their return current runs in the 3.3 V plane and crosses to ground at the
  nearest decoupling cap, which is within 10 mm of every clock via. The nets that change layers are the bus-side BCLK/
  and CCLK/, with backplane edges into a stub of about 20 pF, so the detour costs millivolts. Keeping them on one layer
  would have roughly doubled CCLK/'s stub.
- **Power pins:** every chip's GND pins have their own vias to In1. Every +3V3 pin, including the tie-highs, and every
  cap's +3V3 pad has its own via to In2, with a stub of a millimetre or less, which leaves the space under each chip
  free for signals. The regulator's tab has nine vias into In2, and C25 also joins the tab with a 1.0 mm trace. J5's
  pin 2 joins In2 through its plated hole. The chips draw at most about 130 mA (TI's maximum figures, all at once) and
  J5 up to 500 mA, which the 0.5 oz plane carries with a few millivolts of drop. The caps supply the fast current.
- **Board rules:** JLCPCB's limits, inside their no-extra-cost tier: vias ≥ 0.3 mm drill with ≥ 0.45 mm pad, track
  and spacing ≥ 0.1 mm, copper ≥ 0.3 mm from the edge, holes ≥ 0.25 mm apart, text ≥ 1.0 mm.
- **Order settings:** 4 layers, 1.6 mm, JLC04161H-7628, ENIG, gold fingers with a 30° bevel.
- **Footprints for hand soldering:** the 0805 and 1206 parts, the tantalum, D1 and U10 use KiCad's hand-solder
  versions, whose pads reach further past the part for the iron. The SOICs and the TO-252 are easy as they are. The
  four SSOP-48s (0.635 mm pitch) and the SO-DIMM socket (0.6 mm) have no such version and are drag-soldered.
- **Heights** (E4): the socket's latches reach 5.2 mm (6.2 mm at most), the module's top is about 3.9 mm up and its
  USB-C receptacle about 7 mm.
- **Grids** (KiCad's PCB editor): placement 0.635 mm (0.025 in), routing 0.1 mm, with magnetic pads so a trace starts
  at a pad's centre. The grid origin is the Fig. 33 datum. The parts sit where the stub search put them, off any
  coarse grid, and the fingers, J3 and J5 were placed by script from the spec's numbers.

## FPGA pin assignment

The assignment is in [`../hardware/fpga-pins.csv`](../hardware/fpga-pins.csv), checked against the rules below by the
scripts that wrote it (`../hardware/layout/`). It becomes the FPGA's constraint file (`gateware/pins.py`).

[`../hardware/fpga-check/check.sh`](../hardware/fpga-check/check.sh) runs the open-source ECP5 tools (yosys,
nextpnr-ecp5, ecppack) on the CSV. Run it again after any pin swap. Every ball, pad name and bank matches the tools'
own package data. A throwaway design using all 106 pins the way the card does places, routes and builds a bitstream
with no warnings, configuration pins included. BCLK/ and CCLK/ reach the clock network on their dedicated routes.
nextpnr doesn't warn when a clock is off its pin, so the script checks that itself. The ECP5 has no other pin pairings
for plain 3.3 V signals: pairs matter only for differential and DDR I/O, which the card doesn't use.

Rules:

- **BCLK/ and CCLK/ from RX go on dedicated clock inputs:** SO-DIMM 51 (PCLKT0_0) and 103 (PCLKT7_1), for the
  shortest, most predictable clock path into the arbitration sampler (B10).
- **Pins pulled up, and inputs a carrier part always drives, go on top- or bottom-bank pins** (hot-socket rated):
  BUF_OE_N, BREQ_N, the INIT enable (SO-DIMM 155, SN), and the '165's output, which also stays off the configuration
  pins D4–D7.
- **All 35 expansion pins go on top- and bottom-bank pins**, so an adapter powered from the carrier's 3.3 V can't
  power the module backwards through them. They're every top and bottom pin not needed above, D4–D7 (SO-DIMM
  147–153) included, hence the adapter rule (Connectors).
- **The bus pins fill all 65 left/right-bank pins.** The socket's left row escapes left and its right row right, so
  everything bound for U4, U2, the '126s, the gate and the pull-downs is on the left row, and everything bound for
  U1, U3 and J5 on the right. Along each row the pins follow their parts' order across the board, so the fan-outs
  don't cross. The module's banks force two crossings:
  - The right row has D0–D15 and A0–A3 at its top end, above its expansion block, so they cross the J5 lines. J5 is
    routed on B.Cu there.
  - Only 21 of the expansion pins fit on the right row. The other 14 (SO-DIMM 41–71 at the left row's top end, and
    D4–D7) cross to the right under the socket on B.Cu.
- **The expansion pins run in board order.** Every J5 line leaves the socket eastwards on B.Cu at its own pin's
  height and comes down to J5 from the north-west. The lowest pin on the board (SO-DIMM 153) goes to J5's west end and
  the highest (41) to its east end, both rows taken together, so no two J5 lines cross. Each needs only its via at the
  socket and reaches J5's plated hole on B.Cu. In a J5 column with two expansion pins, the even pin (the row further
  from the module) takes the lower line, which passes through the gap west of the odd pin's pad.
- **The shift-register pins run straight.** SR_DIN and BUF_OE_N are on the right row's lowest top-bank pins, nearest
  U13, and go straight down between the rows. SR_DOUT, SR_STB and SR_CLK are on the left row (141, 139, 137) but leave
  it eastwards into the same gap, which reverses their order, so all three run straight onto U12's pins 14, 12 and 11.
  BUF_OE_N drops to B.Cu above U12, passes under them and comes up beside pin 13. Its branch to U2 runs down west of
  the pull-downs.

71 bus pins and 35 expansion pins make **106**, every usable pin. The 41 top and bottom pins carry the 35 expansion
pins and 6 bus pins: the four pulled-up or always-driven pins above, BCLK/'s clock input, and REQ, beside BREQ_N at
the bottom of the left row's top-bank pins. The bus fills the 65 left/right pins exactly, so **35 is the most the
expansion connector can have**. All banks are 3.3 V.
