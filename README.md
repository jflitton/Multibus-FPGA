# Multibus-FPGA

![The Rev A board, assembled](images/multibus-fpga-rev-a.jpg)

A Multibus I (IEEE 796) card with an FPGA on it. Load a different bitstream and it becomes a different board. Every
P1 signal goes to the FPGA, and P2 can be reached through small adapter boards.

The purpose of this board is to aid in the understanding, archiving, and operation of Multibus I systems. It's my
hope that the hardware and gateware described in this repo can help other preservationists in their projects. This
board was first built for an Intel NDS-II Network Resource Manager (NRM), to replace the system's iSBC 215B disk
controller, and the old Priam drive behind it, with disk images on a microSD card. That works now, and the card can
stand in for the NRM's memory board too.  That said, it has considerable utility outside of those roles, and given the
sheer number of pins to which it attaches, it should be quite flexible.

## Status

A Rev A board is built and running in an NRM. Three roles work:

- **Bus analyzer.** Records every bus cycle and measures the system's clocks, arbitration and timing.
  `gateware/analyzer/analyzer.py` reads it out over USB.
- **iSBC 215B Winchester controller.** Disk images are files on a FAT32 microSD card, one per drive. It handles the
  commands the NRM's ROMs and iNDX send, the way the 215B's own firmware does. The NRM's power-up test passes, iNDX
  boots, and it reads, writes and formats disks.
- **CSU, the NRM's 512 KB memory board.** The memory is in the module's SDRAM, and the card answers the CSU's 8741
  controller the way the real board does. It runs in the same bitstream as the 215B.

With both roles in one bitstream, the NRM boots iNDX with its own 215B, CSU and Priam all out of the system.

The NRM's other boards (the CPIO, the SPU, and the iSBC 550 Ethernet board) haven't been started, but the hardware
can take any of them with a new bitstream. Other Multibus I systems used other disk controllers
(Xylogics, Interphase, SCSI host adapters), and each of those would be one more bitstream too.

[`docs/requirements.md`](docs/requirements.md) covers what each role needs, and [`docs/gateware.md`](docs/gateware.md)
how each one works.

## The hardware

- **FPGA:** an iCESugar-Pro v1.3 module (Lattice LFE5U-25F, 32 MB SDRAM, microSD slot, USB). It plugs into an
  SO-DIMM socket that holds it parallel to the board.  This module was chosen because its FPGA has a fully open-source
  toolchain, and because it's cheap.
- **Carrier:** 11 logic chips, a 1 A 3.3 V regulator and a diode. The chips are 3× SN74LVTH162245, 1× SN74LVTH162244,
  4× SN74LVTH126 and 1× SN74LVC2G32, plus an SN74LV595A and an SN74LVC165A for the interrupt lines.
- **Quiet until ready:** the bus buffers stay off until the FPGA turns them on, and pull resistors keep every other
  driver off. BPRO/ follows BPRN/ through a separate gate, and the card holds INIT/ until the FPGA is ready. A card
  that's still loading can't disturb the bus.
- **P2:** goes to a low-profile socket strip. An expansion connector 91.44 mm above it carries the 35 spare FPGA pins,
  3.3 V and 5 V. An adapter board for a given system or role, up to 100 × 100 mm, plugs into both, with its parts in
  between. The 24-bit addressing buffer (A20–A23) is one of these adapters.
- **Power and size:** +5 V only, the standard 304.8 × 171.45 mm outline, and nothing taller than the spec's 10.2 mm.

## Running the 215B in an NRM

1. Build the bitstream, with OSS CAD Suite on your PATH: `gateware/build.sh i215 CSU=1`. It lands in
   `gateware/build/i215-CSU1/i215.bit`. Leave off `CSU=1` if the NRM keeps its own CSU.
2. Copy the `.bit` file onto the module's iCELink USB drive. The module keeps it in flash.
3. Format a microSD card as FAT32 and copy the disk images onto it, named `HD0*.img` to `HD3*.img` for units 0 to 3.
   The rest of the name can say what's on it: `HD0 iNDX boot.img`. Copy onto a freshly formatted card, so each file
   is in one piece.
4. Take out the NRM's 215B (and its CSU, for a `CSU=1` build), put the card in, and power up.

The card answers at the NRM's wake-up port, 2063h, and interrupts on INT2. It logs a line for each image it finds and
each disk operation on the iCELink's serial port, at 1 Mbaud. Writes go straight into the image files, so keep a copy.
[`docs/gateware.md`](docs/gateware.md) has the details, including how to make an image from a MAME CHD.

## Documents

The design runs from requirements to hardware, one document per step. Every part on the board traces back to a
requirement.

| Path | What's in it |
|---|---|
| [`docs/requirements.md`](docs/requirements.md) | what the card must do: scope, roles (and the NRM's other boards), bus interface, P2, electrical and mechanical, configuration, testing, open questions |
| [`docs/carrier.md`](docs/carrier.md) | the carrier: parts, every bus line and what the card does with it, FPGA pins, power-up states, timing, floor plan, connectors, power, PCB, and the rules for assigning FPGA pins |
| [`docs/multibus.md`](docs/multibus.md) | the bus as the specs define it: P1 and P2 pins, drivers and terminations, timing, mechanical |
| [`docs/gateware.md`](docs/gateware.md) | what runs in the FPGA: the shared bus logic, each role, the test bench, and bringing up a new board |
| [`docs/references.md`](docs/references.md) | where to find the specs, manuals, firmware and data sheets |
| [`hardware/`](hardware/) | the KiCad 10 project: one schematic sheet (each part with its MPN, Digi-Key and LCSC numbers), the 4-layer PCB, and the FPGA pin map ([`fpga-pins.csv`](hardware/fpga-pins.csv)) |
| [`hardware/Multibus-FPGA-ibom.html`](hardware/Multibus-FPGA-ibom.html) | the interactive BOM, for building a board by hand: where each part goes, with its Digi-Key number and MPN |
| [`hardware/fab/`](hardware/fab/) | Rev A Gerbers and drill files (`gerbers/`, and zipped for upload), and the assembly files for each assembler: `jlcpcb/` (BOM with LCSC part numbers, placement file) and `pcbway/` (BOM, placement file, assembly drawing) |
| [`hardware/lib/`](hardware/lib/README.md) | symbols and footprints, each checked against its data sheet or drawing |
| [`hardware/layout/`](hardware/layout/README.md) | the scripts that built the board outline, placement and pin assignment |
| [`hardware/fpga-check/`](hardware/fpga-check/) | re-checks the pin map with the FPGA tools |
| [`gateware/`](gateware/) | the Verilog for each role, the build script, and the cocotb bench that runs it against the carrier's netlist |

Facts in the docs are marked with where they came from, such as **[796]** for the IEEE 796 spec or **[NRM]** for
something seen on a real NRM. `requirements.md` lists the tags at the top and the open questions at the end.

This repository holds no Intel documents or firmware. [`docs/references.md`](docs/references.md) says where to find
them.

## Building a board

The PCB is a 4-layer JLCPCB stack (JLC04161H-7628) with bevelled edge fingers. Upload
[`hardware/fab/Multibus-FPGA-gerbers.zip`](hardware/fab/Multibus-FPGA-gerbers.zip) for the board. The files in
[`hardware/fab/jlcpcb/`](hardware/fab/jlcpcb/) or [`hardware/fab/pcbway/`](hardware/fab/pcbway/) have the assembler
fit every surface-mount part, J4 the 0.6 mm-pitch SO-DIMM socket included. J3 and J5 (needed only for adapters) and
the ejectors are fitted by hand. In the assembler's placement preview, check that C25's + band faces the gold fingers.

To build a board by hand, download [`hardware/Multibus-FPGA-ibom.html`](hardware/Multibus-FPGA-ibom.html) and open it
in a browser. It shows where each part goes, with its Digi-Key number, and has boxes to tick as parts are sourced and
placed.

Program a new module on the bench before it first goes into a system. Modules ship with a demo bitstream that could
drive the bus.

## Thanks

I'd like to thank the following people and institutions, whose tireless archival work helped me tremendously:

- Al Kossow ([bitsavers](https://bitsavers.org/))
- Mark Ogden ([mark-ogden.uk](https://mark-ogden.uk/))
- Eric Smith ([brouhaha/isbc215fw](https://github.com/brouhaha/isbc215fw))
- Carl, and Dirk Best ([MAME](https://www.mamedev.org/): [`isbc_215g.cpp`](https://github.com/mamedev/mame/blob/master/src/mame/shared/isbc_215g.cpp) and the [8089 core](https://github.com/mamedev/mame/tree/master/src/devices/cpu/i8089))
- Herb Johnson ([retrotechnology.com](https://www.retrotechnology.com/))
- Trinity College Dublin's computer history archive ([Treasures catalogue](https://treasures.scss.tcd.ie/))

And special thanks to my friend Bryan Graves for spotting, acquiring, and storing this beast of a machine, and for
daring to dream that we could bring it back to life! (and also for dumping so very many ROMs)

## Licence and warranty

The hardware and gateware are under CERN-OHL-S-2.0, and the software under GPL-3.0-or-later. Both are strongly
reciprocal: if you share or sell a changed version, you share your changes too. [`LICENSE.md`](LICENSE.md) has the
details, and [`CONTRIBUTING.md`](CONTRIBUTING.md) the terms for contributions.

**No warranty, and not for production systems.** This is a hobby project for vintage computers, provided as is, with
no warranty of any kind. It isn't designed, tested or certified for any system where a failure could cause harm or
loss, including the industrial and other production systems that still run Multibus I. If you use it in one, you do
so entirely at your own risk. [`LICENSE.md`](LICENSE.md) has the full disclaimer.
