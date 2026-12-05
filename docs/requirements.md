# Requirements

What the card has to do, each with an ID. The hardware ([`carrier.md`](carrier.md)) and the gateware
([`gateware.md`](gateware.md)) refer back to these IDs.

Facts are marked with where they came from:

| Tag | Source |
|---|---|
| **[796]** | the IEEE 796 spec: chapter I of Intel's Multibus Handbook 210883-001 (Aug 1983) |
| **[-04]** | Intel's Multibus Specification 9800683-04 (Jun 1982) |
| **[spec]** | both of those |
| **[HRM]** | the iSBC 215 Hardware Reference Manual 121593-002 (Sep 1981) |
| **[NRM]** | seen on a real NRM, or read from its ROMs |
| **[module]** | the iCESugar-Pro v1.3: Muse Lab's repo (README, schematic) and Lattice's ECP5 data sheet and pinout |
| **[J-K]** | Johnson and Kassel, *The Multibus Design Guidebook* (1984) |
| **[estimate]**, **[inferred]** | not confirmed yet |

## 1. Scope

| ID | Requirement |
|---|---|
| **S1** | **A general Multibus I (IEEE 796) card:** anything a 796 board can do on P1, plus 24-bit addressing on P2. The first system is the NDS-II NRM, and the first job there is its iSBC 215B, with the disk on microSD so the Priam can retire. iLBX on P2 is out of scope. |
| **S2** | **Keep every role possible:** the NRM's boards (§2) and the generic 796 functions (R7). Rev A had to run the analyzer and the 215B. It runs the CSU as well. |
| **S3** | **The bus logic lives in an FPGA:** an iCESugar-Pro v1.3 module (Lattice LFE5U-25F, 24K LUTs, 32 MB SDRAM, microSD slot, iCELink USB) in a right-angle SO-DIMM socket on the carrier. |
| **S4** | **Bus behaviour is logic in the FPGA, not code on a CPU.** The 215B's host protocol is a state machine: the functions the NRM issues need no 8089 (R2.4). A host that runs its own 8089 programs on the 215 would need an 8089 emulator running the real ROM, as MAME models the 215G, which on the card means a soft CPU. |
| **S5** | **No second processor.** Every spare FPGA pin goes to one expansion connector (P4). A radio, if a role needs one (the 550), is an adapter on it. |
| **S6** | **Every P1 signal line reaches the FPGA**, through drivers and receivers that meet §3, and A20–A23 through the 24-bit adapter (P3). A new role is a new bitstream, not new hardware. |
| **S7** | **Parts:** leaded, long-term and multi-source where possible. No BGA soldered on the carrier (the module's BGA comes assembled). |

## 2. Roles

| ID | Role | Status | Bus signals used |
|---|---|---|---|
| **R1** | **Bus analyzer** | works | receives all 59 bussed P1 signals and its own BPRN/; drives only BPRO/ (B14), BREQ/ held inactive, and INIT/ until it's ready (R1.2) |
| **R2** | **iSBC 215B** | works: the NRM boots iNDX from it | 49 [HRM Table 2-1]: ADR0–13, DAT0–F, BHEN/; MRDC/, MWTC/ out; IOWC/ in; XACK/; BCLK/, BREQ/, BPRN/, BPRO/, BUSY/, CBRQ/; INIT/; one INT line. No P2 |
| **R3** | **CSU** (512 KB memory) | works, in the 215B's bitstream | ADR, DAT, BHEN/ in; MRDC/, MWTC/ in; XACK/ out; INH1/, INH2/ in; IORC/, IOWC/ for ports 60h and 61h; INIT/ |
| **R4** | CPIO (8088 + 8089) | not started | all of P1 except driving INH: a full master with IORC/, IOWC/, INTA/ and LOCK/; INT0–7 in; a dual-port memory window; a doorbell port; maybe BCLK/, CCLK/ and INIT/. Heavy P2 use |
| **R5** | SPU (8086 + 8087) | not started | as R4, without the floppy and S2 |
| **R6** | iSBC 550 (Ethernet, as wifi) | not started | master and slave, a doorbell at 00A4h, one INT line |

### R1: analyzer

| ID | Requirement | Source |
|---|---|---|
| **R1.1** | Record every bus cycle: command, 20-bit address, BHEN/, LOCK/, INH1/, INH2/, data and XACK/ timing, with timestamps. Keep up with the spec's shortest command (tCMD 100 ns) and gap (tCSEP 100 ns). | [796] Table 2 |
| **R1.2** | Drive nothing on the bus except BPRO/ following BPRN/ (B14), BREQ/ held inactive, and INIT/ held until the card is ready (B18). | |
| **R1.3** | Measure what isn't known about the host: BCLK/ and CCLK/ frequency and duty, serial or parallel priority, XACK/ times, the earliest BUSY/ and CBRQ/ edges after BCLK/, whether LOCK/, INH and INTA/ are used, and who drives INIT/. (Press RESET once the card is ready: at power-up the card's own hold masks it, B18.) Rise times need a scope, since the card sees each line through one logic threshold. | [`multibus.md`](multibus.md) |
| **R1.4** | Keep captures in the module's SDRAM and read them out over the iCELink's USB serial port. | [module] |

### R2: iSBC 215B

| ID | Requirement | Source |
|---|---|---|
| **R2.1** | **Wake-up port** (write-only): 00h clears the interrupt and the reset, 01h starts an operation, 02h resets. A 16-bit wake-up address (WUA) sets both the port and the Wake-Up Block (WUB): port = WUA, WUB = WUA × 16. The NRM's are port 2063h and WUB 20630h. | [HRM] ch. 3; [NRM] |
| **R2.2** | Answer the wake-up write within **8 µs** (tXACK). | [796]; [HRM] tACC |
| **R2.3** | Run the 8089 channel protocol as the 215B does: WUB, CCB, CIB, IOPB, the busy bytes, the semaphores and the status. | [HRM] ch. 3, App. A |
| **R2.4** | Carry out the IOPB functions the NRM issues: 00 Initialize, 04 Read, 06 Write and 0F Diagnostic (power-up test, boot ROM, iNDX); 0E Buffer I/O into and out of the board's RAM (power-up test); 01 Transfer Status (boot ROM, when the disk isn't ready); 02 Format (iNDX's FORMAT). Nothing in the NRM uses CCW 03h, iSBX programs or Buffer I/O downloads, which need an 8089. | [NRM]: the MAME model's log and the analyzer's trace |
| **R2.5** | Identify as a **215B**: after Initialize, `actual_count & 3 == 1`, or the boot ROM stops with error 3F02. | [NRM] |
| **R2.6** | `Wini_P35` geometry: 525 cylinders, 5 heads, 23 sectors of 512 bytes, 11 alternate cylinders. The first disk image is the recovered Priam image. | [NRM] |
| **R2.7** | The board's switches and jumpers become settings: the WUA; S2-1, an 8- or 16-bit data bus; S2-2, 8- or 16-bit I/O addresses; W19, the interrupt line (the NRM uses INT2); W18, release the bus to any request or only to a higher priority (the 8289's ANYRQST); W23, common bus request mode. The HRM's text swaps pins 2 and 3 of W18 and W23, and its schematic is right. | [HRM] ch. 2, Fig. 5-3; [NRM] |
| **R2.8** | As master, wait at least 50 ns after taking BUSY/ before driving address and data, as the 215 does (tDB). | [HRM] Fig. 2-2 |

### R3 to R6

| ID | Requirement | Source |
|---|---|---|
| **R3.1** | A memory-slave window with any base and limit (the CSU answers at 60000–DFFFF, which isn't aligned to its size), in pages of 4 KB or finer, backed by at least 512 KB. | [NRM] |
| **R3.2** | Byte, word and 8-bit-master odd-byte accesses (the odd byte on DAT0–7). The CPIO's 8088 and 8089 are 8-bit masters. | [796] §2.2.2.4; [NRM] |
| **R3.3** | An inhibited slave honours INH1/ (RAM) and INH2/ (ROM): it drops its XACK/ within 100 ns of INH (tIAD). | [796] Table 2 |
| **R4.1** | A full master: all four commands, INTA/ (at least 250 ns wide), LOCK/ (tLCKS and tLCKH at least 100 ns, at most 12 µs). | [796] Table 2 |
| **R4.2** | Receive INT0/–INT7/, and drive any of them (open collector). | [796] Table 3 |
| **R4.3** | Able to drive BCLK/ (up to 10 MHz, 8 MHz with a 215 in the system), CCLK/ (9.09–10 MHz) and INIT/ (at least 5 ms), in case the CPIO is the board that does. Which board does is O1. The clock source sits at the opposite end of the backplane from the clock terminations, so every board receiving the clocks is between the two and ringing stays down. | [796] Table 2; [HRM]; [J-K] §9.5.3 |

**The NRM's other boards** [NRM]:

- **CPIO**, the console and boot processor: 8088 + 8089, 8237, 8251, 8253, three 8259As, an 8272 floppy controller,
  an 8275 CRT controller and two 8741s. Its 64 KB of RAM is also on the bus at 20000–2FFFF, and its doorbell is I/O
  00EFh. The S2 boot switches (read at FFECh), the console and the SA-460 floppy all come through P2. All four ROMs
  are in hand, the two 8741s match the Series IV dumps 104606-001 and 106122-001, and the Series IV schematics
  (135168-001) cover the board, P2 included.
- **SPU**, which runs iNDX: 8086 (+ 8087), 8251, 8253 and two 8259As. Its 128 KB of RAM is also on the bus at
  40000–5FFFF, and its doorbell is I/O 00D2h. It takes the 215's interrupt, and its serial port is on P2. The ROM pair
  (106132/106133) is in hand. There are no schematics.
- **iSBC 550**, Ethernet: two boards, a processor (8088, 8237, 8253, 8255, 8259A) and a SerDes, joined through P2.
  The host rings it at I/O 00A4h, and its command block is at 2041:0000. As a role it would be one card carrying the
  NDS-II frames (raw Ethernet, ethertypes 5000h for boot and 5001h for TCL) over wifi, either one frame per UDP
  datagram through a bridge onto the wired network, or as raw frames from a radio set to the NRM's station address. A
  wifi client normally sends only from its own address, so the second needs trying. iNDX checks the board's station
  address against its sysgen, so the role takes it as a setting.

**Other 215s:** each variant would be a personality: its version code, command set and quirks. The 215B ROM (with
Eric Smith's commented disassembly), the 215D ROMs (Series IV) and the 215G ROM (in MAME) are available. No 215A ROM
or 215G manual has turned up. The 215G's iSBX 218A floppy units could be disk images too.

### R7: generic 796 functions

| ID | Requirement | Source |
|---|---|---|
| **R7.1** | **Inhibiting slave:** drive INH1/ (inhibit RAM) or INH2/ (inhibit ROM) within 100 ns of the address (tID), and release it within 100 ns of the address changing (tAIZ). | [796] Tables 2, 3 |
| **R7.2** | **24-bit addressing** as master and slave: A20–A23 on P2 (P3). | [796] Table 5 |
| **R7.3** | **Bus clock source**, when the card is the system's "1 place": R4.3. | [796] Table 3 |

## 3. Bus interface

These apply to every role. Times are at the card's edge connector.

### Levels, drivers, receivers

| ID | Requirement | Source |
|---|---|---|
| **B1** | Drivers: V_OL ≤ 0.5 V at the rated current, V_OH ≥ 2.4 V. Receivers: TTL thresholds, V_IL 0.8 V, V_IH 2.0 V. | [-04] §3.1.1 |
| **B2** | Driver type and minimum I_OL for each line: the table below. Every driver can drive at least 300 pF (60 pF for BREQ/ and BPRO/). XACK/ is released, not driven high: [796] lists it as tri-state, but its 510 Ω termination pulls it up. | [796] Table 3 |
| **B3** | Receiver load on each line: I_IL ≤ −0.8 mA (ADR, DAT, BHEN/), −1.6 mA (INT0–7, and BPRN/ in a serial chain), −2 mA (the other control lines); I_IH ≤ 125 µA, except 50 µA on BUSY/, CBRQ/, INIT/, BPRN/ (serial) and INH1/2, and 40 µA on INT0–7; C_I ≤ 18 pF. | [796] Table 3 |
| **B4** | Outputs tolerate the bus's pull-ups to +5 V, nothing at 5 V reaches a 3.3 V part, and with the card's 3.3 V off the bus-facing parts stay high-impedance (I_off). | [796] Table 3 |
| **B5** | Terminations are "1 place", normally the backplane, so the card fits none. BPRN/ is slot-local and has no termination. A TTL input reads it high (no priority) when nothing drives it, but the card's bus-hold receivers keep their last level, so BPRN/ gets a 4.7 kΩ pull-up to +5 V. | [796] Table 3; TI SCBS258N |
| **B19** | Lines pulled up only by terminations (open-collector lines, a released XACK/, ADR, DAT) rise more slowly than the LVTH parts' 10 ns/V input limit: about 40–185 ns/V through 300 pF. The FPGA registers them before use, filters INIT/ and INT0–7/ over at least 2 samples, and never uses them as a clock or an asynchronous reset. | TI SCBS258N, SCBS260Q (Δt/Δv); [796] Table 3 |

[796] Table 3, for B2:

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
| **B8** | As slave: XACK/ within 8 µs. Read data valid at or before XACK/: the FPGA turns DAT_DIR and the data on at least a clock before the XACK/ enable. **Read data and XACK/ released within 65 ns of the command ending** (tDHR, tXAH), with DAT_DIR dropping no later than the XACK/ enable. | [796] Table 2 |
| **B9** | 8- and 16-bit transfers, with byte swapping as the spec defines it, as master and slave. | [796] §2.2.2.4 |

### Arbitration (all relative to BCLK/'s falling edge)

| ID | Requirement | Source |
|---|---|---|
| **B10** | Sample BPRN/, BUSY/ and CBRQ/ **at the edge**: they may change 0 ns after it. Setup 22, 25 and 35 ns. ([-04] gives BPRN/ a 5 ns hold and [796] gives none, so treat it like BUSY/.) | [796] Table 2; [-04] tBPRNH |
| **B11** | BREQ/ ≤ 35 ns, BPRO/ ≤ 40 ns, CBRQ/ ≤ 60 ns and BUSY/ ≤ 70 ns after the edge. | [796] Table 2 |
| **B12** | **BPRO/ within 30 ns of BPRN/** (tBPRNO). | [796] Table 2 |
| **B13** | Give up the bus within 12 µs of CBRQ/, when the role's release mode calls for it. | [796] tBSYO; R2.7 |
| **B14** | **While not requesting, BPRO/ follows BPRN/ in every state:** FPGA unpowered, configuring or blank, analyzer, any role. Otherwise every board below the card in a serial chain loses priority, or two boards get it at once. An external gate does it, so the FPGA doesn't have to. | [796] serial priority |
| **B15** | Work with BCLK/ from a 100 ns (10 MHz) period up, duty 35–65 %. | [796] Table 2 |

### Reset and power-up

| ID | Requirement | Source |
|---|---|---|
| **B16** | **Silent until ready:** from power-on, through FPGA configuration, and with blank or bad flash, the card drives nothing on the bus (all drivers off, open-collector lines released), except B14, BREQ/ held inactive and INIT/ held (B18). Nothing drives into the FPGA either before its own 3.3 V is up: the buffers share one output enable, which stays off until the FPGA turns it on. The ECP5 pulls every user pin low (≤ 150 µA) while it configures, and before the module powers up its left and right banks clamp to its unpowered rail. So a control net whose safe state is high gets a 1 kΩ pull-up and a top- or bottom-bank pin (`carrier.md`). | ECP5 DS p. 40, Tables 3.5 and 3.7, pin descriptions; TI SCBS260Q (OE at power-up) |
| **B17** | On INIT/: release the bus at once and return the role to its reset state. | [796] INIT/ |
| **B18** | **Hold INIT/ from power-on until the card is configured and ready**, so the FPGA's start-up time doesn't matter. INIT/ is open collector and wire-ORed, and a master may drive it. The hold is outside the FPGA: an open-collector driver on INIT/ whose enable is pulled up (1 kΩ), which the FPGA drives low when it's ready. The card's own INIT/ mustn't reset it. If configuration fails, pull the card. | [796] Table 3, tINIT |

## 4. P2

| ID | Requirement | Source |
|---|---|---|
| **P1** | Every P2 pin reaches a socket strip, and nothing on the card touches P2 unless an adapter wires it. (The NRM wires P2 privately, slot by slot.) | [`multibus.md`](multibus.md), P2 |
| **P2** | **Never drive P2 41–54, 59 or 60** (reserved and bussed; iLBX from 1983). | [796] Table 5 |
| **P3** | A20–A23 (ADR14/–ADR17/, P2 57, 58, 55, 56) go through a buffer on the 24-bit adapter, beside P2, so the bus lines stay short. The carrier wires four FPGA pins, MASTER and the buffer enable to the expansion connector. A system that uses P2 privately (the NRM) fits no such adapter, and the four pins are spare. | [796] Table 5 |
| **P4** | **One expansion connector**, 91.44 mm above the P2 socket strip on the same 2.54 mm grid, carries every spare FPGA pin (35, including the four for A20–A23: the most the FPGA's hot-socket banks allow, with the INT lines on shift registers), +3.3 V (up to 500 mA for adapters, E5) and +5 V. Every adapter plugs into both, held at both edges with its parts between them, up to 100 × 100 mm. Adapters keep their drivers off until BUF_OE_N goes low. They may carry logic (the 24-bit adapter's buffer, a shift register for switches) but don't regulate their own 3.3 V. There's no ±12 V: an adapter that needs RS-232 levels uses a transceiver that makes its own. | |

## 5. Electrical and mechanical

| ID | Requirement | Source |
|---|---|---|
| **E1** | Power from P1 **+5 V only**. The card draws far less than a typical Multibus board. P1 ±12 V (7/8, 79/80) and the reserved pins (9/10, 77/78) stay unconnected. | [`multibus.md`](multibus.md) |
| **E2** | **The bus never powers a USB host, and a USB host never powers the bus.** The module's USB-C VBUS is the same net as its SO-DIMM 5 V pins, so a diode feeds the module from P1 +5 V. It's silicon, not Schottky: [796] allows up to about 5.15 V at the card edge, and 5.15 − 0.7 V stays below a host's 4.75 V minimum. With a cable attached the module runs from USB. | iCESugar-Pro v1.3 schematic (J4, F1); [796] Table 1 |
| **E3** | The standard outline, 304.8 × 171.45 mm (12.00 × 6.75 in), with P1 86-pin and P2 60-pin edge fingers and ejector holes. Board thickness 1.57 ± 0.13 mm (0.062 ± 0.005 in). | [796] Fig. 33, §4.1.1, §4.2.2 |
| **E4** | **Nothing conductive more than 10.2 mm (0.40 in) above the board** (10.7 mm including warp), and leads no more than 2.36 mm below. The slot pitch is 15.24 mm. An SO-DIMM socket that holds the module parallel to the board meets it. Adapters too: socket strip, adapter board and its top-side parts within 10.2 mm, so P2 and the expansion connector use low-profile socket strips. | [796] §4.1.1 |
| **E5** | **One 3.3 V regulator on the carrier** feeds the buffers and up to 500 mA to adapters (P4). | |
| **E6** | The module's USB port works with the card installed (analyzer readout, bitstream loads). Its microSD is reachable with the card out and the module unlatched. | `carrier.md` |
| **E8** | Bulk and per-chip decoupling on the carrier. The module decouples itself. | |

## 6. Configuration and storage

| ID | Requirement | Source |
|---|---|---|
| **C1** | Disk images live on the module's microSD: files `HD0*.img`–`HD3*.img` on FAT32 are units 0–3, or a raw card is unit 0 (`gateware.md`, microSD). | [module] |
| **C2** | Role and settings (R2.7) chosen without changing hardware. Today each role is its own bitstream, with its settings as build parameters (`build.sh i215 CSU=1`). Choosing them without a rebuild is O6. | |
| **C3** | Bitstream updates over the module's USB, by copying onto the iCELink drive. A new module is programmed on the bench before it first goes into a system: it ships with a demo bitstream that could drive the bus. | [module] |

## 7. Verification

| ID | Test | Status |
|---|---|---|
| **V1** | A cocotb Multibus bench (masters, slaves, arbitration, timing checkers) drives the FPGA's RTL through models of the carrier's buffers. Every numbered B-requirement has a checker. | runs at three timing corners (`gateware.md`, Bench) |
| **V2** | nextpnr timing on the hard paths: arbitration sampling with input delays (B10), BREQ/ and BPRO/ (B11), XACK/ and data release (B8). BPRN/ to BPRO/ (B12) is outside the FPGA. | every build (`gateware.md`, Timing) |
| **V3** | On the bench, with a scope: power-up and configuration silent (B16), BPRO/ following BPRN/ throughout (B14), INIT/ held until the FPGA lets go (B18). | |
| **V4** | The 215B role first as a device in a MAME model of the NRM, booting iNDX from a disk image, with the IOPB functions logged (R2.4). | done 2026-12-02 |
| **V5** | The analyzer on the real NRM, before any role drives the bus (R1). | done 2026-12-02 |
| **V6** | The 215B role boots iNDX on the real NRM with the Priam disconnected. | done 2026-12-03 |

## 8. Open questions

| # | Question | Blocks | How to answer |
|---|---|---|---|
| O1 | Which board drives BCLK/, CCLK/ and INIT/. (Both clocks run at 9.83 MHz on the NRM.) | R4.3 | trace the backplane, or pull boards one at a time with the analyzer watching |
| O2 | Serial or parallel priority, and the order of masters. (In slot 12, with the card not asking, BPRN/ stayed high.) | B14 | the analyzer in other slots, or inspect the backplane |
| O3 | Does anything use LOCK/, INH1/, INH2/ or INTA/? | R3.3 | the analyzer's statistics over a full iNDX session |
| O5 | P2 pinout and voltages in each slot | P1, P4 | Series IV schematics (CPIO), 550 schematics, trace the backplane (SPU, CSU) |
| O6 | How role and settings are chosen without a rebuild | C2 | settings on the microSD, carrier DIP switches on an adapter, or one bitstream per role |
| O8 | A fallback if the iCESugar-Pro disappears. The Colorlight i5 and i9 fit the socket, but their pin maps aren't checked against this one. | S3 | compare the Colorlight boards' pinouts with the iCESugar-Pro's |

O4, O7 and O9 are answered: R2.4, C1 and `gateware.md` (CSU).
