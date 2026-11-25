# Multibus-FPGA

A reconfigurable IEEE 796 (Multibus I) board: a carrier board for an FPGA module, able to replace various
Multibus boards via custom bitstreams.  Every P1 signal reaches the FPGA, while P2 signals can be connected via
optional expansion boards.

**Status: hardware Rev A.** The schematic and PCB are complete: routed, ERC and DRC clean, with fabrication files in
[`hardware/fab/`](hardware/fab/). The board is untested. The analyzer gateware is in progress and runs only in
simulation so far.

## The design

- **FPGA:** iCESugar-Pro v1.3 module (Lattice LFE5U-25F, 32 MB SDRAM, microSD, USB) in an SO-DIMM socket that
  holds it parallel to the board.
- **Carrier:** 11 logic chips (3× SN74LVTH162245, 1× SN74LVTH162244, 4× SN74LVTH126, 1× SN74LVC2G32, and an
  SN74LV595A and SN74LVC165A for the INT lines), a 1 A 3.3 V regulator and a diode.
- **Silent until ready:** the buffers stay off until the FPGA turns them on, pull resistors keep every other driver
  off, BPRO/ follows BPRN/ through an external gate, and the card holds INIT/ until the FPGA is ready.
- **P2** goes to a low-profile socket strip, with an expansion connector 91.44 mm above it carrying the 35 spare
  FPGA pins, 3.3 V and 5 V. An adapter per system or role, up to 100 × 100 mm, plugs into both, its parts between
  them; the 24-bit addressing buffer (A20–A23) is one such adapter.
- **+5 V only**, the standard 304.8 × 171.45 mm outline, and nothing taller than the spec's 10.2 mm.

## Roles

| Role | Status |
|---|---|
| Bus analyzer: records every bus cycle and measures the host's clocks, arbitration and timing | first bitstream |
| Intel iSBC 215 Winchester controller, disk images on SD | second |
| The NRM's other boards (memory, CPIO, SPU, iSBC 550 Ethernet as wifi) | kept possible by the hardware |

[`docs/roles.md`](docs/roles.md) has what each needs. Other Multibus I systems used other controllers (Xylogics,
Interphase, SCSI host adapters); each would be one more bitstream on the same bus engine.

## Documents

The design runs from requirements to hardware, one document per step, and every component traces back to a
requirement ID.

| Path | What |
|---|---|
| [`docs/requirements.md`](docs/requirements.md) | scope, roles, bus interface, P2, electrical and mechanical, configuration, verification, open questions |
| [`docs/signals.md`](docs/signals.md) | every bus line: what the card does with it, buffer group, FPGA pins, power-up state, timing paths |
| [`docs/carrier.md`](docs/carrier.md) | the carrier: parts, floor plan, connectors, power, PCB, FPGA pin-assignment rules |
| [`docs/multibus.md`](docs/multibus.md) | the bus as the specs define it: P1 and P2 pins, drivers and terminations, timing, mechanical |
| [`docs/roles.md`](docs/roles.md) | the boards it stands in for, and the bus analyzer |
| [`docs/references.md`](docs/references.md) | sources: specs, manuals, firmware, data sheets |
| [`docs/gateware.md`](docs/gateware.md) | what runs in the FPGA: clocks, bus sampling, SDRAM, the analyzer's capture and host link, the bench |
| [`hardware/`](hardware/) | KiCad 10 project: one flat schematic sheet, the 4-layer PCB, the FPGA pin map ([`fpga-pins.csv`](hardware/fpga-pins.csv)) |
| [`hardware/fab/`](hardware/fab/) | Rev A Gerbers and drill files, and the JLCPCB BOM and placement for J4 |
| [`hardware/lib/`](hardware/lib/README.md) | symbols and footprints, each checked against its data sheet or drawing |
| [`hardware/layout/`](hardware/layout/README.md) | the scripts that built the board outline, placement and pin assignment |
| [`hardware/fpga-check/`](hardware/fpga-check/) | re-checks the pin map with the FPGA tools |
| [`gateware/`](gateware/) | Verilog, the build script, and the cocotb bench that runs it against the carrier's netlist |

Facts in the docs are tagged with where they came from: **[796]** the IEEE 796 spec (Intel Multibus Handbook
210883-001, 1983); **[-04]** Intel's earlier Multibus Specification 9800683-04 (1982); **[spec]** both; **[HRM]**
the iSBC 215 Hardware Reference Manual 121593-002; **[NRM]** established on a real NRM or read from its ROMs;
**[estimate]**, **[inferred]** not yet confirmed. The open questions are in `requirements.md` §8.

This repository holds no Intel documents or firmware; [`docs/references.md`](docs/references.md) says where to find
them.

## Building a board

The PCB is a 4-layer JLCPCB stack (JLC04161H-7628) with bevelled edge fingers. J4, the 0.6 mm-pitch SO-DIMM socket,
is the one part for the assembler ([`hardware/fab/`](hardware/fab/) has its BOM and placement); everything else is
hand-soldered. Program a new module on the bench before it first goes into a system: modules ship with a demo
bitstream that could drive the bus.

