# Gateware

What runs in the FPGA. The parts every role shares come first, then each role: the analyzer (R1), the 215B (R2) and
the CSU (R3). All three run on the card in the NRM. Requirement IDs are in [`requirements.md`](requirements.md), the
pins in [`../hardware/fpga-pins.csv`](../hardware/fpga-pins.csv), and the control pins' power-up states in
[`carrier.md`](carrier.md).

## Shared by every role

### Tools and layout

The open ECP5 flow from OSS CAD Suite: Yosys, nextpnr-ecp5 (LFE5U-25F, CABGA256, −6) and ecppack, with Icarus Verilog
and cocotb for simulation. It's plain Verilog 2005, which Yosys, Icarus and Verilator all read in full. There's no
vendor IP and no generator framework (LiteX, Amaranth): every module is written here, so the bench simulates exactly
what's built. A bitstream loads by copying it onto the iCELink drive (C3).

| Path | What |
|---|---|
| `gateware/rtl/` | the shared modules below |
| `gateware/analyzer/` | the analyzer's top level, capture, statistics and host link, and `analyzer.py`, the host tool |
| `gateware/i215/` | the 215B role's top level, host protocol, disk images and log, and the CSU role beside it |
| `gateware/sim/` | the cocotb bench (Bench, below) |
| `gateware/stub_215/`, `gateware/stub_mem/` | pinout checks made before the boards were ordered (Role stubs) |
| `gateware/sdtest/` | checks the module's microSD pins: a card's reset command (CMD0) in SPI mode every half second, with its answer on the LED and the serial port |
| `gateware/module-pins.csv` | the module's own pins: the 25 MHz clock, RGB LED, iCELink serial port and SDRAM (from Muse Lab's v1.3 schematic and demo constraints, which match LiteX's platform file for the module), and the microSD (from LiteX's platform file; none of its six balls is a carrier pin) |
| `gateware/pins.py` | writes the constraint file from both CSVs, so a pin swap in `fpga-pins.csv` reaches every build |
| `gateware/build.sh` | synthesis, place and route, timing report and bitstream, for one top level and its parameters (`build.sh i215 CSU=1`). It fails on a signal with two drivers or any nextpnr warning |

Build with OSS CAD Suite's `bin` on your PATH: `gateware/build.sh analyzer` or `gateware/build.sh i215 CSU=1`. The
bitstream lands in `gateware/build/<top>/<top>.bit`, or `gateware/build/i215-CSU1/i215.bit` with parameters.
`SEED=n` picks nextpnr's placement seed, for a build that lands short of 100 MHz. The bench runs with
`.venv/bin/pytest gateware/sim` (`-k i215` for the 215B role).

### Clock

The module's 25 MHz oscillator feeds one of the LFE5U-25F's two PLLs, its VCO at 600 MHz. It makes **100 MHz for
everything**, and a second 100 MHz output, 262.5° later, that clocks the SDRAM through an output DDR register (SDRAM,
below, has why 262.5°). That phase is `SDRAM_PHASE` in `analyzer_top.v`, in 7.5° steps (35). The host can move it
later a step at a time while the card runs, with the PLL's dynamic phase shift (FPGA-TN-02200 §18.4.1: 1/8 of a VCO
cycle a step, only ever later, glitch-free by Lattice's account; 48 steps make a turn). Timestamps count system
clocks, 10 ns each. BCLK/ is a clock only for a master's arbitration sampler and arbiter. Everywhere else BCLK/ and
CCLK/ are sampled like any other line.

### Pins and safe state (B16, B18)

`card_io.v` takes every bus line the FPGA receives and turns the bus's active-low levels into active-high signals, in
this one place, and brings the card up. The bus drivers belong to each top level: the analyzer ties them off, and a
role drives them.

The carrier outputs are LVCMOS33, slow slew, 4 mA, as `hardware/fpga-check` builds them. The heaviest load is a 1 kΩ
pull-up (3.3 mA, within the 0.4 V V_OL the ECP5 guarantees at 4 mA). Inputs from the buffers have no pull (the ECP5's
default is a weak pull-down). The module's SDRAM pins are fast slew, as Muse Lab's demo and LiteX set them, since they
run at 100 MHz.

The control outputs leave configuration in their safe states (`carrier.md`, Control pins at power-up): BUF_OE_N high,
INIT_EN high, BREQ_N high, REQ low, every other enable low, and MASTER and DAT_DIR low. Then a sequencer brings the
card up:

1. wait for the PLL to lock;
2. shift eight zeros into the '595 and latch them, so the INT enables are off;
3. BUF_OE_N low: the receivers come on, with MASTER and DAT_DIR still low, so every transceiver points into the FPGA;
4. wait 10 µs for the input pipeline;
5. INIT_EN low: INIT/ is released (B18), and the role sees every bus cycle from here on.

Unused expansion pins are inputs with the FPGA's weak pull-down. A20–A23 have a weak pull-up, so they read 0 without
the 24-bit adapter (the NRM fits none).

### Inputs (B19)

Every bus input passes a two-flop synchroniser at 100 MHz, all in the same stages, so lines that change together are
seen together. BCLK/, BUSY/, CBRQ/ and BPRN/ are sampled on both clock edges, every 5 ns, by the input DDR registers in
their I/O cells, for the arbitration timing (R1.3).

A control line's new level counts once two samples in a row have it (three of the 5 ns samples). Anything held 20 ns
counts, as it must, since XACK/ can be low for no longer (tCMPH, with tXAH 0), and anything under 10 ns doesn't. A
change that doesn't hold is a glitch: it's dropped and counted (slow edges through the LVTH thresholds). The address
and data are delayed to match, so they line up with the commands to the sample. INT0–7/ come in through the '165, a
frame every 0.9 µs (8 clocks at 10 MHz and the strobe), and count after 2 frames.

### Arbitration sampler (B10)

BPRN/, BUSY/ and CBRQ/ are registered in their I/O cells on BCLK/'s falling edge, through the ECP5's zero-hold input
delay (`DELAYG`, `SCLK_ZEROHOLD`): what an 8289 does inside. Written as a falling-edge register marked `syn_useioff`,
nextpnr puts it in the I/O cell with the clock inverted there and BCLK/ on its dedicated route, with no logic in the
clock path. (An inverter written outside the register puts a LUT in the clock path.)

A pin with this register feeds nothing else: nextpnr can't also route it to the fabric, delayed or not. So the roles
have it, and the analyzer, which needs these lines at 5 ns, doesn't (`bus_in.v`'s ARB_DDR 0 hands a master's three
pins over).

`rtl/arbiter.v` is the roles' arbiter. BREQ_N, REQ and CBRQ_EN move from I/O-cell registers on the same edge, so each
follows it by the I/O register's clock-to-out (B11). The bus is taken on what that edge sampled, as an 8289 takes it.
BUSY_EN moves from an I/O-cell register on BCLK/'s rising edge, half a period later: 52 ns on the NRM, so BUSY/ is down
about 70 ns after the edge (B11's limit) and well before the next edge's 25 ns setup. The arbiter also gives the role
`asked`: another master's CBRQ/ (its own left out) or BPRN/ high, in the system clock. With ARB_DDR 0 nothing else
sees those pins, and a role holding the bus between cycles lets go on it (B13).

### SDRAM

`sdram.v` runs the module's SDRAM at 100 MHz. Muse Lab's README and schematic give the 256 Mb IS42S16160B (32 MB).
Their repository also carries the data sheet of the 512 Mb IS42S16320D (64 MB), which comes in the same 54-ball
package with the same pins and has 1024 columns instead of 512. One set of timings covers both parts at every speed
grade (ISSI data sheets): CAS latency 3, ACTIVE to READ/WRITE 2 clocks, PRECHARGE to ACTIVE 2, ACTIVE to ACTIVE 7,
ACTIVE to PRECHARGE 5 (at most 100 µs), write recovery 2, and a refresh every 7.8 µs (8192 per 64 ms). Power-up is
200 µs, precharge all, eight refreshes, then the mode register. The column count is the only difference, set by the
part fitted. LiteDRAM would bring LiteX and Migen for what is 250 lines here. Its generic SDR PHY and its IS42S16160 and
IS42S16320 entries were the reference for the I/O registers, the read latency and the timings.

- **Port:** clients ask for 16-byte blocks (one trace record each), 8 words in consecutive columns. A block is 8 READs
  or WRITEs on consecutive clocks (burst length 1), and the next block in the same row and direction follows without
  a gap, so a run goes at the full 200 MB/s. One row is open at a time, and a block in another row closes it and opens
  that one, in about 6 clocks. Addresses run {row, bank, column}, so a run through memory goes through all four banks
  of one row number before the next. Reads come back in order. The analyzer needs only runs. The CSU reads and writes
  single words a block at a time: BYTE_EN adds a write enable for each byte of a block, through each WRITE's DQM, from
  I/O registers with the command (the analyzer's build keeps DQM in the fabric).
- **Refresh:** every 7.6 µs, between blocks. It closes the row.
- **Pins:** every command, address and data bit leaves from a register in its pin's I/O cell, and the read data enters
  one. The data enable can't: one register driving 16 pins doesn't pack. It turns on a clock before the first WRITE and
  off two after the last, which gives it a whole clock of slack. A WRITE waits 7 clocks after a READ, until the SDRAM
  has let go of the data lines.
- **Clock phase:** a READ's data is taken 4 clocks after the READ leaves its register (CAS latency + 1, as LiteDRAM
  does). It's valid at the FPGA from tAC (5.4 ns) after one SDRAM clock edge to tOH (2.7 ns) after the next, and the
  input register needs 0.85 ns setup and 0.98 ns hold (ECP5 −6, PLL clock). With the SDRAM clock 180° late, LiteX's
  setting for this module, the hold margin is the FPGA's clock-to-output less 2.9 ns, and the data sheet gives only
  that time's maximum, 4.1 ns. At 270° the hold margin is the clock-to-output less 0.4 ns and the setup margin at
  least 1.75 ns, while the commands keep 1.5 ns over the SDRAM's 1 ns hold. In the bench, 180° fails at the fast and
  typical corners, and the test passes from 255° to 352.5° at the fast corner, 187.5° to 352.5° at the typical and
  142.5° to 330° at the slow. On the module (room temperature, `memtest --sweep`) it passes from 165° to 0°, 27 steps,
  wider at both ends than the typical corner. The build uses the middle of that, **262.5°** (`SDRAM_PHASE` 35), 2.7 ns
  from either edge, which passes at all three corners in the bench.
- **Reinit:** the power-up sequence again without its 200 µs wait (precharge all, eight refreshes, the mode register),
  once the block being issued, the reads coming back, tRAS and write recovery are done. A memory test from the host
  starts with it, so an SDRAM that took a garbled command while its clock was at a bad phase starts clean.
- **Test:** `memtest.v`, at power-up and on the host's command (after a reinit, over as many blocks as the host asks).
  First the address lines one at a time: block 0 and each block 2^k, each with its own data, so a line stuck, open or
  shorted reads back wrong, and so does a column count the part doesn't have. Then every block is written from a
  pseudo-random sequence and read back, twice, the second time inverted. It reports how many blocks were wrong, the
  data lines wrong in them and the first one's address. It takes 0.7 s for 32 MB.

### Host link

The iCELink's USB serial port is USART1 of its APM32F103 (PA9, PA10), on FPGA balls A9 (in, pulled up) and B9 (out),
as Muse Lab's UART demo and LiteX use them. It runs 8N1 at **1 Mbaud**: 100 system clocks a bit, and an exact divider
of the APM32's 72 MHz. The iCELink's firmware is closed and states no limit, but 1 Mbaud runs on the module with no
retries. `uart.v` takes a start bit once it's still low half a bit on, takes each bit at its middle (the bench passes
it at ±3 %), and drops a byte whose stop bit is low.

There's no flow control, so the host asks for everything in blocks of at most 4 KB, one at a time, and waits for each
reply (`link.v`):

- **Command:** one byte, its arguments (a fixed number of bytes for each, little-endian), and the CRC-32 of both
  (zlib's). Commands carry a CRC too, so a garbled ARM can't change what the trace keeps, and noise from the iCELink
  while it boots can't act.
- **Reply:** the command byte, a status byte, the payload's length (2 bytes), the payload, and the CRC-32 of all of
  those. Status 0 is done. 1 (the command's CRC was wrong) and 2 (unknown command) mean it was garbled, and the host
  sends it again. 3 (the memory test has the SDRAM) and 4 (count too large) are refusals.
- **Snapshot:** a reply is gathered in a 4 KB block RAM before any of it goes out, so a statistics readout's words are
  read on consecutive clocks, and a 48-bit count's two halves (or BCLK/'s total and its low part) can't tear.
- **Resync:** a command that stops for 64 byte times (0.64 ms) is dropped with no reply. An unknown command byte is
  answered once the line has been quiet that long, so the bytes after it aren't taken for commands. Bytes that arrive
  while a command runs or its reply goes out are dropped. On any bad or missing reply the host waits for 20 ms of quiet
  and asks again. A command that changes something (the phase step, the memory test) is checked against the status
  first, so a lost reply doesn't make it happen twice.

## Analyzer (R1)

The analyzer listens and measures without driving the bus. It was the card's first bitstream, so the real NRM could
be watched, and the real 215B's traffic traced, before any role drove the bus. It's also the bitstream to try first in
any new system.

**It drives only what B16 and B18 need (R1.2).** After the sequence above, the buffers stay pointed in, every enable
stays off, REQ stays low (so BPRO/ follows BPRN/ through the gate) and BREQ_N stays high. INIT/ doesn't reset it
(B17): it records the reset instead.

**It sees 59 of the 62 P1 signals.** BREQ/, BPRN/ and BPRO/ are slot-specific, so it sees only its own slot's BPRN/,
and other masters' arbitration shows up only as BUSY/ and CBRQ/. On P2 it sees only what the backplane wires to its
own slot, so it can't watch another board's HALT/, WAIT/ or ALE.

Three things run at once: a trace of bus cycles and events into SDRAM, statistics that never stop, and the host link.

### Bus cycles (R1.1)

A cycle is one command, MRDC/, MWTC/, IORC/, IOWC/ or INTA/, from its start to its end. The address, BHEN/ and write
data are latched at the last sample with the command still active, since they're held 50 ns after it (tAH, tDHW).
Read data is latched at the sample after the first one with XACK/ low, or the last if the command ends first. The spec
lets it appear as late as XACK/ and go as soon as the command ends, at least 20 ns later (tDXL, tCMPH, tDHR), and that
sample is the furthest from both ends that can be known when it's taken. LOCK/, INH1/ and INH2/ count if seen at any
time during the command. One record is 16 bytes (the bit positions are in `cycles.v`, `events.v` and `capture.v`).

A command line held low for 1 ms is **stuck**: no board drives it and nothing pulls it up, so the receiver's bus-hold
keeps it low (INTA/, on a bus where no board uses bus-vectored interrupts). It leaves cycle detection until it goes
high again, and the cycle it held open is dropped. Without that, one stuck line would hold a single cycle open for ever
and nothing would be recorded. The status shows the commands low now and the stuck ones.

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
all their levels, which ones changed, whether the card itself is holding INIT/, and the time since BCLK/'s last falling
edge in 5 ns samples (to the earliest first sample among the lines that changed). **Markers** note the start, a time
wrap, the trigger, and records lost (how many, and from when). Each carries the number of wraps so far. Markers are
never lost: they wait for room in the FIFO. The host tool sorts everything by time.

### Trigger, filter, buffer (R1.4)

The SDRAM is a ring of 2,097,152 records (32 MB; twice that with the 64 MB part), fed through a 1024-record FIFO in
block RAM that rides out refreshes and row changes. If the FIFO ever fills, records are dropped and a marker counts
them. The spec's fastest bus, a cycle every 200 ns (tCMD + tCSEP), is 80 MB/s against the SDRAM's 200 MB/s. 32 MB
then holds 0.4 s, and real traffic is slower.

- **Filter:** up to four windows, each a set of commands and an address range. A cycle is kept if any window matches.
  Events on or off. By default, everything. The statistics see every cycle either way.
- **Trigger:** a window plus a data value and mask (on the data lines as recorded), INIT/ released, or at once. Once
  armed, records go into the ring. From the trigger on it keeps a set number more, counting the cycle that triggered
  it (always kept) or INIT/'s release event, then stops. "At once" with the whole ring records until the ring is full.
  Arm with "INIT/ released", press RESET, and a boot is traced from its first cycle. At power-up, once the memory test
  passes, it arms "at once" with the whole ring. After that, only the host arms it. ARM stops a trace that's running
  and waits for it to drain first. `filter.v` has the 48 bytes ARM sends.

### Statistics (R1.3)

Always running, and cleared only by the host. One readout answers most of O1–O3.

| What | How |
|---|---|
| BCLK/, CCLK/ frequency and duty (O1, B15, R4.3) | 5 ns samples over 2²⁰ periods (CCLK/'s 10 ns apart), and the low ones over the same; the shortest and longest single period (ringing shows as a short one) |
| who drives INIT/ (O1) | assertions, and how many the card was holding; the last one's width, the shortest and the longest |
| serial or parallel priority (O2) | the time BPRN/ spends low (a serial chain leaves it mostly low, a parallel module high), and its edges |
| LOCK/, INH1/, INH2/, INTA/ in use (O3) | counts |
| bus use | the time BUSY/ is low; BUSY/ and CBRQ/ edges |
| cycles | counts for each command; cycles with no XACK/; flagged cycles |
| XACK/ times | for each command: shortest, longest, mean, and a histogram in powers of two |
| XACK/ release, command after XACK/ (tXAH, tCMPH) | shortest and longest |
| BUSY/, CBRQ/, BPRN/ edges after BCLK/ (R1.3, B10) | histograms in 5 ns bins, each direction. The 100 MHz clock is unrelated to BCLK/, so over many edges the bins give the mean well inside 5 ns. The shortest is known to 5 ns, which shows how much of B10's 0 ns hold the real bus uses |
| glitches (B19) | for each line |
| records lost | |

Counts, times and extremes are registers, and the host reads them as words (`stats.v` has the map). The histograms are
36-bit counts in a block RAM each, XACK/ and the three lines apart. Each takes a count every 30 ns with one more
waiting, faster than the spec lets any of these lines change, and counts what it misses.

### Host tool

`gateware/analyzer/analyzer.py` (Python with pyserial, in the repo's `.venv`). Its port is `--port`,
`$ANALYZER_PORT`, or the only USB modem port there is. Its protocol functions are the ones the bench runs against the
RTL.

- `status`: the trace's state and records, the filter and trigger, the memory test's last result, the SDRAM clock's
  phase, and the commands low now and the stuck ones;
- `stats`: the table above, with the answers to O1–O3 spelt out; `clear` zeroes it;
- `arm`: up to four windows (`--window mr,mw:C0000-FFFFF`), `--no-events`, the trigger (`--trigger at-once`, `init`,
  or a window with data, `iw:30=5A/FF`) and `--post`, how many records from the trigger on (by default the whole
  ring); `stop` stops it;
- `read FILE`: stops a running trace (so the file ends where the ring does) and reads it, oldest first, 16 bytes a
  record and 256 to a request. That's 6,200 records a second, so a full 32 MB ring takes 5¾ minutes;
- `list FILE`: a text listing in time order, with times from the trigger (time, command, address, BHEN/, data, XACK/
  delay, width and release, and the events and markers between cycles);
- `memtest`: runs `memtest.v` over the whole part and shows the result. `--sweep` runs it at each of the 48 phases of
  the SDRAM's clock, shows where it passes, moves to the middle of the longest run of passes, tests there, and prints
  the `SDRAM_PHASE` to build in. It takes about a second a phase, and leaves the trace idle.

The RGB LED is blue during a memory test and red if the last one failed. Then it's yellow while armed, green while
recording after the trigger, and cyan once stopped. It's dark while idle after a test the host ran.

## 215B role (R2)

**The NRM boots iNDX from it.** It runs the power-up test, boots iNDX from `HD0 iNDX boot.img` on a FAT32 card, and
reads, writes and formats disks under iNDX. Units with no image show as NOT INSTALLED in the power-up test, as they do
on the real 215B. `gateware/build.sh i215` builds it.

It's a command-level 215B, as S4 asks: a state machine, with no 8089. It answers the wake-up port, runs the host
protocol in the 215B firmware's order, and carries out the functions the NRM issues (R2.4) on disk images on the
module's microSD (C1). It was first written as a device in a MAME model of the NRM, where it makes the same 120
operations to the iNDX logon as the real 215B ROM and leaves the disk image byte for byte the same. Its error paths
follow the 215B's own firmware (the addresses below are in its disassembly) and the 215 manual. The real 215B's trace
on the analyzer set how it transfers and how quickly it has to answer.

**The host protocol** is the 8089's own [HRM ch. 3, App. A]. The Wake-Up Block (WUB) is the 8089's start-up pointer:
the 215 substitutes its switch value when the 8089 fetches FFFF6. The Channel Control Block (CCB) is the 8089's channel
block, and its busy bytes read FFh while busy and 00h when idle. The Controller Invocation Block (CIB) holds the
operation status, a command semaphore, a status semaphore (the 215 posts only when it's 00h, then sets it to FFh) and
the IOPB pointer. The 30-byte I/O Parameter Block (IOPB) holds the function, unit, cylinder, head, sector, buffer
pointer, count and actual count. CCW 01h means "run the ROM program". CCW 03h, an 8089 program in host memory, isn't
supported, and nothing in the NRM uses it.

**What the NRM issues** [NRM]:

- **The power-up test** (U68, on every reset), polling with no interrupt: Diagnostic; Initialize of units 0–3 with the
  drive table, then again with a table of zeros; Buffer I/O, 1,536 bytes into the board's RAM at 4000h and back. If it
  fails, the NRM stops in the monitor before the boot ROM runs.
- **The boot ROM, then iNDX on the SPU:** Initialize of units 0–3, Diagnostic, and Reads. iNDX resets the 215 and
  moves the blocks into CSU memory, then Initialize, Diagnostic, Reads and Writes: 120 operations to the logon. Read,
  Write and Diagnostic raise the interrupt. Initialize doesn't (modifier bit 0).
- **iNDX's FORMAT** issues Format for every track (cylinders 0–524), then reads cylinders 0–512 back for the pattern.

| File | What |
|---|---|
| `i215/i215_top.v` | the pins (`card_io.v`), the wake-up port, the INT line, the LEDs and the settings (R2.7) |
| `i215/i215_ctl.v` | the host protocol and the functions, with a 4 KB buffer: one sector, and the board's 2 KB RAM |
| `i215/fat_scan.v` | finds the images on the microSD each time a card starts: `HD0*.img`–`HD3*.img` on FAT32, or a raw card |
| `i215/oplog.v` | a line for each operation, and each image found, on the serial port |
| `i215/csu.v`, `i215/bm_route.v` | the CSU role beside it (CSU role, below), and the router that sends the 215's transfers into the CSU's map to it instead of the bus |
| `rtl/mb_master.v` | bus-master cycles, one at a time, through `rtl/arbiter.v` (B10) |
| `rtl/sd_spi.v` | the microSD in SPI mode: single-block reads and writes |

### Wake-up port (R2.1, R2.2)

An I/O write to 2063h, from the CPIO's 8088 (the byte on DAT0–7) or the SPU's 8086 (an odd byte on DAT8–F, BHEN/
low), answered at once: XACK/ is released straight from IOWC/ (B8). 02h resets the controller and holds it, 00h lets it
go, and 01h is a channel attention. Every write clears the INT line. The first attention after a reset reads the WUB
(its bus-width byte and the CCB pointer) and clears the CCB's busy byte. Each later one starts an operation.

### An operation (R2.3)

In the firmware's order:

1. The WUB's CCB pointer; the CCB's busy byte set to FFh, and channel 2's busy byte to 00h if the last operation set
   it; the CCB's CIB pointer; the CIB's IOPB pointer.
2. The IOPB's fields: device, unit, function, modifier, cylinder, head, sector, buffer, count.
3. The function (below), then the actual count into the IOPB.
4. The CIB's status semaphore, read until it's 00h: every 100 µs, letting go of the bus in between.
5. The status; the semaphore set to FFh; the CCB's busy byte to 00h; channel 2's busy byte to FFh. Then the INT line
   (W19) goes low until the next wake-up write, unless modifier bit 0 is set.

| Function | What it does |
|---|---|
| 00 Initialize | Reads the 8-byte drive table. With cylinders in it, it looks for the drive, and a unit with no image is not ready (C1h with the unit, hard error E), as the firmware posts it (0297h). That's the power-up test's first round, which then prints NOT INSTALLED. A table of zeros passes any unit without looking: the boot ROM and iNDX send units 1–3 zeros. A table with cylinders, heads (fixed plus removable) and sectors sets the unit's geometry. The actual count is CFCE7B45h for unit 0 (`& 3 == 1`, the 215B's mark, R2.5) and 8 for the others. It takes about 20 µs: iNDX polls for only 50 µs before falling back to 1.74 s. |
| 01 Transfer Status | 12 bytes, as the manual's Table 3-1: the last error's hard-error word, the soft-error byte, then the failed operation's cylinder, head and sector twice (desired and actual), and retries. |
| 02 Format | Every sector of the track gets the buffer's 4-byte pattern (its bytes 1–4), as the firmware fills its sector buffer (0474h). Track type and interleave don't matter on an image, so there are no alternate tracks. Not ready with no image; invalid address past the cylinders or heads (the sector field isn't used). |
| 04 Read, 06 Write | A unit's image, a sector at a time through the buffer. A short last sector is written out with zeros. A unit with no image: not ready. Past the geometry (R2.6) or the image's end: invalid address. |
| 0E Buffer I/O | The board's 2 KB RAM, 4000–47FFh: the cylinder field is the board address; head FFh into the board, 00h out of it. |
| 0F Diagnostic | Done at once. |
| others | Invalid command, as the firmware's 00B9h. The NRM issues none of them. |

Status: bit 0 is done and bits 4–5 the unit. An error adds bit 7 (summary) and bit 6 (hard), so every error here
posts C1h with the unit (the firmware's 00E4h). Hard-error bits (Transfer Status bytes 0–1, the manual's Table 3-2):
B invalid command, C sector not found (a microSD block that failed), D invalid address, E not ready. A unit byte with
bits outside 13h gets D and E (the firmware's 0059h). A Read takes about 320 µs a sector in the bench. The 215B takes
70 µs plus 652 µs a sector.

### Bus master (B6, B7, R2.8)

`mb_master.v` asks the arbiter for the bus. It waits 80 ns after taking BUSY/ (R2.8), sets MASTER, and drives the A
sides a clock later. Each cycle: address, BHEN/ and write data 60 ns before the command; the command until a clock
after XACK/ and at least 110 ns; 60 ns after it; XACK/ seen high and 100 ns before the next command. With no XACK/ in
1 ms the cycle ends (B7).

Transfers are made as the real 215 makes them: a word at an even address with BHEN/ low; a byte, even or odd, on
DAT0–7 with BHEN/ high; a word at an odd address as two bytes. Between the cycles of a run it keeps the bus until
another master asks for it, by CBRQ/ (W18, any request) or BPRN/ high, through the arbiter's `asked`. It lets go while
it waits on the semaphore or the microSD. The arbiter then keeps BUSY/ until another master asks, as an 8289 does.

### microSD (C1)

SPI mode, SDSC or SDHC: CMD0, CMD8, ACMD41, CMD58 (block or byte addresses), CMD16 (512 bytes), then CMD17 and CMD24
for one block each. 400 kHz to start, 25 MHz after. MISO is taken at SCLK's falling edge. With no card it tries again
every 0.5 s, and the LED stays red. The module's microSD answers on CLK, CMD, DAT0 and DAT3, the balls LiteX gives
(`sdtest`). DAT1 and DAT2 would only matter for the 4-bit mode.

Each time a card starts, `fat_scan.v` finds its images before any operation runs. From power-up, operations wait for
that first scan, or 2 s with no card (`SD_HOLD`).

- **FAT32:** the files `HD0*.img` to `HD3*.img` in the root directory are units 0–3, so the rest of the name can say
  what the image is: `HD0 iNDX boot.img`. The match is on the 8.3 name FAT keeps beside the long one (`HD0IND~1.IMG`),
  in any case, so macOS's `._` files don't match. The card's first partition (type 0Bh or 0Ch) is used, or the whole
  card if it has no partition table.
- **One run of clusters:** the 215 reads a file straight off the card, so a fragmented file isn't used (FRAG in the
  log). A file copied onto a freshly formatted card is one run.
- **One file a unit:** the first in the directory is used, and a second is logged DUP.
- **Raw:** a card whose block 0 doesn't end in 55AAh is one image, unit 0, from block 0. The NRM's image ends in
  51D5h, so a card made with `dd` still works.

In an image, block = (cylinder × heads + head) × sectors + sector, with 525 × 5 × 23 (`Wini_P35`) until an
Initialize's table sets a unit's geometry. That's 60,375 blocks (30.9 MB). The file's size bounds the unit. Writes go
into the file, so keep a copy. To make a card from the MAME CHD of the recovered Priam image:

1. `chdman extractraw -i wini0.chd -o "HD0 iNDX boot.img"` (30,912,000 bytes)
2. `diskutil list`, and note the card's disk number, N
3. `diskutil eraseDisk FAT32 MULTIBUS MBRFormat /dev/diskN`
4. `cp "HD0 iNDX boot.img" /Volumes/MULTIBUS/`
5. `diskutil eject /dev/diskN`

For a second drive, add WD1 to iNDX's configuration and copy a zero-filled image of the same size as
`HD1 scratch.img`. iNDX's `FORMAT WD1` then formats it.

### Serial log

1 Mbaud on the iCELink's port. Up to 16 lines wait their turn, and any more are dropped.

When a card starts, there's a line for each image: the unit, the long name's first 13 characters, the size in blocks
(hex), and OK (used), FRAG (fragmented), DUP (a second file for the unit), EMPT (empty) or RAW (a raw card). A card
with neither gets `SD`, then FAT? (not FAT32) or ERR (a read failed):

```
HD0 HD0 iNDX boot 0000EBD7 OK
```

Then a line for each operation, in hex: unit, function, modifier, cylinder, head, sector, buffer address, count (low
16 bits), status, actual count (low 24 bits). An Initialize of unit 0:

```
0 00 0001 0000 00 00 20BD9 0000 01 CE7B45
```

### Settings (R2.7)

These are parameters of `i215_top.v`, fixed at build time (C2):

- WUA 2063h, with the port decoded from all 16 address bits (S2-2);
- INT2 (W19);
- a 16-bit data bus (S2-1);
- release on any request (W18), with CBRQ/ driven (W23);
- each unit's geometry until an Initialize sets it: 525 × 5 × 23 (`i215_ctl.v`).

The NRM's own 215B has W18 on pins 1–3, which ties its 8289's ANYRQST low. W23 is on pins 1–2, which takes the
8289's CBRQ to P1-29, and R7 holds CRQLCK high. The HRM's text has pins 2 and 3 of both jumpers swapped. Its schematic
(Fig. 5-3, sheet 3) matches the board.

With ANYRQST low, an 8289 gives a bus it's using only to a higher priority. But this one is strapped for an I/O bus
(IOB/ low), so it also lets CBRQ/ take the bus whenever the 8089 is on its local bus. In a transfer between the
board's RAM and system memory, that's every other cycle. So the card releases on any request, between the cycles of a
run. With either setting, a bus the card holds but isn't using goes to CBRQ/, as it does on the real board.

The LED is red until the card is ready and the microSD has started, then green, and blue while the card holds the bus.

## CSU role (R3)

**The NRM runs without its CSU.** With `CSU=1` and the real CSU pulled, the power-up test passes and iNDX boots. The
card is then both the 215B and the CSU.

The NRM's Central Storage Unit is 512 KB of memory with map RAM and ECC, and an 8741 microcontroller at I/O 60h/61h
that tests the memory and sets the map. The 8741 (104674-001) hasn't been dumped and the board has no schematics, so
the role follows the CPIO's ROMs, which are the only code that uses its ports (the power-up test's 0951–0A67, the boot
ROM's F800:07D7–08C2), and the real board's answers on the analyzer. It's in the 215B role's bitstream: 512 KB in the
module's SDRAM behind the board's page map.

`CSU` on `i215_top` picks it: 0, none (an NRM with its own CSU; the default); 1, the NRM's (`build.sh i215 CSU=1`, for
an NRM without its CSU); 2, a test copy beside the real one (port 90h, 64 KB at E0000–EFFFF).

- **Map:** 128 pages of 8 KB over the 1 MB bus, each unmapped or on one of 64 physical pages. After INIT/, bus pages
  30h–6Fh are on physical pages 0–3Fh, so it answers at 60000–DFFFF, as the real board does before the ROMs program
  it. A20–A23 aren't decoded (the NRM doesn't drive them, and the boot ROM programs all 16 megabytes alike).
- **8741** (status and command at 60h, result and parameter at 61h): status bit 0 low = a result waiting, bit 1 high
  = it takes a byte, bit 2 high = ready for a command, bit 3 low = the last byte written was a command, bits 4–7
  high. It reads FFh idle, F3h after 88h, and FBh after each parameter, as traced. 00h drops any parameters owed and
  the result. 0Dh gives the result 08h (the power-up test's PASSED). 88h with five parameters (megabyte, first bus
  page, count, 0 map or 1 unmap, first physical page) is the boot ROM's map change, applied a page a clock, with bits
  1–2 low for that microsecond. The boot ROM's 16 pairs leave 30000–3FFFF on physical pages 38h–3Fh and D0000–DFFFF
  unmapped, as on the real board.
- **Memory cycles:** on a mapped page with no INH1/ or INH2/: one SDRAM block, the word picked or the bytes written
  (byte steering, B9: an 8-bit master's odd byte on DAT0–7), then XACK/. A write's XACK/ comes when the SDRAM takes the
  block, which keeps order. About 300 ns (the real board takes 490). I/O cycles answer three clocks after they're seen.
  XACK/, DAT_DIR and the data drive drop straight from the command and inhibit pins.
- **The 215's transfers** into the map go to the CSU directly (`bm_route.v`), with no bus cycle. A word at an odd
  address goes as two bytes, each routed by its own page, so a buffer running from 3FFFF into the SPU's 40000 splits
  right. The bus slave goes first at the SDRAM.

## Verification

### Bench (V1)

cocotb 2.1 on Icarus, at three corners (every chip at its fastest, typical and slowest data-sheet delays). The bus
models and spec checkers come from an earlier microcontroller design of the card.

- **Carrier:** `carrier.v` is generated from the schematic's netlist (`kicad-cli sch export netlist`), so the bench
  wires the parts exactly as the board does. `parts.v` models each chip with its TI delays, bus-hold and the pulls.
- **Bus:** BCLK/ and CCLK/ sources; masters arbitrating like 8289s, serial or parallel; masters running cycles with
  every edge placed where the spec allows (earliest, latest or random); a memory board and an I/O board; the spec
  checkers on every line.
- **Module:** `is42s16.v`, the SDRAM with ISSI's timing: every command checked against the ones before it, every
  input's setup and hold at the edge that takes it, the power-up sequence and the refresh interval, and read data
  driven only within its window, X outside it. The ECP5's I/O registers with their clock-to-output, setup and hold (X
  on a miss); the PLL, with its dynamic phase steps, and the input DDR registers; the host tool's protocol code
  (`analyzer.py`'s) on the serial pins, at 25 Mbaud to keep the bench quick (`tb_uart.v` runs `uart.v` at 1 Mbaud,
  with the host 3 % slow and fast, noise and a low stop bit).
- **SDRAM alone** (`tb_sdram.v`): random traffic through `sdram.v`: runs in a row either way, writes behind reads still
  coming back, a read straight after a write to the same block, row and bank changes, refreshes while idle, mid-run
  and at each clock around a row opening, and reinits straight after blocks. Every read is checked against what was
  written.

**The analyzer** (`bench_card.py`) checks:

- every cycle the masters ran is in the trace, every field right and times within a sample; every edge of the event
  lines is an event, with BUSY/, CBRQ/ and BPRN/'s place after BCLK/ to a sample; cycles that break the rules (two
  commands, the address or data moving, the address settling 4 ns before the command and changing 4 ns after it)
  recorded as they should be, and glitches not at all;
- the statistics, read through `stats.v`'s port, match what the bench made and what the trace holds: BCLK/ and CCLK/
  period and duty (over 2¹⁰ periods in the bench), time low, cycle counts and XACK/ times, edge histograms, glitches;
- the card never drives anything (every enable off, MASTER and DAT_DIR low, REQ low, BREQ_N high);
- the power-up order: the '595 cleared before BUF_OE_N goes low, and INIT_EN released last;
- the SDRAM: the memory test passes, no command or input is out of time, and its data lines are never driven from both
  ends;
- a lost-records marker when the FIFO is forced full;
- the host link: the status; the statistics word for word against `stats.v`'s port (registers, both kinds of
  histogram, a whole 4 KB reply); the trace word for word against what went to the SDRAM, also from past the ring's
  end; a wrong CRC, an unknown command and a command cut short; counts too large; clear;
- ARM: filter windows and a data trigger, then INIT/ released, each time exactly the matching records and the set
  number from the trigger on; STOP; the LED's colours;
- the memory test from the host (the trace forgotten, the SDRAM's rules kept, commands that need the SDRAM refused
  meanwhile), and the sweep: at each of the 48 phases, the passes form one run that includes the built phase, the
  clock goes back where it started, and the test passes there again with no timing missed;
- a stuck INTA/: low but not stuck at first, stuck after the (shortened) limit, its open cycle dropped, every other
  command's cycles recorded and counted meanwhile, and a command like the rest once it's high again.

**The 215B and the CSU** (`bench_215.py`: `tb_card.v` built with ROLE_215) has the host writing the wake-up port as
the CPIO and as the SPU, a memory board holding the blocks and buffers, and a microSD in SPI mode (SDHC). The checks
follow the MAME model and the real 215B's trace:

- the first attention;
- Initialize of units 0–3, each within 50 µs with the 215B's actual count: units 1–3 not ready with a table, and
  passed with a table of zeros;
- Diagnostic's INT, and the wake-up write that clears it;
- the status semaphore wait;
- hard errors (not ready, invalid address, invalid command, a bad unit byte), each with Transfer Status's layout and
  bits after it;
- a unit with no drive;
- Read across a track into an odd address, and Write with a short sector, both read back byte for byte;
- a FAT32 card: images found in the root directory's second cluster, past a volume label, a deleted entry, a
  directory, macOS's `._` file and a text file; a second image for a unit and a fragmented one, each logged and not
  used; each unit reading its own file, Write landing in it, and the file's end an invalid address; Initialize's table
  setting a unit's geometry; Format filling one track with the pattern and nothing else;
- Buffer I/O in and out;
- the serial log's lines;
- the CSU (built with CSU 1, the memory board below 30000 and at 40000–5FFFF): the 8741 idle; the power-up test's 00h
  and 0Dh with the result to 8- and 16-bit masters; bytes and words through the power-on map for both kinds of master,
  and nothing answering outside it; the boot ROM's map change polled as it polls, with each status as traced, after
  which 30000 holds what was written at D0000 and D0000 doesn't answer; the 215 reading into the CSU across 3FFFF into
  the bus board, reading wholly into it and writing from it while the host reads the CSU meanwhile; INIT/ bringing
  back the power-on map with the data kept; XACK/ under 1 µs; the SDRAM model's rules kept.

### Timing (V2)

The 100 MHz domain closes at −6. BCLK/, BUSY/, CBRQ/ and BPRN/ land in their input DDR registers, and the SDRAM's 36
registers (clock, commands, address, data out and in) in their I/O cells. In the roles, the three arbitration inputs
and four outputs sit in their I/O cells, the inputs with the zero-hold delay, all clocked from BCLK/'s dedicated
route: inverted in the cell, except BUSY_EN's, on the rising edge.

| Build | System clock | Size |
|---|---|---|
| `analyzer` | 108–120 MHz over five seeds | 30 % of the LUTs, 18 block RAMs |
| `i215` | 104 MHz | 4,762 LUTs (19 %), 4 block RAMs |
| `i215 CSU=1` | 100.7–103.9 MHz over six seeds | about 5,700 LUTs (23 %) |

The slowest paths left are spread through the 215B's control logic, so a change can land a build just short of
100 MHz. `SEED=n gateware/build.sh ...` places it again.

### Role stubs (pinout)

`stub_215` and `stub_mem` are build checks, not roles. They were made before the boards were ordered, to try the pin
map the way the 215B and the CSU would use it, and the real roles have since replaced them.

- **`stub_215`** answers a write to its wake-up port, takes the bus through `arbiter.v`, reads the word at the
  wake-up block, passes it out and back over the module's microSD pins at 25 MHz, writes it to the next word, and
  pulls INT2 through the '595. As a master it drives MASTER, then the A sides a clock later; DAT_DIR, then the data;
  the other way round to let go, so the FPGA and a transceiver never drive the same pin.
- **`stub_mem`** answers reads and writes in an 8 KB window of block RAM at 60000h, and reads of the 8741's ports,
  with byte steering for 8- and 16-bit masters (B9) and INH1/ and INH2/ honoured (R3.3). DAT_DIR, the data and XACK/
  come a clock apart, and all three are released straight from the command and INH pins (B8).

Both place every carrier pin and the microSD's six with no warnings. The system clock closes at 117–141 MHz, and the
215's BCLK/ logic at 78–118 MHz against BCLK/'s 10 MHz.

## Bring-up

For a new board, in this order:

1. **Module alone, on USB.** Load the analyzer. The LED goes blue for the memory test, then green. Run
   `analyzer.py status`, then `analyzer.py memtest --sweep`, which measures the SDRAM clock's phase window. On the
   first module it was 165°–0°, and the build uses its middle.
2. **Module in the carrier, on the bench, with 5 V and no backplane** (V3, with a scope): nothing driven, BPRO/
   following BPRN/ when you drive BPRN/ by hand, and INIT/ held until the FPGA lets go of it.
3. **In the system, with the analyzer.** `analyzer.py stats` first: the clocks, priority and timing (O1–O3). Then
   traces: arm with `--trigger init`, press RESET, and `read` and `list` a boot. On the NRM this traced the real 215B's
   wake-up writes and its transfers to the WUB, CCB, CIB and IOPB.
4. **As the 215B.** Take the real 215B out and put the card in its slot. Both answer 2063h, so they can't share a
   system. The card needs a slot where it can get the bus: in the NRM's slot 12 BPRN/ stayed high. With the image on
   the microSD and the serial log open, expect the power-up test's 215 test (Diagnostic, Initialize of units 0–3
   twice, Buffer I/O in and out), then the boot ROM's Initialize and Reads, then iNDX.
5. **As the CSU.** Build with `CSU=2` first: the test copy at port 90h and E0000 sits beside the real CSU, and the
   monitor can talk to it. Then build with `CSU=1`, pull the real CSU, and boot.
