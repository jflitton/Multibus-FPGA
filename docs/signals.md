# Multibus-FPGA: signal table

**Status: hardware Rev A.** Every P1 line plus P2's
A20–A23, what the card does with it, and the buffer group it goes through. The buffer list, FPGA pin count and chip
count at the end come straight from these rows. Requirement IDs (B2, R2, …) are in
[`requirements.md`](requirements.md); pin numbers and driver classes are from [796] Table 3 and Table 4 (see
[`multibus.md`](multibus.md)).

## Result

| | |
|---|---|
| **Logic chips** | **11**: 3× SN74LVTH162245, 1× SN74LVTH162244, 4× SN74LVTH126, 1× SN74LVC2G32 (the '1622xx versions damp the outputs facing the FPGA: [`carrier.md`](carrier.md)); 1× SN74LV595A and 1× SN74LVC165A carry the INT lines to and from the FPGA on 4 pins |
| **Other active parts** | the iCESugar-Pro module; a 1 A 3.3 V regulator for the buffers and adapters (E5); a diode feeding the module (E2) |
| **FPGA pins** | **71** for the bus (all of P1), **35** left of 106, all on the expansion connector (P4), four of them for A20–A23 through the 24-bit adapter (P3) |
| **Passives** | 20 resistors (control-pin pulls and the BPRN/ pull-up: below), decoupling |

Everything else the old design had is gone: address latches, read and write ports, port decoders, the swap
transceiver, the lane decoder, comparators, arbitration flip-flops, glue gates and the SRAM. The FPGA holds the
address itself, steers bytes itself, decodes everything, samples arbitration on BCLK/, and keeps the CSU's 512 KB in
the module's SDRAM.

## Buffer groups

All 74LVTH: 3.3 V supply, 5 V-tolerant I/O, 64 mA sink / 32 mA source on the bus side, bus-hold, I_off and power-up
3-state (TI SCBS260Q, SCBS258N, SCBS142U, SCBS746B). The bus always connects to the **B side** of the transceivers.

| Group | Part | Lines | Direction / enable | Notes |
|---|---|---|---|---|
| **XA** | '162245 | half 1: ADR0/–ADR7/ (A0–A7). half 2: ADR8/–ADRF/ (A8–A15) | DIR = MASTER (low = bus → FPGA), OE = BUF_OE_N | |
| **XB** | '162245 | ADR10/–ADR13/ (A16–A19), BHEN/, LOCK/, INTA/, MRDC/, MWTC/, IORC/, IOWC/, 5 spare | DIR = MASTER, OE = BUF_OE_N (both halves) | everything a master drives on P1, apart from data. 11 of the 16 channels, chosen for the fewest crossing lines (`carrier.md`) |
| **XD** | '162245 | half 1: DAT0/–DAT7/. half 2: DAT8/–DATF/ | DIR = DAT_DIR, OE = BUF_OE_N | the FPGA steers bytes, so an 8-bit odd byte is just the FPGA putting it on DAT0–7 (B9, R3.2): no swap transceiver. Both halves always drive together: only one board drives data in a cycle, so driving the unused lane is harmless |
| **RX** | '162244 | in finger order: BCLK/, INIT/, BPRN/, BUSY/ · XACK/, INH1/, INH2/, CBRQ/ · CCLK/, 3 unused · 4 unused | OE = BUF_OE_N; the unused fourth nibble's OE tied high (off) | BCLK/ and the three lines it samples go through the same chip (B10). Unused inputs are held by bus-hold |
| **Q** | '126 ×4 | U8: INIT/, BCLK/, BUSY/, XACK/ · U9: INH1/, INH2/, CCLK/, CBRQ/ · U6: INT0/–INT3/ · U7: INT4/–INT7/. All 16 gates used | open-collector lines: input grounded, enable from the FPGA (the INT enables from SR), 1 = pull low. BCLK/, CCLK/: enable from the FPGA | XACK/ released, never driven high (B2). BCLK/ and CCLK/ are generated in the FPGA's PLL, so no oscillators (R4.3) |
| **SR** | 'LV595A, 'LVC165A | the '595's eight outputs drive the INT enables; the '165 reads INT0/–INT7/ straight off P1: 5.5 V-tolerant inputs that switch at the bus's 0.8/2.0 V at 3.3 V (TI SCLSA16) | '595 OE = BUF_OE_N, SRCLR tied off; '165 clock inhibit and serial input grounded | 4 FPGA pins for 16 INT signals: SR_DOUT, SR_DIN, and a shared SR_CLK and SR_STB. Each frame, 8 clocks shift the next enables into the '595 and the inputs loaded last frame out of the '165; a low pulse on SR_STB then reloads the '165, and its rising edge latches the '595. Under 1 µs a frame at 10 MHz; nothing in [796] times the INT lines closer (R4.2). Bits as wired: '595 QA–QH = INT0, 1, 2, 3, 5, 7, 6, 4 enables, the order their lanes reach the '126s [2026-11-18; was INT0–INT7]; '165 D0–D7 (A–H) = INT7, 4, 2, 0, 1, 3, 5, 6 (D7 shifts out first), each finger pair on facing pins. Ioff on both: a module on USB with the bus off can't power the carrier through them |
| **G** | 'LVC2G32 | BPRO/ = BPRN/ (straight from P1) OR REQ, driving P1 16 itself; the second gate drives BREQ/ from BREQ_N (other input grounded) | | works with the FPGA unpowered, blank or configuring and the buffers off (B14). 5 V-tolerant inputs, no bus-hold. Outputs: ≥ 2.4 V at 16 mA, ≤ 0.4 V at 16 mA (B1: BPRO/ 3.2 mA, BREQ/ 10 mA); a neighbour's 5 V pull-up on a high output stays within TI's ratings (SCES201N). No power-up 3-state, unlike LVTH: harmless, since INIT/ holds the bus then |

**BUF_OE_N** is one FPGA pin driving the nine OE pins of XA, XB, XD and RX's three used nibbles, and the '595's output
enable, pulled up so they stay off until the FPGA is configured. Without it, the transceivers and RX would drive the
idle bus level into the module's pins as soon as the carrier's 3.3 V rose past 1.5 V, powering the module backwards
through its clamp diodes (TI SCBS260Q p. 2; ECP5 DS p. 40).

## P1 signals

"Drives" lists the roles that drive the line: 215 (R2), CSU (R3), CPU = CPIO/SPU (R4), 550 (R6), INH = an inhibiting
slave (R7.1). Every role receives every line it doesn't drive. Pins are P1 pins [796] Table 4.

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
| BPRN/ | 15 | from the previous slot or the priority module | — (receive only) | RX (to the FPGA); G, direct; 4.7 kΩ to +5 V (B5) | 1 | B5, B10, B12 |
| BPRO/ | 16 | totem 3.2 mA | **every state** (B14) | G | REQ (1) | B12, B14 |
| BREQ/ | 18 | totem 10 mA | 215, CPU, 550 | G | 1 | B11 |
| GND, +5 V, ±12 V, reserved | 1–12, 75–86 | | | | 0 | E1 |
| ADR14/–ADR17/ (A20–A23) | **P2** 57, 58, 55, 56 | tri-state 16 mA | masters in 24-bit systems | buffer on the 24-bit adapter | 4, on the expansion connector | R7.2, P3 |

That's all 62 P1 signal lines, plus A20–A23 from P2. P1 9, 10, 77, 78 (reserved, bussed) and ±12 V stay unconnected
on P1 (E1).

## FPGA pins

| Use | Pins |
|---|---|
| XA, XB, XD data (A0–A19, BHEN, LOCK, INTA, commands, data) | 43 |
| Transceiver control: MASTER, DAT_DIR, BUF_OE_N | 3 |
| RX outputs (the INT lines go to SR) | 9 |
| Q enables: XACK, BUSY, CBRQ, INIT, INH1, INH2 | 6 |
| SR: the INT lines both ways (SR_DOUT, SR_DIN, SR_CLK, SR_STB) | 4 |
| BREQ_N; REQ to the gate; BCLK_OUT, CCLK_OUT and their enables BCLK_EN, CCLK_EN | 6 |
| **Bus total** | **71** |
| Expansion connector (P4), including four for A20–A23 | 35 |
| **Total** | **106 of 106** |

106 I/O on SO-DIMM 41–156 (Muse Lab's README, checked pin by pin against the v1.3 schematic and Lattice's pinout
CSV): 36 on the top banks (0, 1), 5 on the bottom (bank 8), 65 on the left and right (2, 3, 6, 7). The five bottom ones,
SO-DIMM 147, 149, 151, 153 and 155, are the ECP5's D6, D7, D4, D5 and SN configuration pins, wired only to the
SO-DIMM (the flash is on other balls), and general I/O once configured (ECP5 DS pp. 92–93). Every bank's VCCIO is
3.3 V on the schematic. BCLK/ and CCLK/ from RX land on the FPGA's dedicated
clock inputs (`carrier.md`). Pin by pin: [`../hardware/fpga-pins.csv`](../hardware/fpga-pins.csv).

## Control pins at power-up (B16, B18)

The carrier's 3.3 V may come up before the module's. Until the module's rail is up, pins on the ECP5's left and right
banks (2, 3, 6, 7) clamp to it, because their PCI clamp is always on; the top and bottom banks (0, 1, 8) are
hot-socket rated (ECP5 DS p. 40). While the FPGA configures, every user pin is pulled low (≤ 150 µA, DS Table 3.7). So:
- a pin whose safe state is **low** gets a 10 kΩ pull-down, on any bank;
- a pin whose safe state is **high** gets a **1 kΩ** pull-up, on a top or bottom bank. 1 kΩ beats the configuration
  pull-down and an unpowered top or bottom pin's leakage (≤ ±1 mA, DS Table 3.5, leaving ≥ 2.3 V).

| Pin | Pull | Bank | State with the module unpowered, blank or configuring |
|---|---|---|---|
| BUF_OE_N | **1 kΩ up** | top/bottom | XA, XB, XD, RX off: nothing driven on the bus or into the FPGA |
| MASTER, DAT_DIR | none | any | don't matter while BUF_OE_N is high; the FPGA sets them before it enables the buffers |
| Q enables: XACK, BUSY, CBRQ, INH1, INH2 (5) | 10 kΩ down | any | released |
| INT0–7 enables, from the '595 (8) | 10 kΩ down | (carrier nets) | released: the '595's outputs are off while BUF_OE_N is high, and the FPGA shifts in zeros before it enables the buffers |
| SR_DOUT, SR_CLK, SR_STB | none | any | don't matter while BUF_OE_N is high |
| SR_DIN (the '165's output, always on) | — | top/bottom, not a configuration pin | can't power the module through a clamp, and never meets D4–D7 pulling low |
| Q enable: INIT | **1 kΩ up** | SO-DIMM 155 (SN) | **INIT/ held low until the FPGA is ready** (B18). The pull-up also keeps the ECP5's slave SPI port deselected during configuration |
| REQ | 10 kΩ down | any | not requesting: BPRO/ follows BPRN/ (B14) |
| BREQ_N | **1 kΩ up** | top/bottom | BREQ/ inactive |
| BCLK_EN, CCLK_EN | 10 kΩ down | any | not driving BCLK/ or CCLK/ |

SO-DIMM 147–153 (D4–D7) are expansion pins. They're open drain during configuration and can pull low, so adapters
keep their drivers off until BUF_OE_N goes low (`carrier.md`, Connectors).

**16 × 10 kΩ, 3 × 1 kΩ**, plus BPRN/'s 4.7 kΩ to +5 V (B5): **20 resistors**.

## Bus loading (B3)

Every P1 line meets the card at one or two chip pins: a '162245 B pin (C_io ≈ 10 pF typical); a '162244 input
(C_i ≈ 4 pF) plus a '126 output (C_o 6.5 pF) on the other open-collector lines and the clocks; a '126 output plus an
'LVC165A input (4.9 pF) on INT0–7; RX, G (5 pF) and the pull-up on BPRN/; G alone on BPRO/ and BREQ/. The trace
(0.2 mm on the 7628 stackup) and the edge finger add about 2.2 pF/in and 1 pF. So C_I stays under 18 pF with the
stub, finger to farthest pin, up to:

| Lines | Chips on them | Stub up to |
|---|---|---|
| INT0–7/ | a '126 (U6, U7) + the '165 (U13) | 2.5 in |
| BCLK/, INIT/, BUSY/, XACK/, INH1/, INH2/, CBRQ/, CCLK/ | RX (U4) + a '126 (U8, U9) | 2.9 in |
| address, data, commands, BHEN/, LOCK/, INTA/ | XA, XB, XD (U1–U3) | 3.1 in |
| BPRN/ | RX + G (U10) + R20 | 3.6 in |
| BPRO/, BREQ/ | G | 5.4 in |

The '595 and the regulator are the only chips with no P1 line. `hardware/layout/stub_estimate.py` checks the board.

## Timing paths (V1/V2)

SN74 maxima at 3.3 V: '162244 1.2–4.0 ns; '162245 A→B 3.3, B→A 4.0, enable ≤ 5.3, disable ≤ 5.6 ns; '126 3.9,
enable 5.4, disable 5.5 ns; 'LVC2G32 4.8 ns; ECP5 −6 clock-to-out 6.8 ns (DS Table 3.22), taken as ≈ 8 ns with the
I/O adder. FPGA pin-to-pin ≈ 15 ns [estimate]: Lattice gives 4.5–6.1 ns typical for decoders and muxes at the −8
grade with fast 2.5 V I/O (DS Table 3.19); the −6 grade and slow 3.3 V outputs are slower. First nextpnr figure
(−6, `hardware/fpga-check`, one gate level): 6.91 ns from a command input to DAT_DIR or XACK_EN, without the pad
buffers, which tCO's 6.8 ns suggests add about 4–5 ns; the real logic is checked under V2.

| Path | Limit | Estimate | Note |
|---|---|---|---|
| BPRN/ → BPRO/ | 30 ns (B12) | G 4.8 ns | outside the FPGA |
| BCLK/ edge → BREQ/; → BPRO/ via REQ | 35, 40 ns (B11) | RX 4.0 + FPGA ≈ 8 + G 4.8 ≈ 17 ns, both | |
| BCLK/ edge → BUSY/, CBRQ/ asserted | 70, 60 ns (B11) | RX 4.0 + FPGA ≈ 8 + '126 enable 5.4 ≈ 17.5 ns | |
| command end → XACK/ released | 65 ns (B8) | XB 4.0 + FPGA ≈ 15 + '126 disable 5.5 ≈ 24.5 ns | combinational in the FPGA, not through a synchroniser |
| command end → read data released | 65 ns (B8) | XB 4.0 + FPGA ≈ 15 + XD DIR ≈ 5.6 ≈ 24.6 ns | TI gives no DIR timing; taken as OE disable |
| read data valid before XACK/ | ≥ 0 (tDXL) | DAT_DIR and data one FPGA clock ahead of the XACK/ enable (B8) | data needs ≈ 5.3 ns through XD (DIR taken as OE enable); the '126 can enable in 1.1 ns |
| address → INH1/, INH2/ asserted | 100 ns (tID, R7.1) | XA/XB 4.0 + FPGA ≈ 15 + '126 enable 5.4 ≈ 24.5 ns | |
| address change → INH released | 100 ns (tAIZ, R7.1) | XA/XB 4.0 + FPGA ≈ 15 + '126 disable 5.5 ≈ 24.5 ns | |
| INH → XACK/ disabled | 100 ns (tIAD, R3.3) | RX 4.0 + FPGA ≈ 15 + '126 disable 5.5 ≈ 24.5 ns | |
| INT0/–INT7/ sensed and driven | none in [796] | under 1 µs a frame through SR | interrupts are asynchronous; a CPU answers in µs |
| BPRN/, BUSY/, CBRQ/ sampled at BCLK/ | hold 0 ns (B10) | clock and data through the same RX, skew ≤ 0.5 ns (tsk) | the ECP5 −6 needs 3.3 ns hold without input delay and 0 with it (DS Table 3.22): **use the input delay on these three inputs** and confirm in nextpnr |
