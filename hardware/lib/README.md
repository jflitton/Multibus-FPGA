# Multibus-FPGA parts library

Every symbol and footprint here was checked against the part's own datasheet or drawing before use.

| Part | Source | Checked against |
|---|---|---|
| `iCESugar-Pro` symbol | an earlier, unpublished design (not trusted until checked) | Muse Lab's README pin list and v1.3 schematic, all 200 pins; config pins 147–155 renamed D6, D7, D4, D5, SN |
| `TE_1473149-4` footprint | Ultra Librarian export, via the same earlier design | TE drawing C-1473149 rev K3, sheet 2: pitch, segments, key gap, rows, pad length, holes (set to nominal 1.6 and 1.1 mm), peg pads |
| `SN74LVTH162245`, `SN74LVTH162244`, `SN74LVTH126` symbols | CERN KiCad library (CERN-OHL-P-2.0) via PartReel | TI SCBS260Q, SCBS258N, SCBS746B pin tables; pins renamed to TI's names, pin types corrected |
| `74HC595`, `74HC165` symbols (U12 SN74LV595A, U13 SN74LVC165A) | KiCad's `74xx` library; `74HC165` is KiCad's `74LS165` body with the 74HC165 fields | TI SCLS414T, SCLSA16 pin tables: same pin numbers |
| `74LVC2G32` symbol (U10 SN74LVC2G32, DCT) | KiCad's `74xGxx` library: three units (gate 1, gate 2, power) | TI SCES201N DCT pinout: 1A 1, 1B 2, 2Y 3, GND 4, 2A 5, 2B 6, 1Y 7, VCC 8 |
| `NCP1117DT33` symbol | KiCad's `AP1117-15` | onsemi NCP1117 p. 1: 1 GND, 2 VO (tab), 3 VI. CERN's `REG3` symbol was **not** used: its pins 2 and 3 are swapped for this part |
| `Multibus_P1` symbol | drawn here | IEEE 796 Table 4 |
| `Multibus_P1`, `Multibus_P2` footprints | drawn here (`../layout/gen_edge.py`) | IEEE 796 Fig. 33 and Details A, B: P1 first contact 0.270 in from the datum, 0.156 in pitch, 0.093 in wide; P2 first contact 8.120 in, 0.100 in pitch, 0.050 in wide; odd pins on the component side; contact tops 0.300 in from the edge. Origin = the Fig. 33 datum. For JLCPCB's bevel the fingers stop 1.0 mm short of the edge, the mask is open over the whole tab, and keep-out areas forbid inner-layer copper under the tab and any copper in the bevel |
| `Ejector_Hole` footprint | drawn here | IEEE 796 Fig. 33: 0.109 in, unplated |

The silkscreen notice uses TeX Gyre Heros Bold (GUST e-foundry, GUST Font License), embedded in the board file, so
KiCad shows it whether or not the font is installed.
