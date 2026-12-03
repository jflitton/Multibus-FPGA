# Multibus-FPGA: requirements

**Status: hardware Rev A.** The Rev A board is designed to meet everything here; the gateware is still to come. Nothing
here is a design choice unless it's tagged **[decided]**. The signal table ([`signals.md`](signals.md)) and the carrier
([`carrier.md`](carrier.md)) trace every component back to an ID here.

## Tags

| Tag | Meaning |
|---|---|
| **[796]** | Multibus–IEEE 796 spec, ch. I of Intel's Multibus Handbook 210883-001 (Aug 1983) |
| **[-04]** | Intel Multibus Specification 9800683-04 (Jun 1982) |
| **[HRM]** | iSBC 215 Hardware Reference Manual 121593-002 (Sep 1981) |
| **[NRM]** | established on a real NRM or read from its ROMs |
| **[module]** | iCESugar-Pro v1.3: Muse Lab's repo (README, schematic) and Lattice's ECP5 data sheet and pinout CSV |
| **[decided]** | decided (date given) |
| **[proposed]** | proposed, not yet confirmed |
| **[open]** | unresolved; listed again under "Open questions" |

---

## 1. Scope

| ID | Requirement | Source |
|---|---|---|
| **S1** | **A general Multibus I (IEEE 796) card:** anything a 796 board can do on P1, plus 24-bit addressing on P2. The first system is the NDS-II NRM, and its first job there is the **iSBC 215**, keeping the disk on SD so the Priam can retire. iLBX on P2 is out of scope. | [decided] 2026-11-14 |
| **S2** | **Preserve the ability to take any role:** the NRM's boards in §2 as the first concrete targets, and the generic 796 functions in R7. Rev A only has to run the analyzer and the 215. | [decided] 2026-11-14 |
| **S3** | **The bus logic lives in an FPGA.** Module: iCESugar-Pro v1.3 (Lattice LFE5U-25F, 24K LUTs, 32 MB SDRAM, on-module microSD slot, iCELink USB) on a carrier in a right-angle SO-DIMM socket. | [decided] 2026-11-14 |
| **S4** | Bus behaviour is logic in the FPGA, not code on a CPU. The 215's host protocol is a state machine (`i215_ctl.v`): the functions the NRM issues need no 8089 (R2.4). | [decided] 2026-11-14 |
| **S5** | **No second processor.** Every spare FPGA pin goes to one expansion connector (P4); a radio, if a role ever needs one (the 550), is just an adapter on it. | [proposed] |
| **S6** | **Rev A connects every P1 signal line to the FPGA** through drivers and receivers that meet §3, and A20–A23 through the 24-bit adapter (P3), so any role is possible with a new bitstream, not new hardware. | [proposed]; follows from S1, S2 |
| **S7** | Parts: leaded, long-term, multi-source where possible; no BGA soldered on the carrier (the module's BGA is factory-assembled). State the availability horizon of key parts. | [decided] 2026-11-14 (parts preferences) |

## 2. Roles

What each role needs from the bus. "Rev A" says whether Rev A must run it or only keep it possible (S2).

| ID | Role | Rev A | Bus signals used | Notes |
|---|---|---|---|---|
| **R1** | **Bus analyzer** | **run, first bitstream** | receives all 59 bussed P1 signals plus its own BPRN/; drives only BPRO/, BREQ/ held inactive (R1.2) | answers the open questions on the real NRM before anything drives the bus |
| **R2** | **iSBC 215** | **run** | 49 [HRM Table 2-1]: ADR0–13, DAT0–F, BHEN; MRDC/MWTC out; IOWC in; XACK; BCLK, BREQ, BPRN, BPRO, BUSY, CBRQ; INIT; one INT | P2 unused |
| **R3** | CSU (512 KB memory) | possible | ADR, DAT, BHEN in; MRDC/MWTC in; XACK out; INH1/INH2 in; IORC/IOWC for status ports 60h/61h; INIT | needs 512 KB backing store; 8741 behaviour unknown |
| **R4** | CPIO (8088 + 8089) | possible | all P1 except INH drive: full master incl. IORC/IOWC, INTA, LOCK; INT0–7 in; dual-port memory window; doorbell port; possibly drives BCLK, CCLK, INIT | heavy P2 use (console, S2, floppy, AUX RESET) |
| **R5** | SPU (8086 + 8087) | possible | as R4 without floppy/S2 | serial port on P2 |
| **R6** | iSBC 550 (Ethernet → wifi) | possible | master + slave, doorbell at 00A4, one INT | a radio on the expansion connector (S5) |

### R1: analyzer

| ID | Requirement | Source |
|---|---|---|
| **R1.1** | Record every bus cycle: command, 20-bit address, BHEN/, LOCK/, INH1/2, data, XACK/ timing, with timestamps. Must keep up with the spec's shortest command (tCMD = 100 ns) and gap (tCSEP = 100 ns). | [796] Table 2; [proposed] |
| **R1.2** | Never drive the bus, except **BPRO/ following BPRN/** (B14), BREQ/ held high (inactive), and INIT/ held until the card is ready (B18). | `roles.md` |
| **R1.3** | Measure what's unknown about the host system: BCLK/ and CCLK/ frequency and duty; serial vs parallel priority; XACK/ times; earliest BUSY/ and CBRQ/ edges after BCLK/; use of LOCK/, INH, INTA/; who drives INIT/ (press RESET once the card is ready: at power-up the card's own hold masks it, B18). Rise times need a scope: the card sees each line through one logic threshold. | [`multibus.md`](multibus.md); archived `timing.md` |
| **R1.4** | Buffer captures in the module's SDRAM and read them out over the iCELink USB serial port. | [module]; [proposed] |

### R2: iSBC 215

| ID | Requirement | Source |
|---|---|---|
| **R2.1** | **Wake-up port** (write-only): 00h clears interrupt and reset, 01h starts, 02h resets. Port address and WUB address set by a 16-bit wake-up address (WUA): port = WUA, WUB = WUA × 16. NRM: port 2063h, WUB 20630h. | [HRM] ch. 3; [NRM] |
| **R2.2** | Answer the wake-up write within **8 µs** (tXACK). | [796]; [HRM] tACC |
| **R2.3** | Run the 8089 channel protocol as the 215 does: WUB → CCB → CIB → IOPB; BUSY bytes, semaphores, status posting. | [HRM] ch. 3, App. A |
| **R2.4** | Implement the IOPB functions the NRM issues (logged in the emulator and on the real NRM, 2026-12-02): 00 Initialize, 04 Read, 06 Write and 0F Diagnostic (power-up test, boot ROM, iNDX); 0E Buffer I/O, in and out of the board's RAM (power-up test); 01 Transfer Status (boot ROM, when the disk isn't ready). CCW = 03h, iSBX programs and Buffer I/O downloads need an 8089, and nothing uses them. | `roles.md` |
| **R2.5** | Identify as a **215B**: after Initialize, `IOPB.actual_count & 3 == 1`, or the boot ROM stops with error 3F02. | [NRM] |
| **R2.6** | Geometry of `Wini_P35`: 525 cylinders, 5 heads, 23 sectors of 512 bytes, 11 alternate cylinders. The disk image holds the recovered Priam image. | [NRM] |
| **R2.7** | Settings that were switches/jumpers become configuration: WUA; S2-1 8/16-bit data bus; S2-2 8/16-bit I/O address; W19 interrupt line (NRM: presumably INT2); W18 release-on-any-request vs higher-priority-only; W23 common bus request mode. | [HRM] ch. 2; [NRM] |
| **R2.8** | As master, wait ≥ 50 ns after taking BUSY/ before driving address and data, as the 215 does (tDB). | [HRM] Fig. 2-2 |

### R3–R6: kept possible

| ID | Requirement | Source |
|---|---|---|
| **R3.1** | A memory-slave window with arbitrary base and limit (the CSU answers at 60000–DFFFF, which isn't aligned to its size), 4 KB granularity or finer, backed by ≥ 512 KB. | [NRM] |
| **R3.2** | Byte, word and **8-bit-master odd-byte** accesses (odd byte on DAT0–7, [spec] §2.2.2.4). The CPIO's 8088 and 8089 are 8-bit masters. | [796] §2.2.2.4; [NRM] |
| **R3.3** | An inhibited slave honours INH1/ (RAM) and INH2/ (ROM): disables its XACK/ within tIAD ≤ 100 ns of INH. | [796] Table 2 |
| **R4.1** | Full master: all four commands, INTA/ (≥ 250 ns wide), LOCK/ (tLCKS/tLCKH ≥ 100 ns, ≤ 12 µs). | [796] Table 2 |
| **R4.2** | Receive INT0/–INT7/; drive any of them (OC). | [796] Table 3 |
| **R4.3** | Able to drive BCLK/ (≤ 10 MHz, ≤ 8 MHz with a 215 in the system), CCLK/ (9.09–10 MHz) and INIT/ (≥ 5 ms), in case the CPIO is the board that does. **Which board does: [open].** The clock source sits at the opposite end of the backplane from the clock terminations, so every board receiving the clocks is between the two and ringing stays down. | [796] Table 2; [HRM]; [J-K] §9.5.3 |

### R7: generic 796 functions

| ID | Requirement | Source |
|---|---|---|
| **R7.1** | **Inhibiting slave:** drive INH1/ (inhibit RAM) or INH2/ (inhibit ROM) within tID ≤ 100 ns of the address, release within tAIZ ≤ 100 ns of it changing. | [796] Table 2, Table 3 |
| **R7.2** | **24-bit addressing** as master and slave: A20–A23 on P2 (P3). | [796] Table 5 |
| **R7.3** | **Bus clock source**, when the card is the system's "1 place": R4.3. | [796] Table 3 |

## 3. Bus interface

Applies to every role. Times are at the card's edge connector.

### Levels, drivers, receivers

| ID | Requirement | Source |
|---|---|---|
| **B1** | Drivers: V_OL ≤ 0.5 V at the rated current, V_OH ≥ 2.4 V. Receivers: TTL thresholds, V_IL 0.8 V, V_IH 2.0 V. | [-04] §3.1.1 |
| **B2** | Driver type and minimum I_OL per line (B2 table below). Every driver can drive ≥ 300 pF (60 pF for BREQ/, BPRO/). XACK/ is released, not driven high: a design choice ([796] lists it as tri-state), and its 510 Ω termination pulls it up. | [796] Table 3 |
| **B3** | Receiver load per line: I_IL ≤ −0.8 mA (ADR, DAT, BHEN), −1.6 mA (INT0–7; BPRN/ in a serial chain), −2 mA (the other control lines); I_IH ≤ 125 µA, except 50 µA on BUSY/, CBRQ/, INIT/, BPRN/ (serial) and INH1/2, and 40 µA on INT0–7; C_I ≤ 18 pF. | [796] Table 3 |
| **B4** | Outputs tolerate the bus's pull-ups to +5 V, nothing 5 V reaches a 3.3 V part, and with the card's 3.3 V off the bus-facing parts stay high-impedance (I_off). | [796] Table 3 terminations |
| **B5** | Terminations are "1 place", normally the backplane: the card fits none. BPRN/ is slot-local and has no termination: a TTL input reads it high (no priority) when nothing drives it, but the card's bus-hold receivers keep their last level, so BPRN/ gets a 4.7 kΩ pull-up to +5 V. | [796] Table 3; TI SCBS258N |
| **B19** | Lines pulled up only by terminations (OC lines, released XACK/, ADR, DAT) rise more slowly than the LVTH's 10 ns/V input limit (about 40–185 ns/V through 300 pF). The FPGA registers them before use, filters INIT/ and INT0–7/ over at least 2 samples, and never uses them as a clock or an asynchronous reset. | TI SCBS258N, SCBS260Q (Δt/Δv); [796] Table 3 |

**B2 table** [796] Table 3:

| Lines | Type | I_OL min |
|---|---|---|
| ADR0–13 (A0–A19), BHEN/, DAT0–F | tri-state | 16 mA |
| MRDC/, MWTC/, IORC/, IOWC/, INTA/, LOCK/ | tri-state | 32 mA |
| XACK/ | tri-state (the card releases it, B2) | 32 mA |
| BUSY/, CBRQ/ | open collector | 20 mA |
| INIT/ | open collector | 32 mA |
| INT0–7/ | open collector | 16 mA |
| INH1/, INH2/ | open collector | 16 mA |
| BCLK/, CCLK/ | totem pole | 48 mA |
| BREQ/ | totem pole | 10 mA |
| BPRO/ | totem pole | 3.2 mA |

### Transfer timing

| ID | Requirement | Source |
|---|---|---|
| **B6** | As master: tAS ≥ 50 ns, tDS ≥ 50 ns, tCMD ≥ 100 ns, tCMPH ≥ 20 ns, tAH and tDHW ≥ 50 ns, tCSEP ≥ 100 ns; XACK/ seen high before the next command; one command at a time. | [796] Table 2 |
| **B7** | As master: never time out a cycle sooner than 1 ms (tOUT). | [796] Table 2 |
| **B8** | As slave: XACK/ within 8 µs; read data valid at or before XACK/ (the FPGA turns DAT_DIR and the data on at least one clock before the XACK/ enable); **read data and XACK/ released ≤ 65 ns after the command ends** (tDHR, tXAH; DAT_DIR drops no later than the XACK/ enable). | [796] Table 2 |
| **B9** | 8- and 16-bit transfers with byte swapping as the spec defines, as master and slave. | [796] §2.2.2.4 |

### Arbitration (all relative to BCLK/'s falling edge)

| ID | Requirement | Source |
|---|---|---|
| **B10** | Sample BPRN/, BUSY/, CBRQ/ **at the edge**: they may change 0 ns after it; setup 22, 25, 35 ns. ([-04] gives BPRN/ a 5 ns hold; [796] gives none, so treat it like BUSY/.) | [796] Table 2; [-04] tBPRNH |
| **B11** | BREQ/ ≤ 35 ns, BPRO/ ≤ 40 ns, CBRQ/ ≤ 60 ns, BUSY/ ≤ 70 ns after the edge. | [796] Table 2 |
| **B12** | **BPRO/ ≤ 30 ns after BPRN/** (tBPRNO). | [796] Table 2 |
| **B13** | Give up the bus ≤ 12 µs after CBRQ/ is asserted, when the role's release mode requires it. | [796] tBSYO; R2.7 |
| **B14** | **While not requesting, BPRO/ follows BPRN/, in every state: unpowered FPGA, during configuration, blank flash, analyzer, any role.** Otherwise every board below it in a serial chain loses priority, or two boards get it at once. **An external gate if the FPGA can't guarantee it** [decided] 2026-11-14. | [796] serial priority; `roles.md` |
| **B15** | Work with BCLK/ from 100 ns (10 MHz) period up, duty 35–65 %. | [796] Table 2 |

### Reset and power-up

| ID | Requirement | Source |
|---|---|---|
| **B16** | **Silent until ready:** from power-on, through FPGA configuration, and with blank or bad flash, the card drives nothing on the bus (all drivers off, OC lines released), except B14, BREQ/ held high (inactive) and INIT/ held (B18). Nothing drives into the FPGA either, before its own 3.3 V is up: the buffers share one output enable that stays off until the FPGA turns it on. The ECP5 pulls every user I/O low (≤ 150 µA) during configuration, and before the module powers up its left and right banks clamp to its unpowered rail; so a control net whose safe state is high gets a 1 kΩ pull-up and a top- or bottom-bank pin (`signals.md`). | ECP5 DS p. 40, Table 3.5 (hot socketing), Table 3.7 (pull-down ≤ 150 µA), pin descriptions (pins tristated with pull-down during configuration); TI SCBS260Q (OE at power-up) |
| **B17** | On INIT/: release the bus at once and return the role to its reset state. | [796] INIT/ |
| **B18** | **Hold INIT/ asserted from power-on until the card is configured and ready**, so the FPGA's start-up time doesn't matter. INIT/ is open collector and wire-ORed, and a master may drive it. The hold is outside the FPGA: an open-collector driver on INIT/ whose enable is pulled up (1 kΩ); the FPGA drives the enable low when ready. The card's own INIT/ release mustn't reset it. If configuration fails, pull the card. [decided] 2026-11-14 | [796] Table 3, tINIT |

## 4. P2

| ID | Requirement | Source |
|---|---|---|
| **P1** | Every P2 pin reaches a socket strip; nothing on the card touches P2 unless an adapter wires it. | [`multibus.md`](multibus.md), P2 (the NRM uses private P2 wiring per slot) |
| **P2** | **Never drive P2 41–54, 59, 60** (reserved, bussed; iLBX from 1983). | [796] Table 5 |
| **P3** | A20–A23 (ADR14/–ADR17/, P2 57, 58, 55, 56) go through a buffer on the 24-bit adapter, beside P2, so the bus lines stay short. The carrier wires four FPGA pins, MASTER and the buffer enable to the expansion connector. A system that uses P2 privately (the NRM) fits no such adapter, and the four pins are spare. | [796] Table 5; `signals.md` |
| **P4** | **One expansion connector** 3.6 in above the P2 socket strip, on the same 0.100 in grid, carries every spare FPGA pin (35, including the four for A20–A23: the most the FPGA's hot-socket banks allow, with the INT lines on shift registers), +3.3 V (up to 500 mA for adapters, E5) and +5 V. Every adapter plugs into both, held at both edges with its parts between them; a 100 mm board spans the two (`carrier.md`). Adapters keep their drivers off until BUF_OE_N goes low. Adapters may carry logic (the 24-bit adapter's buffer, a shift register for switches) but don't regulate their own 3.3 V. No ±12 V: an adapter that needs RS-232 levels uses a transceiver that makes its own. | [proposed]; 3.3 V [decided] 2026-11-14; the 100 mm adapter span and 35 pins [decided] 2026-11-15 |

## 5. Electrical and mechanical

| ID | Requirement | Source |
|---|---|---|
| **E1** | Power from P1 **+5 V only**; the card draws far less than a typical Multibus board. P1 ±12 V (7/8, 79/80) and the reserved pins (9/10, 77/78) stay unconnected. | [decided] 2026-11-14; [`multibus.md`](multibus.md) |
| **E2** | **The bus never powers a USB host, and a USB host never powers the bus.** The module's USB-C VBUS is the same net as its SO-DIMM 5 V pins, so a diode feeds the module from P1 +5 V. Silicon, not Schottky: [796] allows up to about 5.15 V at the card edge, and 5.15 − 0.7 V stays below a host's 4.75 V minimum. With a cable attached the module runs from USB. | iCESugar-Pro v1.3 schematic (J4, F1); [796] Table 1 |
| **E3** | Standard board outline, P1 86-pin and P2 60-pin edge fingers, ejector holes: [796] Fig. 33 (12.00 × 6.75 in). Board thickness 0.062 ± 0.005 in. | [796] §4.1.1, §4.2.2 |
| **E4** | **Component height ≤ 0.40 in (10.2 mm) above the board** for conductive components (0.42 in including warp); leads ≤ 0.093 in below. Slot pitch is 0.6 in. **Met with an SO-DIMM socket that holds the module parallel to the board** [decided] 2026-11-14. Adapters too: socket strip + adapter board + its top-side parts ≤ 0.40 in, so P2 and the expansion connector use low-profile socket strips. | [796] §4.1.1 |
| **E5** | **One 3.3 V regulator on the carrier** feeds the buffers and up to 500 mA to adapters (P4). | [decided] 2026-11-14 |
| **E6** | The module's USB port usable with the card installed (analyzer readout, bitstream loads); its microSD reachable with the card out and the module unlatched. | [proposed]; `carrier.md` |
| **E8** | Bulk and per-IC decoupling on the carrier. The module decouples itself. | design practice |

## 6. Configuration and storage

| ID | Requirement | Source |
|---|---|---|
| **C1** | Disk images live on the module's microSD: files `HD0*.img`–`HD3*.img` on FAT32, units 0–3, or a raw card as unit 0 (`gateware.md`, 215). | [module]; S4 |
| **C2** | Role and settings (R2.7) are chosen without changing hardware. Mechanism (settings on SD, one bitstream per role, carrier DIP switches): **[open]**. | [proposed] |
| **C3** | Bitstream updates over the module's USB (iCELink drag-and-drop). A new module is programmed on the bench before it first goes into a system: it ships with a demo bitstream that could drive the bus. | [module] |

## 7. Verification

| ID | Test | Source |
|---|---|---|
| **V1** | A cocotb Multibus bench (master and slave models, timing checkers, arbitration models, buffer models) drives the FPGA's RTL through models of the carrier's buffers. Every B-requirement with a number has a checker. | [proposed]; the models come from an earlier microcontroller design of this card |
| **V2** | nextpnr timing on the hard paths: arbitration sampling with input delays (B10), BREQ/ and BPRO/ (B11), XACK/ and data release (B8). BPRN/→BPRO/ (B12) is outside the FPGA. | [proposed] |
| **V3** | Bench: power-up and configuration with a scope: silent (B16), BPRO/ follows BPRN/ throughout (B14), INIT/ held until the FPGA releases it (B18). | [proposed] |
| **V4** | The 215 role first as a device in a MAME model of the NRM, booting iNDX from a disk image; log the IOPB function codes (R2.4). | `roles.md` |
| **V5** | Analyzer bitstream on the real NRM, before any role drives the bus (R1). | `roles.md` |
| **V6** | The 215 role boots iNDX on the real NRM with the Priam disconnected. | S1 |

## 8. Open questions

| # | Question | Blocks | How to answer |
|---|---|---|---|
| O1 | Which board drives BCLK/, CCLK/, INIT/; BCLK/ frequency | R4.3 | analyzer (R1.3) |
| O2 | Serial or parallel priority; order of masters | B14 | analyzer, or inspect the backplane |
| O3 | Does anything use LOCK/, INH1/, INH2/, INTA/? | R3.3 | analyzer |
| O4 | Which IOPB functions iNDX and the boot ROM issue | R2.4 | answered 2026-12-02 (emulator log, analyzer trace): R2.4 |
| O5 | P2 pinout and voltages per slot | P1, P4 | Series IV schematics (CPIO), 550 schematics, trace the backplane (SPU, CSU) |
| O6 | How role and settings are selected | C2 | decide with the gateware |
| O7 | Raw image vs filesystem on SD; FSM vs soft CPU for the 215 protocol | C1, S4 | answered with the gateware, 2026-12-02: a raw image and a state machine; image files on FAT32 from 2026-12-03 |
| O8 | Module fallback if the iCESugar-Pro disappears (Colorlight i5/i9 share the socket but **not** a verified pin map) | S3 | unverified lead: compare the Colorlight boards' pinouts with the iCESugar-Pro's |
| O9 | CSU's 8741 (104674-001): the host side is read out of the CPIO ROMs (`roles.md`, 2026-11-18). Still to confirm: the map after boot (30000–3FFFF and 60000–CFFFF) | R3 | on the real NRM: check that D0000–DFFFF stops answering after boot |
