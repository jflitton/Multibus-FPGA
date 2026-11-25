# Multibus-FPGA: gateware

**Status: reviewed 2026-11-25; RTL in progress.** What runs in the FPGA, starting with the bus analyzer (R1), the first bitstream. The
parts every role shares come first; the 215 (R2) gets its own section later. Requirement IDs are in
[`requirements.md`](requirements.md), pins in [`../hardware/fpga-pins.csv`](../hardware/fpga-pins.csv), control-pin
states in [`signals.md`](signals.md).

## Shared by every role

### Tools and layout

The open ECP5 flow from OSS CAD Suite: Yosys, nextpnr-ecp5 (LFE5U-25F, CABGA256, −6), ecppack; Icarus Verilog and
cocotb for simulation. Plain Verilog 2005, which Yosys, Icarus and Verilator (for the 215 in MAME, V4) all read in
full. No vendor IP and no generator framework (LiteX, Amaranth): every module is written here, so the bench simulates
exactly what's built. Bitstreams load by drag-and-drop onto the iCELink drive (C3).

| Path | What |
|---|---|
| `gateware/rtl/` | the shared modules below |
| `gateware/analyzer/` | the analyzer's top level, capture, statistics and host link; `analyzer.py`, the host tool |
| `gateware/sim/` | the cocotb bench (V1) |
| `gateware/module-pins.csv` | the module's own pins: 25 MHz clock, RGB LED, iCELink serial, SDRAM (from Muse Lab's v1.3 schematic and demo constraints, which match LiteX's platform file for the module) |
| `gateware/pins.py` | writes the constraint file from both CSVs, so a pin swap in `fpga-pins.csv` reaches every build |
| `gateware/build.sh` | synthesis, place and route, timing report, bitstream, for one top level |

### Clock

The module's 25 MHz oscillator (P6) feeds one of the LFE5U-25F's two PLLs, its VCO at 600 MHz: **100 MHz for
everything**, and a second 100 MHz output, 270° later, that clocks the SDRAM through an output DDR register (SDRAM,
below, has why 270°). Timestamps count system clocks, 10 ns each. BCLK/ is a clock only for the arbitration sampler; everywhere else BCLK/ and CCLK/ are sampled like any
other line.

### Pins and safe state (B16, B18)

`card_io.v` holds every carrier pin and turns the bus's active-low levels into active-high signals, in this one
place. Its outputs are LVCMOS33, slow slew, 4 mA, as `hardware/fpga-check` builds them: the heaviest load is a 1 kΩ
pull-up (3.3 mA, within the 0.4 V V_OL the ECP5 guarantees at 4 mA). Inputs from the buffers have no pull (the
ECP5's default is a weak pull-down), also as `fpga-check` builds them. The module's SDRAM pins are fast slew, as Muse
Lab's demo and LiteX set them: they run at 100 MHz. The control outputs leave
configuration in their `signals.md` states (BUF_OE_N high, INIT_EN high, BREQ_N high, REQ low, every other enable
low, MASTER and DAT_DIR low), and a sequencer brings the card up:

1. wait for PLL lock;
2. shift eight zeros into the '595 and latch them: INT enables off;
3. BUF_OE_N low: receivers on, with MASTER and DAT_DIR still low, so every transceiver points into the FPGA;
4. wait 10 µs for the input pipeline;
5. INIT_EN low: INIT/ released (B18). The role sees every bus cycle from here on.

Unused expansion pins are inputs with the FPGA's weak pull-down. A20–A23 have a weak pull-up, so they read 0 without
the 24-bit adapter (the NRM fits none).

### Inputs (B19)

Every bus input passes a two-flop synchroniser at 100 MHz, all in the same stages, so lines that change together are
seen together. BCLK/, BUSY/, CBRQ/ and BPRN/ are sampled on both clock edges by the input DDR registers in their I/O
cells, every 5 ns, for the arbitration timing (R1.3). A control line's new level counts once it holds for 20 ns. A
change that doesn't hold is a glitch: dropped, and counted (slow edges through the LVTH thresholds). INT0–7/ come in through the '165, one frame
every 0.9 µs (8 clocks at 10 MHz and the strobe), and count after 2 frames.

### Arbitration sampler (B10)

BPRN/, BUSY/ and CBRQ/ are registered in their I/O cells on BCLK/'s falling edge, through the ECP5's zero-hold input
delay (`DELAYG`, `SCLK_ZEROHOLD`): what an 8289 does inside. Written as a falling-edge register marked
`syn_useioff`, nextpnr puts it in the I/O cell with the clock inverted there and BCLK/ on its dedicated route, with no
logic in the clock path (checked 2026-11-25; an inverter written outside the register puts a LUT in the clock path).
A pin with this register feeds nothing else: nextpnr can't also route it, delayed or not, to the fabric. So the
roles have it, and the analyzer, which needs these lines at 5 ns, doesn't.

### SDRAM

`sdram.v`: the module's SDRAM at 100 MHz. Muse Lab's README and schematic give the 256 Mb IS42S16160B (32 MB);
their repository also carries the data sheet of the 512 Mb IS42S16320D (64 MB), which comes in the same 54-ball
package with the same pins and has 1024 columns instead of 512. One set of timings covers both parts at every speed
grade (ISSI data sheets): CAS latency 3, ACTIVE to READ/WRITE 2 clocks, PRECHARGE to ACTIVE 2, ACTIVE to ACTIVE 7,
ACTIVE to PRECHARGE 5 (at most 100 µs), write recovery 2, a refresh every 7.8 µs (8192 per 64 ms). Power-up: 200 µs,
precharge all, eight refreshes, mode register. The column count is the only difference, set by the part fitted.
LiteDRAM would bring LiteX and Migen for what is 250 lines here; its generic SDR PHY and its IS42S16160 and IS42S16320
entries are the reference for the I/O registers, the read latency and the timings.

- **Port:** clients ask for 16-byte blocks, one trace record each, 8 words in consecutive columns. A block is 8 READs
  or WRITEs on consecutive clocks (burst length 1), and the next block in the same row and direction follows without a
  gap, so a run goes at the full 200 MB/s. One row is open at a time; a block in another row closes it and opens
  that one, about 6 clocks. Addresses run {row, bank, column}, so a run through memory goes through all four banks of
  one row number before the next. Reads come back in order. The analyzer needs only runs; random access comes with
  the role that needs it (R3).
- **Refresh:** every 7.6 µs, between blocks; it closes the row.
- **Pins:** every command, address and data bit leaves from a register in its pin's I/O cell, and the read data
  enters one. The data enable can't: one register driving 16 pins doesn't pack. It turns on a clock before the first
  WRITE and off two after the last, which gives it a whole clock of slack. A WRITE waits 7 clocks after a READ, until
  the SDRAM has let go of the data lines.
- **Clock phase:** a READ's data is taken 4 clocks after the READ leaves its register, CAS latency + 1, as LiteDRAM
  does. It is valid at the FPGA from tAC (5.4 ns) after one SDRAM clock edge to tOH (2.7 ns) after the next, and the
  input register needs 0.85 ns setup and 0.98 ns hold (ECP5 −6, PLL clock). With the SDRAM clock 180° late, LiteX's
  setting for this module, the hold margin is the FPGA's clock-to-output less 2.9 ns, and the data sheet gives only
  that time's maximum, 4.1 ns. At 270° the hold margin is the clock-to-output less 0.4 ns and the setup margin at
  least 1.75 ns, while the commands keep 1.5 ns over the SDRAM's 1 ns hold. The bench runs both: 180° fails at the
  fast and typical corners, 270° passes at all three. Bring-up measures the real window (`memtest --sweep`).
- **Test:** `memtest.v`, at power-up and on the host's command. First the address lines one at a time: block 0 and
  each block 2^k, each with its own data, so a line stuck, open or shorted reads back wrong, and so does a column
  count the part doesn't have. Then every block written from a pseudo-random sequence and read back, twice, the
  second time inverted. It reports the blocks wrong, the data lines wrong in them and the first one's address. 0.7 s
  for 32 MB.

### Host link

The iCELink's USB serial port: USART1 of its APM32F103 (PA9, PA10) to FPGA balls A9 (in) and B9 (out), as Muse Lab's
UART demo and LiteX use them. 8N1 at **1 Mbaud**: 100 system clocks a bit, and an exact divider of the APM32's 72 MHz.
Muse Lab's demo runs at 9600 and LiteX at 115200; the iCELink firmware is closed and states no limit, so bring-up
confirms the rate. There's no flow control, so the host asks for everything in blocks and every reply carries its
length and a CRC-32; a bad block is asked for again. Commands are one byte with fixed-size arguments.

## Analyzer (R1)

**It drives only what B16 and B18 need (R1.2).** After the sequence above, the buffers stay pointed in, every enable
stays off, REQ stays low (BPRO/ follows BPRN/ through the gate) and BREQ_N high. INIT/ doesn't reset it (B17): it
records the reset instead.

Three things run at once: a trace of bus cycles and events into SDRAM, statistics that never stop, and the host link.

### Bus cycles (R1.1)

A cycle is one command, MRDC/, MWTC/, IORC/, IOWC/ or INTA/, from its start to its end. Everything is latched at the
last sample with the command still active: the address and BHEN/ are held 50 ns after it (tAH), write data 50 ns
(tDHW), and read data from XACK/ until the command ends (tDXL, tDHR). LOCK/, INH1/ and INH2/ count if seen at any
time during the command. One record is 16 bytes:

| Field | Bits | |
|---|---|---|
| kind | 2 | cycle, event or marker |
| time | 32 | command start, in 10 ns; a marker at each wrap (43 s) |
| command | 3 | MRDC, MWTC, IORC, IOWC, INTA, or two at once |
| address | 24 | A0–A23 |
| BHEN/, LOCK/, INH1/, INH2/ | 4 | |
| data | 16 | DAT0–F |
| XACK/ delay | 16 | command start to XACK/, up to 655 µs |
| command width | 16 | |
| XACK/ release | 8 | command end to XACK/ seen high: tXAH plus the line's rise through 510 Ω |
| flags | 3 | no XACK/; the address or write data changed during the command |

**Events** are records too: one whenever BUSY/, CBRQ/, BPRN/, INIT/, LOCK/, INH1/, INH2/ or an INT line changes, with
all their levels, whether the card itself is holding INIT/, and the time since BCLK/'s last falling edge.
**Markers** note a time wrap, the trigger, and records lost. The host tool sorts everything by time.

### Trigger, filter, buffer (R1.4)

The SDRAM is a ring of 2,097,152 records (32 MB; twice that with the 64 MB part), fed through a 1024-record FIFO in
block RAM that rides out refresh and row changes. If the FIFO ever fills, records are dropped and a marker counts them.
The spec's fastest bus, a cycle every 200 ns (tCMD + tCSEP), is 80 MB/s against the SDRAM's 200 MB/s; 32 MB then holds
0.4 s, and real traffic is slower.

- **Filter:** up to four windows, each a set of commands and an address range; a cycle is kept if any window matches.
  Events on or off. By default, everything.
- **Trigger:** a window plus a data value and mask; INIT/ released; or at once. Once armed, records go into the ring.
  After the trigger it keeps a set number more, then stops. "At once" with the whole ring records until full. Arm with
  "INIT/ released", press RESET, and a boot is traced from its first cycle.

### Statistics (R1.3)

Always running, cleared only by the host. One readout answers O1–O3.

| What | How |
|---|---|
| BCLK/, CCLK/ frequency and duty (O1, B15, R4.3) | 100 MHz clocks over 2²⁰ periods, and the high samples over the same; the shortest and longest single period (ringing shows as a short one) |
| who drives INIT/ (O1) | each assertion's width, and whether the card was holding it |
| serial or parallel priority (O2) | the time BPRN/ spends low (a serial chain leaves it mostly low, a parallel module high), and its edges |
| LOCK/, INH1/, INH2/, INTA/ in use (O3) | counts |
| bus use | the time BUSY/ is low; BUSY/ and CBRQ/ edges |
| cycles | counts per command; cycles with no XACK/; flagged cycles |
| XACK/ times | per command: shortest, longest, mean, a histogram in powers of two |
| XACK/ release, command after XACK/ (tXAH, tCMPH) | shortest and longest |
| BUSY/, CBRQ/, BPRN/ edges after BCLK/ (R1.3, B10) | histograms in 5 ns bins, each direction. The 100 MHz clock is unrelated to BCLK/, so over many edges the bins give the mean well inside 5 ns; the shortest is known to 5 ns, which shows how much of B10's 0 ns hold the real bus uses |
| glitches (B19) | per line |
| records lost | |

### Host tool

`gateware/analyzer/analyzer.py` (Python, pyserial, in the repo's `.venv`):

- `status`;
- `stats`: the table above, with the answers spelt out;
- `arm`: filter, trigger, how many records after it;
- `read`: the trace to a file;
- `list`: a text listing (time, command, address, data, BHEN/, XACK/ delay, and the events between cycles);
- `memtest`: runs `memtest.v` and shows its result; `--sweep` first steps the SDRAM clock's phase through a whole
  period (the PLL's dynamic phase shift, 7.5° a step) and shows where the test passes, for the build to take the
  middle.

The RGB LED is blue during the memory test at power-up, red if it failed, then shows running, armed and stopped.

## Verification

### Bench (V1)

cocotb 2.1 on Icarus, at three corners (every chip at its fastest, typical and slowest data-sheet delays). The bus
models and spec checkers come from the card's earlier microcontroller design.

- **Carrier:** `carrier.v` is generated from the schematic's netlist (`kicad-cli sch export netlist`), so the bench
  wires the parts exactly as the board does. `parts.v` models each chip with its TI delays, bus-hold and the pulls.
- **Bus:** BCLK/ and CCLK/ sources; masters arbitrating like 8289s, serial or parallel; masters running cycles with
  every edge placed where the spec allows (earliest, latest or random); a memory board and an I/O board; the spec
  checkers on every line.
- **Module:** `is42s16.v`, the SDRAM with ISSI's timing: every command checked against the ones before it, every
  input's setup and hold at the edge that takes it, the power-up sequence and the refresh interval, and read data
  driven only within its window, X outside. The ECP5's I/O registers with its clock-to-output, setup and hold (X on a
  miss); the PLL and the input DDR registers; the host tool's protocol code on the serial pins.
- **SDRAM alone** (`tb_sdram.v`): random traffic through `sdram.v`: runs in a row either way, writes behind reads
  still coming back, a read straight after a write to the same block, row and bank changes, refreshes while idle,
  mid-run and at each clock around a row opening; every read checked against what was written.
- **Checks:**
  - every cycle the masters ran is in the trace, every field right and times within a sample;
  - the statistics match what the bench made: BCLK/ period and duty, priority, edge histograms;
  - the card never drives anything (every enable off, MASTER and DAT_DIR low, REQ low, BREQ_N high);
  - power-up order: the '595 cleared before BUF_OE_N goes low, INIT_EN released last;
  - the SDRAM: the memory test passes, no command or input out of time, its data lines never driven from both ends;
  - a lost-records marker when the FIFO is forced full.

### Timing (V2)

nextpnr: the 100 MHz domain closes at −6; BCLK/, BUSY/, CBRQ/ and BPRN/ land in their input DDR registers, and
the SDRAM's 36 registers (clock, commands, address, data out and in) in their I/O cells. For
the roles, the three arbitration registers sit in their I/O cells with the zero-hold delay and the inverted clock.

### Bring-up (V3, V5)

1. **Module alone, on USB:** the LED goes blue for the memory test, then green; identify; `memtest --sweep`, which
   measures the SDRAM clock's phase window; and the readout rate, which settles the baud rate.
2. **Carrier on the bench, 5 V, no backplane** (V3, with a scope): nothing driven; BPRO/ follows BPRN/ driven by hand;
   INIT/ held until the FPGA releases it.
3. **In the NRM** (V5): statistics first (O1–O3, the edges after BCLK/), then traces: a boot from RESET, and the real
   215's wake-up writes and its DMA to the WUB, CCB, CIB and IOPB (`roles.md`).
