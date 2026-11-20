# Roles

The boards one card design should be able to stand in for, and what each needs beyond the shared bus engine.
Facts tagged [NRM] were established on a real NRM or read from its ROMs.

## iSBC 215 Winchester controller (first target)

**Host interface** [HRM ch. 3, App. A]:
- **Wake-up port** (write-only): 00h clears the interrupt and the reset, 01h starts an operation, 02h resets the
  controller.
- **Wake-up address (WUA).** 16 switches set both the port address and the memory address of the Wake-Up Block
  (WUB). The WUB is at the switch value × 16. **NRM:** port 2063h, WUB at 20630h.
- **The blocks are the 8089 chip's own protocol.**
  - The WUB is the 8089's start-up pointer (SCP). The 215 substitutes the switch value when the 8089 fetches
    FFFF6.
  - The Channel Control Block (CCB) is the 8089's channel block. CCW = 01h means "run the ROM program"; 03h means
    "run a program from host memory". The BUSY bytes read FFh while busy and 00h when idle.
  - The Controller Invocation Block (CIB) holds the operation status, a command semaphore, a status semaphore
    (the 215 posts only when it's 00h, then sets it to FFh) and the IOPB pointer.
  - The 30-byte I/O Parameter Block (IOPB) holds the function, unit, cylinder/head/sector, buffer pointer, count and
    actual count.
- **Switches and jumpers that become config:** S2-1 (8/16-bit data bus), S2-2 (8/16-bit I/O address), W19
  (interrupt level), W18 (release the bus to any request or higher priority only), W23 (common bus request mode).

**What the NRM requires** [NRM]:
- iNDX on the SPU drives the 215 and waits on SPU level 10, so the interrupt is presumably INT2.
- The boot ROM insists on a **215B**: after Initialize it requires `actual_count & 3 == 1`, otherwise error 3F02.
- `Wini_P35` geometry: 525 cylinders, 5 heads, 23 sectors of 512 bytes, 11 alternate cylinders.

**Bus signals:** 49 [HRM Table 2-1]:
- ADR0–13, DAT0–F, BHEN;
- MRDC/MWTC out, IOWC in, XACK;
- BCLK, BREQ, BPRN, BPRO, BUSY, CBRQ;
- INIT;
- one INT line.

P2 isn't used.

**Approach:**
- Implement the IOPB functions at the command level over flat disk images.
- Develop it as a device in a MAME model of the NRM and boot iNDX on it before building hardware.
- **That can't support three features that run 8089 code:** CCW = 03h (an 8089 program in host memory, HRM §3-32),
  executing iSBX I/O programs, and Buffer I/O downloads. iNDX is expected not to use them; log the function codes
  to be sure.
- **Fallback:** an 8089 emulator running the genuine ROM, which is how MAME models the 215G (`isbc_215g.cpp`). On the card
  that would need a soft CPU in the FPGA (`requirements.md` S4).

**Variants:** each variant becomes a "personality": its version code, command set and quirks.
- Available:
  - the 215B ROM, plus Eric Smith's commented disassembly;
  - the 215D ROMs (Series IV);
  - the 215G ROM, in MAME.
- Missing: any 215A ROM, and the 215G manual.
- The 215G's iSBX 218A floppy units could be emulated as disk images too.

## CSU: main memory

- **What it is** [NRM]:
  - 512 KB, answering at 60000–DFFFF on the real machine. Intel's power-up test probably maps 30000–3FFFF too
    [inferred].
  - An 8741 microcontroller at I/O 60h/61h that tests the memory and sets the map. (68h/6Fh is the power-up
    test's iSBC 206 probe, not the CSU.)
  - Map RAM and ECC.
  - **After the boot ROM has set the map it answers at 30000–3FFFF and 60000–CFFFF** [inferred from the ROM's map
    commands]: the top 64 KB moves from D0000 to 30000.
- **What the role needs:**
  - MRDC/MWTC in, XACK out, and a base/limit decode;
  - 512 KB of memory, kept in the module's SDRAM (`requirements.md` R3.1);
  - odd-byte transfers on DAT0–7: the CPIO's 8088 and 8089 are 8-bit masters (R3.2);
  - honour INH1/ and INH2/ (R3.3);
  - IORC/IOWC for the status ports, decoded in firmware;
  - optionally MPRO/ and the +5 V battery from P2, if the CSU's slot wires them.
- **The 8741, as the CPIO uses it** [NRM; read from the CPIO ROMs 2026-11-18]. Nothing
  else in the system touches these ports, so this is the whole job:
  - 60h reads status: FFh idle, bit 0 low while a result waits at 61h. 00h means "no CSU".
  - Command 00h: accept. Command 0Dh: return 08h (self-test passed) at 61h.
  - Command 88h plus five parameters, sent 32 times by the boot ROM: apply the map change above.
- **Unknown:** the 8741 (104674-001) hasn't been dumped and there are no schematics, so what 88h's parameters mean
  is inferred from the numbers. Confirm on the real machine that D0000–DFFFF stops answering after boot.

## CPIO: console and boot processor

- **What it is** [NRM]:
  - Chips: 8088 + 8089, 8237, 8251, 8253, three 8259As, 8272 floppy, 8275 CRT, two 8741s.
  - 64 KB of RAM, which also appears on the bus at 20000–2FFFF (dual-ported).
  - A doorbell at I/O 00EF.
  - The S2 boot switches (read at FFEC), the console, and the SA-460 floppy, all through P2.
- **What the role needs:**
  - full bus-master operation, including IORC, with INT0–7 in;
  - a dual-ported memory window;
  - an I/O window for the doorbell;
  - possibly driving INIT, BCLK and CCLK;
  - on P2: the console, S2, the floppy and AUX RESET.
- **In hand:** all four ROMs. The two 8741s match the Series IV dumps 104606-001 and 106122-001. The Series IV
  schematics (135168-001) cover the CPIO, including its P2.

## SPU: slave processor, runs iNDX

- **What it is** [NRM]:
  - 8086 (+ 8087), 8251, 8253, two 8259As.
  - 128 KB of RAM, also on the bus at 40000–5FFFF (dual-ported).
  - A doorbell at I/O 00D2.
  - It receives the 215's interrupt. Its serial port is on P2.
- **What the role needs:** the CPIO's bus features, without the floppy or boot switches.
- **In hand:** the ROM pair (106132/106133). There are no schematics.

## iSBC 550: Ethernet, replaced by wifi

- **What it is** [NRM]:
  - Two boards, processor and SerDes, joined through P2.
  - 8088, 8237, 8253, 8255, 8259A.
  - The host rings it at I/O 00A4. Its command block is at 2041:0000 (board ID 2).
- **What the role needs:**
  - one card, so the SerDes slot goes empty and the P2 link goes away;
  - wifi carrying the NDS-II frames: raw Ethernet, ethertypes 0x5000 (boot) and 0x5001 (TCL).
- **Station address:** iNDX checks the board's address against the one in its sysgen, so the role takes it as a setting.
- **Two ways to carry the frames:**
  1. **One frame per UDP datagram**, with a bridge onto the wired network.
  2. **Raw frames from the radio**, with its MAC set to the NRM's station address. Untested: a wifi client can
     normally send only from its own MAC.

## Bus analyzer: the card's first firmware

- **Not a separate board.** It's the first firmware the one board runs, listening and measuring before any role
  is allowed to drive the bus. The 215 role then runs on the same hardware.
- Passive, with one exception: **it drives BPRO/**, which its gate passes straight through from BPRN/. Otherwise,
  in a serial-priority chain, every slot below it would lose the bus.
- **It sees 59 of the 62 P1 signals.** BREQ/, BPRN/ and BPRO/ are slot-specific, so it sees only its own slot's
  BPRN/. Other masters' arbitration shows up only as BUSY/ and CBRQ/.
- **On P2 it sees only what the backplane wires to its own slot.** It can't watch another board's HALT/, WAIT/ or
  ALE.
- It answers the open questions in `requirements.md` §8 on the real NRM:
  - who drives BCLK, CCLK and INIT;
  - serial or parallel priority. While the card isn't requesting, a serial chain leaves its BPRN/ mostly low (high
    only while a higher master requests). A parallel-priority module leaves it high;
  - whether LOCK/, INH and INTA/ are used;
  - real bus timing: BCLK/ frequency, XACK/ times and rise time, and the earliest BUSY/ and CBRQ/ edges after
    BCLK/ (`requirements.md` R1.3).
- **It traces every bus cycle** (R1.1): command, address, BHEN/, LOCK/, INH and data, with timestamps. That
  includes the real 215's own traffic: the wake-up writes and its DMA to the WUB, CCB, CIB and IOPB, so the 215
  role can be checked against the original on the same machine.
- **Before connecting a slot's P2,** measure its voltages (`multibus.md`, P2).
