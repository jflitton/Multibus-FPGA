# Multibus I: what the specs say

The bus as the specs define it, apart from any card design: pins, drivers and terminations, P2's conventions, and
timing. The card's own use of each line is in [`carrier.md`](carrier.md), and its requirements in
[`requirements.md`](requirements.md).

## Sources

| Tag | Document | Tables used |
|---|---|---|
| **[796]** | *Multibus–IEEE 796 System Bus Specification*, ch. I of Intel's Multibus Handbook 210883-001 (Aug 1983). Intel's printing of IEEE 796-1983, the final form of the bus | Table 1 power; Table 2 timing (PDF pp. 39–45, Figs. 18–24); Table 3 drivers, receivers, terminations; Table 4 P1; Table 5 P2; §4 mechanical |
| **[-04]** | Intel Multibus Specification 9800683-04 (Jun 1982), the last pre-IEEE revision. Archived as "9800683D" | Table 3-3 timing (PDF pp. 28–33); Table 3-4 drivers, receivers, terminations; Table 4-1 P1; Table 4-2 P2; §3.1.1 levels |
| **[spec]** | both agree | |
| **[HRM]** | iSBC 215 Hardware Reference Manual 121593-002: the real 215's own timing (Fig. 2-2) | |

Where to find both: [`references.md`](references.md). **P1 is identical in the two.** They differ on P2
and on a few driver and termination figures, which are flagged where they occur.

## Naming

- **Signal names are Intel's.** A trailing `/` means active low; [796] prints `*` instead. Every bus signal is
  active low except ACLO, ALE and PLC on P2. So a logical 1 is a low voltage.
- **Through non-inverting buffers, the logic sees complements.** An address or data word arrives inverted, and must
  be driven inverted. A memory wired straight to the bus doesn't care: it stores the complement and hands it back.
- **Address lines are numbered in hex.** In these docs, **A*n*** (decimal) means address bit *n*, and `ADRx/` is
  the bus line:

  | Bus lines | Address bits | Where |
  |---|---|---|
  | ADR0/–ADR9/, ADRA/–ADRF/ | A0–A15 | P1 |
  | ADR10/–ADR13/ | A16–A19 | P1 28, 30, 32, 34 |
  | ADR14/–ADR17/ | A20–A23 | P2 57, 58, 55, 56 |

  The iLBX spec renames these in decimal (ADR14/ becomes ADR20*), so check which convention a document uses.
- **Data:** DAT0/–DATF/ = D0–D15. The even byte travels on DAT0–7 and the odd byte on DAT8–F, except that an
  8-bit transfer of an odd byte uses DAT0–7 (byte swapping, [spec] §2.2.2.4).

## P1 by pin

Odd pins are on the component side and even pins on the circuit side [spec]. **Pins 9 and 10 may be live:** older
Intel backplanes put −5 V there, and the iSBC 215 can take its −5 V from them (HRM Table 2-1; jumper W21).

| Pin | Signal | Pin | Signal |
|---|---|---|---|
| 1 | GND | 2 | GND |
| 3 | +5 V | 4 | +5 V |
| 5 | +5 V | 6 | +5 V |
| 7 | +12 V | 8 | +12 V |
| 9 | reserved, bussed | 10 | reserved, bussed |
| 11 | GND | 12 | GND |
| 13 | BCLK/ | 14 | INIT/ |
| 15 | BPRN/ | 16 | BPRO/ |
| 17 | BUSY/ | 18 | BREQ/ |
| 19 | MRDC/ | 20 | MWTC/ |
| 21 | IORC/ | 22 | IOWC/ |
| 23 | XACK/ | 24 | INH1/ |
| 25 | LOCK/ | 26 | INH2/ |
| 27 | BHEN/ | 28 | ADR10/ (A16) |
| 29 | CBRQ/ | 30 | ADR11/ (A17) |
| 31 | CCLK/ | 32 | ADR12/ (A18) |
| 33 | INTA/ | 34 | ADR13/ (A19) |
| 35 | INT6/ | 36 | INT7/ |
| 37 | INT4/ | 38 | INT5/ |
| 39 | INT2/ | 40 | INT3/ |
| 41 | INT0/ | 42 | INT1/ |
| 43 | ADRE/ (A14) | 44 | ADRF/ (A15) |
| 45 | ADRC/ (A12) | 46 | ADRD/ (A13) |
| 47 | ADRA/ (A10) | 48 | ADRB/ (A11) |
| 49 | ADR8/ | 50 | ADR9/ |
| 51 | ADR6/ | 52 | ADR7/ |
| 53 | ADR4/ | 54 | ADR5/ |
| 55 | ADR2/ | 56 | ADR3/ |
| 57 | ADR0/ | 58 | ADR1/ |
| 59 | DATE/ (D14) | 60 | DATF/ (D15) |
| 61 | DATC/ (D12) | 62 | DATD/ (D13) |
| 63 | DATA/ (D10) | 64 | DATB/ (D11) |
| 65 | DAT8/ | 66 | DAT9/ |
| 67 | DAT6/ | 68 | DAT7/ |
| 69 | DAT4/ | 70 | DAT5/ |
| 71 | DAT2/ | 72 | DAT3/ |
| 73 | DAT0/ | 74 | DAT1/ |
| 75 | GND | 76 | GND |
| 77 | reserved, bussed | 78 | reserved, bussed |
| 79 | −12 V | 80 | −12 V |
| 81 | +5 V | 82 | +5 V |
| 83 | +5 V | 84 | +5 V |
| 85 | GND | 86 | GND |

## P1 by function

**Termination** is what the spec puts "1 place". [796] says that place is typically the backplane, and [-04] says
the backplane.

| Signal | Pins | Driven by; driver [spec] | Termination [spec] | Notes |
|---|---|---|---|---|
| ADR0/–ADR13/ (A0–A19), BHEN/ | 28–34 even, 43–58, 27 | masters; tri-state, 16 mA | 2.2 kΩ to +5 V | valid ≥ 50 ns before a command and held ≥ 50 ns after |
| DAT0/–DATF/ | 59–74 | masters and slaves; tri-state, 16 mA | 2.2 kΩ to +5 V | a slave must release read data ≤ 65 ns after the command ends (tDHR) |
| MRDC/, MWTC/, IORC/, IOWC/ | 19–22 | masters; tri-state, 32 mA | 1 kΩ | |
| INTA/ | 33 | masters; tri-state, 32 mA | 1 kΩ | only for bus-vectored interrupts |
| XACK/ | 23 | slaves; tri-state, 32 mA | **510 Ω** | slaves release it, they don't drive it high; ≤ 65 ns after the command ends (tXAH) |
| LOCK/ | 25 | the master; tri-state, 32 mA | 1 kΩ | the 1981 iSBC 215 HRM still calls pin 25 reserved |
| INH1/, INH2/ | 24, 26 | inhibiting slaves; OC, 16 mA | 1 kΩ | INH1 inhibits RAM, INH2 inhibits ROM |
| BCLK/ | 13 | one place; totem pole, 48 mA | 220 Ω to +5 V, 330 Ω to GND | period ≥ 100 ns (≤ 10 MHz); ≥ 125 ns (≤ 8 MHz) with a 215 in the system |
| CCLK/ | 31 | one place; totem pole, 48 mA | 220 Ω / 330 Ω | period 100–110 ns (9.09–10 MHz) |
| BREQ/ | 18 | each master; totem pole, 10 mA | 1 kΩ at the priority module, optional | **not bussed**: goes to the parallel-priority module, if there is one. ≤ 35 ns after BCLK/ falls |
| BPRN/ | 15 | the priority module, or the previous slot's BPRO/; totem pole | none | **not bussed**. Sampled at BCLK/'s falling edge: setup 22 ns, hold 5 ns |
| BPRO/ | 16 | each master; totem pole, 3.2 mA | none | **not bussed**: goes to the next slot's BPRN/ (serial priority). ≤ 30 ns from BPRN/ (tBPRNO), ≤ 40 ns from BCLK/ falling |
| BUSY/, CBRQ/ | 17, 29 | all masters; OC, 20 mA | 1 kΩ | sampled at BCLK/'s falling edge; they may change 0 ns after it. Driven ≤ 70 / 60 ns after it |
| INIT/ | 14 | a master or the power-up logic; OC, 32 mA | 1 kΩ [-04], **2.2 kΩ [796]** | asserted ≥ 5 ms |
| INT0/–INT7/ | 35–42 | slaves; OC, 16 mA | 1 kΩ | INT0 is the highest priority |

Of the 62 P1 signals, only **BREQ/, BPRN/ and BPRO/ are slot-specific**. The other 59 are bussed.

Receiver loads [796] Table 3: I_IL ≤ −0.8 mA on ADR/DAT/BHEN, −1.6 mA on INT0–7 and a serial-chain BPRN/, −2 mA on
the other control lines; I_IH ≤ 125 µA, 50 µA on BUSY/, CBRQ/, INIT/, BPRN/, 40 µA on INT0–7; C_I ≤ 18 pF. Drivers
must handle ≥ 300 pF (60 pF for BREQ/, BPRO/).

**Logic levels [-04 §3.1.1]:** drivers give VOL ≤ 0.5 V and VOH ≥ 2.4 V; receivers switch at VIL ≤ 0.8 V and VIH ≥ 2.0 V.

## P2

**The two specs disagree about P2, and the NRM follows neither exactly.**

- [796] defines only ADR14/–ADR17/ on pins 55–58. Pins 1–40 are "reserved, not bussed", and a 796 backplane makes
  no connections to them (§4.1.2). Pins 41–54, 59 and 60 are "reserved, bussed".
- [-04] lists Intel's conventions for pins 1–40: battery and ±15 V rails, power fail, resets, and HALT/, WAIT/,
  ALE. They aren't bussed. A board may use them for other things, but then it "will not be slot independent… but
  will require special backplane wiring" (§4.2.1).
- In 1983 Intel put the iLBX local bus on P2 (every pin except 55–58) and moved the battery and front-panel signals
  to a P3 connector. The Multibus Design Guidebook warns that a board in the wrong kind of P2 slot "can destroy
  components".
- **The NRM uses the special-wiring option.** Its backplane carries private signals through P2 slot by slot: the
  CPIO's serial ports, floppy and S2 switches; the SPU's serial port; and the link between the two iSBC 550 boards.
- **Before connecting anything to a slot's P2, measure its pins with power on.** Some may carry ±12 V, ±15 V or a
  battery rail.
- Pins 1–40 aren't bussed, so a card sees only what the backplane wires to its own slot. It can't watch another
  board's HALT/, WAIT/ or ALE.

| Pins | [-04] name | [796] | Notes |
|---|---|---|---|
| 1, 2, 21, 22 | GND | reserved, not bussed | |
| 3, 4 | +5 V battery | reserved, not bussed | a memory role could keep its contents alive from it |
| 5, 9, 10, 14, 33, 34, 35, 37, 39, 40 | reserved, not bussed | reserved, not bussed | the likeliest home of the NRM's private wiring |
| 6 | EEVPP, E²PROM programming power | reserved, not bussed | |
| 7, 8 | −5 V battery | reserved, not bussed | |
| 11, 12 | +12 V battery | reserved, not bussed | |
| 13 | PFSR/ power-fail sense reset (front panel, totem pole) | reserved, not bussed | |
| 15, 16 | −12 V battery | reserved, not bussed | |
| 17 | PFSN/ power-fail sense (power back-up unit) | reserved, not bussed | |
| 18 | ACLO, AC low (power supply, OC; active high) | reserved, not bussed | |
| 19 | PFIN/ power-fail interrupt (OC). [-04]: slaves should have the option of tying it to INT0/ | reserved, not bussed | |
| 20 | MPRO/ memory protect: blocks dual-port RAM during battery operation | reserved, not bussed | a memory role would block writes while it's active |
| 23, 24 | +15 V | reserved, not bussed | |
| 25, 26 | −15 V | reserved, not bussed | |
| 27, 29 | PAR1/, PAR2/ parity | reserved, not bussed | |
| 28 | HALT/ (this slot's processor is halted) | reserved, not bussed | |
| 30 | WAIT/ (this slot's processor is in a wait state) | reserved, not bussed | |
| 31 | PLC power-line clock | reserved, not bussed | |
| 32 | ALE (this slot's processor) | reserved, not bussed | |
| 36 | BD RESET/ board reset | reserved, not bussed | |
| 38 | AUX RESET/ reset switch: a switch to ground on the front panel. Each master receiving it has 100 kΩ to +5 V and 10 µF to ground ([-04] Table 3-4, note 5) | reserved, not bussed | the NRM's front-panel RESET probably lands here [inferred] |
| 41–54, 59, 60 | reserved, bussed | reserved, bussed (iLBX from 1983) | **never drive** |
| 55, 56 | ADR16/, ADR17/ (A22, A23) | the same | 24-bit systems only; the NRM is 20-bit |
| 57, 58 | ADR14/, ADR15/ (A20, A21) | the same | 24-bit systems only |

## Timing

### Transfers [spec]

| Parameter | Meaning | Min | Max | Who must meet it |
|---|---|---|---|---|
| tAS | address valid before the command (at the slave) | 50 ns | | master |
| tDS | write data valid before the command | 50 ns | | master |
| tCMD | command width | 100 ns | tOUT | master |
| tCMPH (tXCD) | command held after XACK/ | 20 ns | | master |
| tAH, tDHW | address and write data held after the command | 50 ns | | master |
| tCSEP | gap between commands | 100 ns | | master |
| tOUT | a master's bus timeout | 1 ms | | master: it may not give up sooner |
| tXACK | command to XACK/ | 0 | **8 µs** | slave |
| tDXL | read data valid before XACK/ | 0 | | slave |
| tDHR, tXAH | read data and XACK/ released after the command | 0 | **65 ns** | slave |
| tPD | bus propagation delay | | 3 ns | backplane |

### Inhibit [spec]

| Parameter | Meaning | Min | Max |
|---|---|---|---|
| tID | inhibiting slave asserts INH1/ or INH2/ | 0 | 100 ns |
| tAIZ | address change to INH released | 0 | 100 ns |
| tIAD | inhibited slave disables its XACK/ after INH | 0 | 100 ns |
| tXACKA | XACK/ of an inhibited slave | tIAD + 50 ns | 1.5 µs |
| tXACKB | XACK/ of the inhibiting slave | 1.5 µs | 8 µs |

### Arbitration: everything is relative to the falling edge of BCLK/ [spec]

| Parameter | Meaning | Min | Max |
|---|---|---|---|
| tBCY | BCLK/ period | 100 ns ([HRM]: the 215 needs **125 ns**) | |
| tBW | BCLK/ high or low | 35 % | 65 % |
| tBPRNS, tBUSYS, tCBRQS | BPRN/, BUSY/, CBRQ/ setup before the edge | 22, 25, 35 ns | |
| tBPRNH | BPRN/ hold after the edge [-04] | 5 ns | |
| tBUSY, tCBRQ | BUSY/, CBRQ/ change after the edge | **0** | 70, 60 ns |
| tBREQL/H | BREQ/ change after the edge | 0 | 35 ns |
| tBPRO | BPRO/ change after the edge | 0 | 40 ns |
| tBPRNO | BPRN/ to BPRO/ | 0 | 30 ns |
| tBSYO | CBRQ/ asserted (bus held) to BUSY/ released | | **12 µs** |
| tSKEW | BCLK/ skew between slots | | tPD |

The minimum change times of 0 ns mean BUSY/ and CBRQ/ may change the instant after the edge, and BPRN/ 5 ns after
it. **A master has to sample them at the edge.**

**Serial priority** settles the whole chain within one BCLK/ period:
tBPRO + n × (tPD + tBPRNO) + tBPRNS ≤ tBCY. At 10 MHz that's 40 + n × 33 + 22 ≤ 100, so only one master can sit
between the top and the bottom of the chain. AP-51 says the same: about three 8289s at 10 MHz.

### Lock, interrupts, clocks, reset [spec]

| Parameter | Meaning | Min | Max |
|---|---|---|---|
| tLCKS, tLCKH | LOCK/ before the first and after the last locked command | 100 ns | |
| tLOCK | LOCK/ width | | 12 µs |
| tINTA | INTA/ width | 250 ns | |
| tCCY | CCLK/ period | 100 ns | **110 ns** (9.09–10 MHz) |
| tINIT | INIT/ width | 5 ms | |

### What the real iSBC 215 does [HRM Fig. 2-2]

- **The manual asks for BCLK/ ≥ 125 ns (≤ 8 MHz), low ≥ 65 ns, high ≥ 35 ns.** The NRM's BCLK/ measures 9.83 MHz
  on the analyzer, and its 215B works there anyway.
- As a slave, its wake-up port answers within 8 µs (tACC), and it releases XACK/ up to 100 ns after the command
  (tXKO). That's later than the spec's 65 ns.
- As a master, it removes its command up to 750 ns after XACK/ (tXKCO). It waits 50 ns after taking BUSY/ before
  driving address and data (tDB).

## Mechanical and power [796]

- Board outline: Fig. 33, 304.8 × 171.45 mm (12.00 × 6.75 in), with P1 86-pin and P2 60-pin edge fingers. Thickness
  1.57 ± 0.13 mm (0.062 ± 0.005 in).
- Slot pitch 15.24 mm (0.6 in). Components no more than 10.2 mm (0.40 in) above the board, 10.7 mm (0.42 in)
  including warp, and leads no more than 2.36 mm (0.093 in) below (§4.1.1).
- Supplies +5 V, +12 V, −12 V: ±1 % at the supply, up to 2 % more at the card edge (Table 1).
