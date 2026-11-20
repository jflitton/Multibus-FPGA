# References

This repository holds none of these documents or firmware images. Intel's manuals are cited by order number; most
are on bitsavers (`pdf/intel/`) or in Mark Ogden's archive.

## Multibus

| What | Where |
|---|---|
| **[796] Multibus–IEEE 796 System Bus Specification**: ch. I of Intel's *Multibus Handbook* 210883-001, Aug 1983. The newest text, matching IEEE 796-1983. Table 3 (PDF p. 48) = drivers, receivers, terminations; Table 4 = P1; Table 5 = P2, with pins 1–40 "reserved, not bussed". The handbook also has the iSBX, iLBX and Multichannel specs | [bitsavers](https://ftp.mirrorservice.org/sites/www.bitsavers.org/pdf/intel/_busSpec/210883-001_Multibus_Handbook_1983.pdf) |
| **[-04] Intel Multibus Specification 9800683-04**, Jun 1982, the last pre-IEEE revision. Often filed as "9800683D". Table 4-1 (PDF p. 42) = P1; Table 4-2 (PDF p. 43) = P2 with Intel's own conventions; Table 3-4 (PDF pp. 35–37) = drivers, receivers, terminations; §3.1.1 = logic levels; Table 3-3 = timing | [TCD](https://treasures.scss.tcd.ie/hardware/temp-hardwarePast/9800683D_Intel_Multibus_Specification%20Jun82.pdf) |
| **The Multibus Design Guidebook**, Johnson and Kassel (McGraw-Hill/Intel, 1984). The most complete design text: ch. 2 the system bus, ch. 5 iLBX and its P3 connector, ch. 9.5 noise, **ch. 10 bus-interface design guidelines and backplane design** | [bitsavers](https://ftp.mirrorservice.org/sites/www.bitsavers.org/pdf/intel/_busSpec/Johnson_The_Multibus_Design_Guidebook_1984.pdf) |
| **AP-28A Intel Multibus Interfacing** 210895-001, Jan 1983: Intel's app note on master and slave interface design | [Ogden](https://mark-ogden.uk/files/intel/publications/) |
| **AP-51** (Mar 1979): the 8289 bus arbiter used on Intel's 8086-family boards. Serial and parallel priority, CBRQ/, ANYRQST, and why an 8289 keeps the bus until it's forced off. The model for the card's arbiter | [Ogden](https://mark-ogden.uk/files/intel/publications/) |
| IEEE Std 796-1983, IEC 60796, ISO/IEC 10861:1994: the formal standards. Paywalled, and not needed while the Handbook has the text | IEEE Xplore, IEC and ISO stores |
| P796 proposed standard (Oct 1980). Superseded by the above | [bitsavers `_busSpec/P796_multibusSpec_Oct80.pdf`](https://ftp.mirrorservice.org/sites/www.bitsavers.org/pdf/intel/_busSpec/) |

## iSBC 215

| What | Where |
|---|---|
| **iSBC 215 Hardware Reference Manual 121593-002** (Sep 81): Ch. 2 pinout, timing and switches; Ch. 3 and App. A the host protocol; Ch. 4 theory of operation; Fig. 5-3 schematics (14 sheets) | Intel 121593-002 |
| 215B firmware 144580-001 / 144581-001, and Eric Smith's commented disassembly of it (`14458x.asm`) | [github.com/brouhaha/isbc215fw](https://github.com/brouhaha/isbc215fw) |
| 215D firmware (Series IV) and 215G firmware | Intel ROM dumps; MAME has the 215G's |
| MAME's 215G: an 8089 model running the real firmware | MAME, `isbc_215g.cpp` |
| Intel Xenix 286's 215 driver (`c215g.c`), a second host's view of the protocol | Xenix 286 sources |

## The NRM

| What | Where |
|---|---|
| Series IV schematics 135168-001 (the CPIO and its P2) | [Ogden](https://mark-ogden.uk/files/intel/publications/) |
| iSBC 550 hardware reference and schematics 121746-001; programmer's reference 121769-001; AP-149 | [Ogden](https://mark-ogden.uk/files/intel/publications/) |
| Series IV CPIO firmware and its 8741 UPIs (104606-001, 106122-001), which the NRM's CPIO also carries | [bitsavers `pdf/intel/MDS4/firmware/`](https://ftp.mirrorservice.org/sites/www.bitsavers.org/pdf/intel/MDS4/firmware/) |

## Parts

| What | Where |
|---|---|
| iCESugar-Pro v1.3 module (Muse Lab): README, schematic, pinout CSV, ECP5 data sheet, sysIO and sysCLOCK guides, SDRAM and flash data sheets | [github.com/wuxx/icesugar-pro](https://github.com/wuxx/icesugar-pro) (`doc/`, `schematic/`) |
| iCESugar-Pro SO-DIMM pin table: Muse Lab's README (pin → ball), checked pin by pin against the schematic and Lattice's pinout CSV (ball → pad, bank, clock function). 106 I/O | icesugar-pro `schematic/README.md`, `doc/ECP5U25Pinout.csv` |
| TE 1473149-4: DDR2 SO-DIMM, 200 positions, right angle, 5.2 mm stack height, 0.6 mm pitch | [TE datasheet](https://www.te.com.cn/chn-zh/product-1473149-4.datasheet.pdf) |
| TE customer drawing C-1473149 rev K3: PCB pattern (sheet 2), module centreline 3.4 mm, latch height 5.2 +1/−0.2 mm | [TE drawing](https://www.te.com/commerce/DocumentDelivery/DDEController?Action=srchrtrv&DocNm=1473149&DocType=Customer+Drawing&DocLang=English) |
| iCESugar-Pro v1.3 schematic: USB-C VBUS is the SO-DIMM 5 V net (J4, F1); SO-DIMM 147–155 are D4–D7 and SN, not the flash | icesugar-pro `schematic/iCESugar-Pro-v1.3.pdf` |
| ECP5 data sheet FPGA-DS-02012: hot socketing and the always-on PCI clamp on the left and right banks (p. 40), configuration pins (pp. 92–93), I/O setup, hold and clock-to-out (Table 3.22) | icesugar-pro `doc/FPGA-DS-02012-1-9-ECP5-ECP5G-Family-Data-Sheet-1022822.pdf`; Lattice |
| TI SN74LVTH162245 (SCBS260Q), SN74LVTH162244 (SCBS258N), SN74LVTH126 (SCBS746B), SN74LVC2G32 (SCES201N), SN74LV595A (SCLS414T), SN74LVC165A (SCLSA16) | `https://www.ti.com/lit/ds/symlink/<part>.pdf` |
| onsemi NCP1117 (1 A, 3.3 V; output capacitor ESR range) | onsemi NCP1117 data sheet |
