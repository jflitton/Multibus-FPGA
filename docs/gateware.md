# Multibus-FPGA: gateware

**Status: reviewed 2026-11-25; RTL in progress.** What runs in the FPGA, starting with the bus analyzer (R1), the first bitstream. The
parts every role shares come first; the 215 (R2) has its own section after the analyzer's. Requirement IDs are in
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
| `gateware/module-pins.csv` | the module's own pins: 25 MHz clock, RGB LED, iCELink serial, SDRAM (from Muse Lab's v1.3 schematic and demo constraints, which match LiteX's platform file for the module); microSD (from LiteX's platform file; none of its six balls is a carrier pin, and a card answers on CLK, CMD, DAT0 and DAT3: `sdtest`) |
| `gateware/i215/` | the 215 role: its top level, the host protocol and the operation log (215); with it, the CSU role (CSU) |
| `gateware/stub_215/`, `gateware/stub_mem/` | build checks of the 215's and the CSU's pin use (Verification, Role stubs) |
| `gateware/sdtest/` | the microSD's pins on the module: a card's reset command (CMD0) in SPI mode every half second, its answer on the LED and the serial port (Bring-up) |
| `gateware/pins.py` | writes the constraint file from both CSVs, so a pin swap in `fpga-pins.csv` reaches every build |
| `gateware/build.sh` | synthesis, place and route, timing report, bitstream, for one top level and its parameters (`build.sh i215 CSU=1`); fails on a signal with two drivers or any nextpnr warning |

### Clock

The module's 25 MHz oscillator (P6) feeds one of the LFE5U-25F's two PLLs, its VCO at 600 MHz: **100 MHz for
everything**, and a second 100 MHz output, 262.5° later, that clocks the SDRAM through an output DDR register (SDRAM,
below, has why 262.5°). That phase is one number, `SDRAM_PHASE` in `analyzer_top.v`, in steps of 7.5° (35), and the
host can move it later a step at a time while the card runs (the PLL's dynamic phase shift, FPGA-TN-02200 §18.4.1:
1/8 of a VCO cycle a step, only ever later, which Lattice says is glitch-free; 48 steps make a turn). Timestamps count system clocks, 10 ns each. BCLK/ is a clock only for a master's arbitration sampler and arbiter; everywhere else BCLK/ and CCLK/ are sampled like any
other line.

### Pins and safe state (B16, B18)

`card_io.v` takes every bus line the FPGA receives and turns the bus's active-low levels into active-high signals,
in this one place, and brings the card up. The bus drivers are each top level's: the analyzer ties them off, a role
drives them. The carrier outputs are LVCMOS33, slow slew, 4 mA, as `hardware/fpga-check` builds them: the heaviest load is a 1 kΩ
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
cells, every 5 ns, for the arbitration timing (R1.3). A control line's new level counts once two samples in a row have
it (three of the 5 ns samples): anything held 20 ns counts, as it must, since XACK/ can be low for no longer (tCMPH,
with tXAH 0), and anything under 10 ns doesn't. A change that doesn't hold is a glitch: dropped, and counted (slow
edges through the LVTH thresholds). The address and data are delayed to match, so they line up with the commands to
the sample. INT0–7/ come in through the '165, one frame
every 0.9 µs (8 clocks at 10 MHz and the strobe), and count after 2 frames.

### Arbitration sampler (B10)

BPRN/, BUSY/ and CBRQ/ are registered in their I/O cells on BCLK/'s falling edge, through the ECP5's zero-hold input
delay (`DELAYG`, `SCLK_ZEROHOLD`): what an 8289 does inside. Written as a falling-edge register marked
`syn_useioff`, nextpnr puts it in the I/O cell with the clock inverted there and BCLK/ on its dedicated route, with no
logic in the clock path (checked 2026-11-25; an inverter written outside the register puts a LUT in the clock path).
A pin with this register feeds nothing else: nextpnr can't also route it, delayed or not, to the fabric. So the
roles have it, and the analyzer, which needs these lines at 5 ns, doesn't (`bus_in.v`'s ARB_DDR 0 hands a master's
three pins over). `rtl/arbiter.v`, first written for `stub_215`, is the roles' copy: BREQ_N, REQ and CBRQ_EN move from I/O-cell
registers on the same edge, so each follows it by the I/O register's clock-to-out (B11). The bus is taken on what that
edge sampled, as an 8289 takes it, and BUSY_EN moves from an I/O-cell register on BCLK/'s rising edge, half a period
later: 52 ns on the NRM, so BUSY/ is down about 70 ns after the edge (B11's limit) and well before the next edge's
25 ns setup. Until 2026-12-03 BUSY_EN moved at the next falling edge, deciding on samples a period old: a
higher-priority master that asked at the edge between saw BUSY/ still high and took the bus as well (found by the CSU
bench). The arbiter also gives the role `asked`, another master's CBRQ/ (its own left out) or BPRN/ high, in the
system clock: with ARB_DDR 0 nothing else sees those pins, and the role holding the bus between cycles lets go on it
(B13).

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
  one row number before the next. Reads come back in order. The analyzer needs only runs. The CSU (R3) reads and
  writes single words a block at a time: BYTE_EN adds a write enable per byte of a block, each WRITE's DQM its word's
  two bits inverted, from I/O registers with the command (the analyzer's build keeps DQM in the fabric, as before).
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
  fast and typical corners, 270° passes at all three. The bench's sweep finds the test passing from 255° to 352.5°
  at the fast corner, 187.5° to 352.5° at the typical and 142.5° to 330° at the slow: 270° is 15° inside the fast
  edge, whose ECP5 clock-to-output (1.0 ns) is a guess, Lattice giving no minimum. On the module (2026-11-25, bench,
  room temperature, `memtest --sweep`) the test passes from 165° to 0°, 27 steps, wider at both ends than the
  typical corner's run. The build uses its middle, **262.5°** (`SDRAM_PHASE` 35), 97.5° (2.7 ns) from either edge;
  in the bench that is one step inside the fast corner's guessed edge, and it passes at all three corners.
- **Reinit:** the power-up sequence again without its 200 µs wait (precharge all, eight refreshes, the mode
  register), once the block being issued, the reads coming back, tRAS and write recovery are done. A memory test from
  the host starts with it, so an SDRAM that took a garbled command while its clock was at a bad phase starts clean.
- **Test:** `memtest.v`, at power-up and on the host's command (after a reinit, over as many blocks as the host
  asks). First the address lines one at a time: block 0 and each block 2^k, each with its own data, so a line stuck,
  open or shorted reads back wrong, and so does a column count the part doesn't have. Then every block written from a
  pseudo-random sequence and read back, twice, the second time inverted. It reports the blocks wrong, the data lines
  wrong in them and the first one's address. 0.7 s for 32 MB.

### Host link

The iCELink's USB serial port: USART1 of its APM32F103 (PA9, PA10) to FPGA balls A9 (in, pulled up) and B9 (out), as
Muse Lab's UART demo and LiteX use them. 8N1 at **1 Mbaud**: 100 system clocks a bit, and an exact divider of the
APM32's 72 MHz. Muse Lab's demo runs at 9600 and LiteX at 115200; the iCELink firmware is closed and states no limit,
so bring-up confirmed the rate (2026-11-25): 450 replies, 1.8 MB, with no retries. `uart.v` takes a start bit once it's still low half a bit on, each bit at its middle
(the bench passes it at ±3 %), and drops a byte whose stop bit is low.

There's no flow control, so the host asks for everything in blocks of at most 4 KB, one at a time, and waits for each
reply (`link.v`):

- **Command:** one byte, its arguments (a fixed number of bytes for each, little-endian), and the CRC-32 of both
  (zlib's). Commands carry a CRC too, so a garbled ARM can't change what the trace keeps, and noise from the iCELink
  while it boots can't act.
- **Reply:** the command byte, a status byte, the payload's length (2 bytes), the payload, and the CRC-32 of all of
  those. Status 0 is done; 1 (the command's CRC was wrong) and 2 (unknown command) mean it was garbled, and the host
  sends it again; 3 (the memory test has the SDRAM) and 4 (count too large) are refusals.
- **Snapshot:** a reply is gathered in a 4 KB block RAM before any of it goes out, so a statistics readout's words are
  read on consecutive clocks, and a 48-bit count's two halves or BCLK/'s total and its low part can't tear.
- **Resync:** a command that stops for 64 byte times (0.64 ms) is dropped with no reply. An unknown command byte is
  answered once the line has been quiet that long, so the bytes after it aren't taken for commands. Bytes arriving
  while a command runs or its reply goes out are dropped. The host, on any bad or missing reply, waits for 20 ms of
  quiet and asks again; a command that changes something (the phase step, the memory test) is checked against the
  status first, so a lost reply doesn't make it happen twice.

## Analyzer (R1)

**It drives only what B16 and B18 need (R1.2).** After the sequence above, the buffers stay pointed in, every enable
stays off, REQ stays low (BPRO/ follows BPRN/ through the gate) and BREQ_N high. INIT/ doesn't reset it (B17): it
records the reset instead.

Three things run at once: a trace of bus cycles and events into SDRAM, statistics that never stop, and the host link.

### Bus cycles (R1.1)

A cycle is one command, MRDC/, MWTC/, IORC/, IOWC/ or INTA/, from its start to its end. The address, BHEN/ and write
data are latched at the last sample with the command still active: they're held 50 ns after it (tAH, tDHW). Read data
is latched at the sample after the first with XACK/ low, or the last if the command ends first: the spec lets it
appear as late as XACK/ and go as soon as the command ends, at least 20 ns later (tDXL, tCMPH, tDHR), and that sample
is the furthest from both ends that can be known when it's taken. LOCK/, INH1/ and INH2/ count if seen at any time
during the command. One record is 16 bytes (the bit positions are in `cycles.v`, `events.v` and `capture.v`).

A command line held low for 1 ms is **stuck**: no board drives it and nothing pulls it up, so the receiver's bus-hold
keeps it low (INTA/, on a bus where no board uses bus-vectored interrupts). It leaves cycle
detection until it goes high again, and the cycle it held open is dropped. Without that, one stuck line holds a
single cycle open for ever and nothing is recorded. The status shows the commands low now and the stuck ones.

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

A record waits for XACK/'s release, up to 2.55 µs or the next command, so records are in the order cycles end.

**Events** are records too: one whenever BUSY/, CBRQ/, BPRN/, INIT/, LOCK/, INH1/, INH2/ or an INT line changes, with
all their levels, which changed, whether the card itself is holding INIT/, and the time since BCLK/'s last falling
edge in 5 ns samples (to the earliest first sample among the lines that changed). **Markers** note the start, a time
wrap, the trigger, and records lost (how many, from when); each carries the number of wraps so far. Markers are never
lost: they wait for room in the FIFO. The host tool sorts everything by time.

### Trigger, filter, buffer (R1.4)

The SDRAM is a ring of 2,097,152 records (32 MB; twice that with the 64 MB part), fed through a 1024-record FIFO in
block RAM that rides out refresh and row changes. If the FIFO ever fills, records are dropped and a marker counts them.
The spec's fastest bus, a cycle every 200 ns (tCMD + tCSEP), is 80 MB/s against the SDRAM's 200 MB/s; 32 MB then holds
0.4 s, and real traffic is slower.

- **Filter:** up to four windows, each a set of commands and an address range; a cycle is kept if any window matches.
  Events on or off. By default, everything. The statistics see every cycle either way.
- **Trigger:** a window plus a data value and mask (on the data lines as recorded); INIT/ released; or at once. Once
  armed, records go into the ring. From the trigger on it keeps a set number more, counting the cycle that triggered
  it (always kept) or INIT/'s release event, then stops. "At once" with the whole ring records until full. Arm with
  "INIT/ released", press RESET, and a boot is traced from its first cycle. At power-up, once the memory test passes,
  it arms "at once" with the whole ring; after that, only the host arms it. ARM stops a trace that's running and
  waits for it to drain first. `filter.v` has the 48 bytes ARM sends.

### Statistics (R1.3)

Always running, cleared only by the host. One readout answers O1–O3.

| What | How |
|---|---|
| BCLK/, CCLK/ frequency and duty (O1, B15, R4.3) | 5 ns samples over 2²⁰ periods (CCLK/'s 10 ns apart), and the low ones over the same; the shortest and longest single period (ringing shows as a short one) |
| who drives INIT/ (O1) | assertions, and how many the card was holding; the last one's width, the shortest and the longest |
| serial or parallel priority (O2) | the time BPRN/ spends low (a serial chain leaves it mostly low, a parallel module high), and its edges |
| LOCK/, INH1/, INH2/, INTA/ in use (O3) | counts |
| bus use | the time BUSY/ is low; BUSY/ and CBRQ/ edges |
| cycles | counts per command; cycles with no XACK/; flagged cycles |
| XACK/ times | per command: shortest, longest, mean, a histogram in powers of two |
| XACK/ release, command after XACK/ (tXAH, tCMPH) | shortest and longest |
| BUSY/, CBRQ/, BPRN/ edges after BCLK/ (R1.3, B10) | histograms in 5 ns bins, each direction. The 100 MHz clock is unrelated to BCLK/, so over many edges the bins give the mean well inside 5 ns; the shortest is known to 5 ns, which shows how much of B10's 0 ns hold the real bus uses |
| glitches (B19) | per line |
| records lost | |

Counts, times and extremes are registers; the host reads them as words (`stats.v` has the map). The histograms are
36-bit counts in a block RAM each, XACK/ and the three lines apart: each takes a count every 30 ns with one more
waiting, faster than the spec lets any of these lines change, and counts what it misses.

### Host tool

`gateware/analyzer/analyzer.py` (Python, pyserial, in the repo's `.venv`). Its port is `--port`, `$ANALYZER_PORT`, or
the only USB modem port there is. The protocol functions in it are the ones the bench runs against the RTL.

- `status`: the trace's state and records, the filter and trigger, the memory test's last result, the SDRAM clock's
  phase, the commands low now and the stuck ones;
- `stats`: the table above, with the answers to O1–O3 spelt out; `clear` zeroes it;
- `arm`: up to four windows (`--window mr,mw:C0000-FFFFF`), `--no-events`, the trigger (`--trigger at-once`, `init`,
  or a window with data, `iw:30=5A/FF`) and `--post`, how many records from the trigger on (by default the whole
  ring); `stop`;
- `read FILE`: stops a running trace (so the file ends where the ring does) and reads it, oldest first, 16 bytes a
  record, 256 to a request: 6,200 records a second on the module, so a full 32 MB ring takes 5¾ minutes;
- `list FILE`: a text listing in time order, times from the trigger (time, command, address, BHEN/, data, XACK/ delay,
  width and release, and the events and markers between cycles). Each record's wraps of the 32-bit time come from the
  markers' counts;
- `memtest`: runs `memtest.v` over the whole part and shows its result; `--sweep` runs it at each of the 48 phases of
  the SDRAM's clock, a turn of 7.5° steps, shows where it passes, moves to the middle of the longest run of passes,
  tests there, and prints the `SDRAM_PHASE` to build in. About a second a phase. The trace is left idle.

The RGB LED is blue during a memory test, red if the last one failed; then yellow while armed, green while
recording after the trigger, cyan once stopped; dark while idle after a test the host ran.

## 215 (R2)

**Status: runs iNDX in the NRM, 2026-12-03: booted from a raw card, then from `HD0 iNDX boot.img` on a FAT32 card,
with the power-up test's units 1–3 NOT INSTALLED as on the real 215, and a file written from AEdit read back after a
reset. With WD1 added to iNDX's configuration, `FORMAT WD1 SCRATCH` formatted a zero-filled `HD1 scratch.img` to
FORMAT COMPLETE.** A command-level 215B, as S4 asks: a state machine, no 8089. It answers the wake-up port, runs the
host protocol in the 215B firmware's order, and carries out the functions the power-up test, the boot ROM and iNDX
issue (R2.4) on disk images on the module's microSD (C1). Its
spec is the command-level 215 in the NRM's MAME model, which boots iNDX making the same operations, in the same order,
as the real 215B ROM does there. Its error paths are checked against the 215B's own firmware (disassembled 2026-12-03;
addresses below are in it) and the 215 manual. The real 215's trace (analyzer, 2026-12-02) set how it transfers and how
quickly it must answer. `gateware/build.sh i215` builds it.

| File | What |
|---|---|
| `i215/i215_top.v` | the pins (`card_io.v`), the wake-up port, the INT line, the LEDs and the settings (R2.7) |
| `i215/i215_ctl.v` | the host protocol and the functions, with a 4 KB buffer: one sector, and the board's 2 KB RAM |
| `i215/fat_scan.v` | the images on the microSD, each time a card starts: `HD0*.img`–`HD3*.img` on FAT32, or a raw card |
| `i215/oplog.v` | a line per operation, and per image found, on the serial port |
| `i215/csu.v`, `i215/bm_route.v` | the CSU role beside it (CSU), and the router sending the 215's transfers into the CSU's map to it instead of the bus |
| `rtl/mb_master.v` | bus-master cycles, one at a time, through `rtl/arbiter.v` (B10) |
| `rtl/sd_spi.v` | the microSD in SPI mode: single-block reads and writes |

### Wake-up port (R2.1, R2.2)

An I/O write to 2063h, from the CPIO's 8088 (the byte on DAT0–7) or the SPU's 8086 (an odd byte on DAT8–F, BHEN/
low), answered at once: XACK/ is released straight from IOWC/ (B8). 02h resets the controller and holds it; 00h lets it
go; 01h is a channel attention. Every write clears the INT line. The first attention after a reset reads the WUB (its
bus-width byte and the CCB pointer) and clears the CCB's busy byte; each later one starts an operation.

### An operation (R2.3)

In the firmware's order:

1. The WUB's CCB pointer; the CCB's busy byte set FFh, and channel 2's busy byte 00h if the last operation set it;
   the CCB's CIB pointer, the CIB's IOPB pointer.
2. The IOPB's fields: device, unit, function, modifier, cylinder, head, sector, buffer, count.
3. The function (below), then the actual count into the IOPB.
4. The CIB's status semaphore, read until it's 00h: every 100 µs, with the bus let go between.
5. The status; the semaphore FFh; the CCB's busy byte 00h; channel 2's busy byte FFh. Then the INT line (W19) low
   until the next wake-up write, unless modifier bit 0 is set.

| Function | What it does |
|---|---|
| 00 Initialize | Reads the 8-byte drive table. With cylinders, it looks for the drive, and a unit with no image is not ready (C1h with the unit, hard error E), as the firmware posts it (0297h): the power-up test's first round, which then prints NOT INSTALLED. A table of zeros passes any unit without looking: the boot ROM and iNDX send units 1–3 zeros. A table with cylinders, heads (fixed plus removable) and sectors sets the unit's geometry. Actual count CFCE7B45h for unit 0 (`& 3 == 1`, the 215B's mark, R2.5), 8 for the others, either way. About 20 µs: iNDX polls for only 50 µs before falling back to 1.74 s. |
| 01 Transfer Status | 12 bytes, as the manual's Table 3-1: the last error's hard-error word, the soft-error byte, then the failed operation's cylinder, head and sector twice (desired and actual), and retries. |
| 02 Format | Every sector of the track gets the buffer's 4-byte pattern (its bytes 1–4), as the firmware fills its sector buffer (0474h); the track type and interleave don't matter on an image, so there are no alternate tracks. Not ready with no image; invalid address past the cylinders or heads (the sector field isn't used). iNDX's FORMAT formats every track (cylinders 0–524), then reads cylinders 0–512 back for the pattern. |
| 04 Read, 06 Write | A unit's image, a sector at a time through the buffer; a short last sector is written out with zeros. A unit with no image: not ready. Past the geometry (R2.6) or the image's end: invalid address. |
| 0E Buffer I/O | The board's 2 KB RAM, 4000–47FFh: the cylinder field is the board address; head FFh into the board, 00h out. |
| 0F Diagnostic | Done at once. |
| others | Invalid command, as the firmware's 00B9h. The NRM issues none of them in a boot (`roles.md`). |

Status: bit 0 done, bits 4–5 the unit; an error adds bit 7 (summary) and bit 6 (hard), so every error here posts C1h
with the unit (the firmware's 00E4h). Hard-error bits (Transfer Status bytes 0–1, the manual's Table 3-2): B invalid
command, C sector not found (a microSD block that failed), D invalid address, E not ready; a unit byte with bits
outside 13h gets D and E (the firmware's 0059h). A Read takes about 320 µs a sector in the bench; the 215B takes 70 µs
plus 652 µs a sector.

### Bus master (B6, B7, R2.8)

`mb_master.v` asks the arbiter for the bus. It waits 80 ns after taking BUSY/ (R2.8), sets MASTER, and drives the A
sides a clock later. Each cycle: address, BHEN/ and write data 60 ns before the command; the command until a clock
after XACK/ and at least 110 ns; 60 ns after it; XACK/ seen high and 100 ns before the next command; no XACK/ in 1 ms ends the cycle (B7).

Transfers are made as the real 215 makes them: a word at an even address with BHEN/ low; a byte, even or odd, on
DAT0–7 with BHEN/ high; a word at an odd address as two bytes. Between the cycles of a run it keeps the bus until
another master asks for it: CBRQ/ (W18, any request) or BPRN/ high, through the arbiter's `asked` (before 2026-12-03 it
saw neither and kept the bus for a whole run). It lets go while it waits on the semaphore or the microSD.

### microSD (C1)

SPI mode, SDSC or SDHC: CMD0, CMD8, ACMD41, CMD58 (block or byte addresses), CMD16 (512 bytes), then CMD17 and CMD24
for one block each. 400 kHz to start, 25 MHz after; MISO is taken at SCLK's falling edge. With no card it tries again
every 0.5 s, and the LED stays red.

Each time a card starts, `fat_scan.v` finds its images before any operation runs; from power-up, operations wait for
that first scan, or 2 s with no card (`SD_HOLD`).

- **FAT32:** the files `HD0*.img` to `HD3*.img` in the root directory are units 0–3, so the rest of the name can
  say what the image is: `HD0 iNDX boot.img`. The match is on the 8.3 name FAT keeps beside the long one
  (`HD0IND~1.IMG`), any case; macOS's `._` files don't match. The card's first partition (type 0Bh or 0Ch) is
  used, or the whole card if it has no partition table.
- **One run of clusters:** the 215 reads a file straight off the card, so a fragmented one isn't used (FRAG in the
  log). A file copied onto a freshly formatted card is one run.
- **One file a unit:** the first in the directory is used; a second is logged DUP.
- **Raw:** a card whose block 0 doesn't end in 55AAh is one image, unit 0, from block 0. The NRM's image ends in
  51D5h, so a card made with `dd` still works.

In an image, block = (cylinder × heads + head) × sectors + sector, with 525 × 5 × 23 (`Wini_P35`) until an
Initialize's table sets a unit's geometry. That's 60,375 blocks (30.9 MB). The file's size bounds the unit. Writes go
into the file, so keep a copy. To make a card from the emulator's CHD of the recovered Priam image:

1. `chdman extractraw -i wini0.chd -o "HD0 iNDX boot.img"` (30,912,000 bytes)
2. `diskutil list`: note the card's disk number, N
3. `diskutil eraseDisk FAT32 MULTIBUS MBRFormat /dev/diskN`
4. `cp "HD0 iNDX boot.img" /Volumes/MULTIBUS/`
5. `diskutil eject /dev/diskN`

### Serial log

1 Mbaud on the iCELink's port. Up to 16 lines wait their turn; more are dropped.

When a card starts, a line per image: the unit, the long name's first 13 characters, the size in blocks (hex), and
OK (used), FRAG (fragmented), DUP (a second file for the unit), EMPT (empty) or RAW (a raw card). A card with
neither gets `SD`, then FAT? (not FAT32) or ERR (a read failed):

```
HD0 HD0 iNDX boot 0000EBD7 OK
```

Then a line per operation, in hex: unit, function, modifier, cylinder, head, sector, buffer address, count (low 16
bits), status, actual count (low 24 bits). An Initialize of unit 0:

```
0 00 0001 0000 00 00 20BD9 0000 01 CE7B45
```

### Settings (R2.7)

Parameters of `i215_top.v`, fixed at build time until C2 is decided:

- WUA 2063h; the port decoded from all 16 address bits (S2-2);
- INT2 (W19);
- a 16-bit data bus (S2-1);
- release on any request (W18), with CBRQ/ driven (W23);
- each unit's geometry until an Initialize sets it: 525 × 5 × 23 (`i215_ctl.v`).

LEDs: red until the card is ready and the microSD has started; then green, and blue while it holds the bus.

## CSU (R3)

**Status: on the bench, 2026-12-03.** The NRM's Central Storage Unit, in the 215 role's bitstream: 512 KB in the
module's SDRAM behind the board's page map, and its 8741 as the CPIO's ROMs use it (the power-up test's 0951–0A67,
the boot ROM's F800:07D7–08C2; nothing else uses its ports) and as the real board answered on the analyzer
(2026-12-03). `CSU` on `i215_top` picks it: 0 none (an NRM with its CSU; the default), 1 the NRM's (`build.sh i215
CSU=1`, for an NRM without its CSU), 2 a test beside the real one (port 90h, 64 KB at E0000–EFFFF).

- **Map:** 128 pages of 8 KB over the 1 MB bus, each unmapped or on one of 64 physical pages. After INIT/: bus pages
  30h–6Fh on physical pages 0–3Fh, 60000–DFFFF, as the real board answers before the ROMs program it. A20–A23 aren't
  decoded (the NRM doesn't drive them, and the boot ROM programs all 16 megabytes alike).
- **8741** (status and command at 60h, result and parameter at 61h): status bit 0 low = a result waiting, bit 1 high
  = it takes a byte, bit 2 high = ready for a command, bit 3 low = the last byte written was a command, bits 4–7
  high; idle FFh, F3h after 88h, FBh after each parameter, as traced. 00h drops any parameters owed and the result;
  0Dh gives the result 08h (the power-up test's PASSED); 88h with five parameters (megabyte, first bus page, count,
  0 map / 1 unmap, first physical page) is the boot ROM's map change, applied a page a clock, bits 1–2 low for that
  microsecond. The boot ROM's 16 pairs leave 30000–3FFFF on physical pages 38h–3Fh and D0000–DFFFF unmapped
  (confirmed on the real board).
- **Memory cycles:** on a mapped page with no INH1/ or INH2/: one SDRAM block, the word picked or the bytes written
  (byte steering, B9: an 8-bit master's odd byte on DAT0–7), then XACK/; a write's XACK/ when the SDRAM takes the
  block, which keeps order. About 300 ns (the real board: 490). I/O cycles answer three clocks after they're seen.
  XACK/, DAT_DIR and the data drive drop straight from the command and inhibit pins, as `stub_mem`'s.
- **The 215's transfers** into the map go to the CSU directly (`bm_route.v`), with no bus cycle; a word at an odd
  address goes as two bytes, each routed by its own page, so a buffer running from 3FFFF into the SPU's 40000 splits
  right. The bus slave goes first at the SDRAM.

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
  miss); the PLL, with its dynamic phase steps, and the input DDR registers; the host tool's protocol code
  (`analyzer.py`'s) on the serial pins, at 25 Mbaud to keep the bench quick (`tb_uart.v` runs `uart.v` at 1 Mbaud,
  with the host 3 % slow and fast, noise and a low stop bit).
- **Statistics:** read through `stats.v`'s port and checked against what the bench made (BCLK/ and CCLK/ periods and
  duty, time each line was low, INIT/) and what the trace holds (every count, extreme, sum and histogram bin); the
  clocks are measured over 2¹⁰ periods there.
- **SDRAM alone** (`tb_sdram.v`): random traffic through `sdram.v`: runs in a row either way, writes behind reads
  still coming back, a read straight after a write to the same block, row and bank changes, refreshes while idle,
  mid-run and at each clock around a row opening, reinits straight after blocks; every read checked against what was
  written.
- **215** (`bench_215.py`: `tb_card.v` built with ROLE_215): the host writing the wake-up port as the CPIO and as
  the SPU, a memory board holding the blocks and buffers, and a microSD in SPI mode (SDHC). The checks follow the
  MAME model and the real 215's trace:
  - the first attention;
  - Initialize of units 0–3, each within 50 µs with the 215B's actual count: units 1–3 not ready with a table, and
    passed with a table of zeros;
  - Diagnostic's INT, and the wake-up write that clears it;
  - the status semaphore wait;
  - hard errors (not ready, invalid address, invalid command, a bad unit byte), each with Transfer Status's layout
    and bits after it;
  - a unit with no drive;
  - Read across a track into an odd address, and Write with a short sector, both read back byte for byte;
  - a FAT32 card: images found in the root directory's second cluster, past a volume label, a deleted entry, a
    directory, macOS's `._` file and a text file; a second image for a unit and a fragmented one, each logged and
    not used; each unit reading its own file, Write landing in it, the file's end an invalid address; Initialize's
    table setting a unit's geometry; Format filling one track with the pattern and nothing else;
  - Buffer I/O in and out;
  - the serial log's lines;
  - the CSU (built with CSU 1, the memory board below 30000 and at 40000–5FFFF): the 8741 idle, the power-up test's
    00h and 0Dh with the result to 8- and 16-bit masters; bytes and words through the power-on map for both kinds of
    master, and nothing answering outside it; the boot ROM's map change polled as it polls, each status as traced,
    after which 30000 holds what was written at D0000 and D0000 doesn't answer; the 215 reading into the CSU across
    3FFFF into the bus board, reading wholly into it and writing from it while the host reads the CSU meanwhile; INIT/
    bringing back the power-on map with the data kept; XACK/ under 1 µs; the SDRAM model's rules kept.
- **Checks:**
  - every cycle the masters ran is in the trace, every field right and times within a sample; every edge of the
    event lines is an event, with BUSY/, CBRQ/ and BPRN/'s place after BCLK/ to a sample; cycles that break the rules
    (two commands, the address or data moving, the address settling 4 ns before the command and changing 4 ns after
    it) recorded as they should be, and glitches not at all;
  - the statistics match what the bench made and the trace: BCLK/ and CCLK/ period and duty, time low, cycle counts
    and XACK/ times, edge histograms, glitches;
  - the card never drives anything (every enable off, MASTER and DAT_DIR low, REQ low, BREQ_N high);
  - power-up order: the '595 cleared before BUF_OE_N goes low, INIT_EN released last;
  - the SDRAM: the memory test passes, no command or input out of time, its data lines never driven from both ends;
  - a lost-records marker when the FIFO is forced full;
  - the host link: the status; the statistics word for word against `stats.v`'s port (registers, both kinds of
    histogram, a whole 4 KB reply); the trace word for word against what went to the SDRAM, also from past the ring's
    end; a wrong CRC, an unknown command and a command cut short; counts too large; clear;
  - ARM: filter windows and a data trigger, then INIT/ released, each time exactly the matching records and the set
    number from the trigger on; STOP; the LED's colours;
  - the memory test from the host (the trace forgotten, the SDRAM's rules kept, commands that need the SDRAM refused
    meanwhile), and the sweep: at each of the 48 phases, the passes one run that includes the built phase, the clock back where
    it started, and the test passing there again with no timing missed;
  - a stuck INTA/: low but not stuck at first, stuck after the (shortened) limit, its open cycle dropped, every other
    command's cycles recorded and counted meanwhile, and a command like the rest once high again.

### Timing (V2)

nextpnr: the 100 MHz domain closes at −6 (108–120 MHz over five seeds with the host link, 2026-11-25); BCLK/, BUSY/,
CBRQ/ and BPRN/ land in their input DDR registers, and the SDRAM's 36 registers (clock, commands, address, data out and in) in their I/O
cells. For
the roles (Role stubs, below), the three arbitration inputs and four outputs sit in their I/O cells, the inputs with the
zero-hold delay, all clocked from BCLK/'s dedicated route: inverted in the cell, except BUSY_EN's, on the rising edge.
The 215 role closes at 104 MHz in 4,762 LUTs (19 %) and 4 block RAMs (2026-12-03, with the FAT32 scan and Format).
With the CSU (CSU 1) it closes at 100.7–103.9 MHz over six seeds in about 5,700 LUTs (23 %), the SDRAM's registers in
their I/O cells as the analyzer's. It got there by taking long compares and wide enables out of the 100 MHz paths
(the CSU's address decode a clock early, `fat_scan`'s last-sector and power-up waits as flags, the SDRAM's row match
made as a block comes in, `mb_master` ending a command a clock after XACK/, a registered `stop`); the paths left are
spread through the 215's control logic, so another change may land a build short: `SEED=n gateware/build.sh ...`
places it again.

### Role stubs (pinout)

Two build checks, not roles, made before ordering the boards (2026-11-25), so the pin map is tried the way the 215
(R2) and the CSU (R3) will use it. `gateware/build.sh stub_215` and `stub_mem` build them; neither is for a working
system.

- **`stub_215`:** answers a write to its wake-up port (2063h), takes the bus through `arbiter.v` (R2.7's two release
  modes), reads the word at the wake-up block, passes it out and back over the module's microSD pins at 25 MHz,
  writes it to the next word, and pulls INT2 through the '595. It drives XA, XB and XD as a master: MASTER, then the
  A sides a clock later; DAT_DIR, then the data; the other way round to let go, so the FPGA and a transceiver never
  drive the same pin.
- **`stub_mem`:** answers reads and writes in an 8 KB window of block RAM at 60000h, and reads of the 8741's ports
  60h and 61h, with byte steering for 8- and 16-bit masters (B9) and INH1/, INH2/ honoured (R3.3): DAT_DIR, the data
  and XACK/ a clock apart, and all three released straight from the command and INH pins (B8).
- **Result:** every carrier pin and the microSD's six place, with no warnings. Over five seeds the system clock
  closes at 117–129 MHz (CSU) and 121–141 MHz (215), and the 215's BCLK/ logic at 78–118 MHz against BCLK/'s 10 MHz.
  The CSU's release path, command pin to XACK_EN and DAT_DIR, is 9.7–10.8 ns inside the FPGA: about 15 ns with the
  pad buffers, as `signals.md` estimated.

### Bring-up (V3, V5)

1. **Module alone, on USB:** the LED goes blue for the memory test, then green; identify; `memtest --sweep`, which
   measures the SDRAM clock's phase window; and the readout rate, which settles the baud rate. Done 2026-11-25:
   1 Mbaud holds, the window is 165°–0°, 6,200 records a second. With a card in, `sdtest` gets R1 01h (idle) to CMD0 on
   every try, so CLK, CMD, DAT0 and DAT3 are on the balls LiteX gives; DAT1 and DAT2 wait for the 4-bit mode (S4).
2. **Carrier on the bench, 5 V, no backplane** (V3, with a scope): nothing driven; BPRO/ follows BPRN/ driven by hand;
   INIT/ held until the FPGA releases it.
3. **In the NRM** (V5): statistics first (O1–O3, the edges after BCLK/), then traces: a boot from RESET, and the real
   215's wake-up writes and its DMA to the WUB, CCB, CIB and IOPB (`roles.md`).
4. **As the 215 in the NRM:** the real 215 out, and the card in its slot (both answer 2063h; slot 12 saw BPRN/
   always high); the image on the microSD (215, microSD); the serial log open. Expected, in order: the power-up
   test's 215 test (Diagnostic, Initialize of units 0–3 twice, Buffer I/O in and out), then the boot ROM's
   Initialize and Reads, then iNDX.
