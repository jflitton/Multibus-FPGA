# Layout scripts

These built `../Multibus-FPGA.kicad_pcb`. After a part or pin change: build_board from the netlist, then geometry,
assign_channels and apply_assignment, build_board again from the new netlist, and `../fpga-check/check.sh`.
**The board is routed, so don't run `build_board.py` again**: it rewrites the board from scratch, routing and the
inner planes included. The board file is the source.

| Script | Run with | Does |
|---|---|---|
| `gen_edge.py <lib dir>` | python3 | writes the `Multibus_P1`, `Multibus_P2` and `Ejector_Hole` footprints into `../lib/Multibus-FPGA.pretty` |
| `build_board.py <hardware dir> <netlist>` | KiCad's Python | the board from the schematic netlist: Fig. 33 outline, ejector holes, card-guide, under-module and under-adapter keep-outs, module and adapter outlines, JLC04161H-3313 stackup, every footprint and net, and the placement |
| `geometry.py <board> <out.json>` | KiCad's Python | pad positions and nets of the buffers and the socket, for the scripts below |
| `placement_search.py <geometry.json>` | python3 with numpy, scipy | searches row orders for RX and the '126s along P1 13–42, with channels and gates assigned in finger order, for the shortest worst-case bus stub |
| `assign_channels.py <geometry.json> <netlist> <fpga-pins.csv> <out.txt>` | python3 with numpy, scipy | RX and '16245 channels in finger order, '126 gates for the shortest stubs, the INT shift registers' bit order, and the FPGA pins not held by a rule: bus pins on the left/right banks and J5's pins on the top/bottom banks, each in the order their traces leave the socket. Rerunning it on its own result changes nothing. Rewrites the csv and writes `REF.PIN=NET` lines |
| `fpga_pins.py <board> <fpga-pins.csv> <out.txt>` | KiCad's Python | re-sorts the FPGA socket pins for the board as placed (supersedes `assign_channels.py`'s module side): left-bound nets on the left row, right-bound on the right, each row in its parts' order across the board, under the bank and clock rules; J5's pins bottom to top across both rows, matched to J5 west to east, so its lines don't cross; SR_DOUT/STB/CLK reversed, as they leave the left row eastwards to U12. Rerunning it on its own result changes nothing. Rewrites the csv and writes `J4.PIN=NET` lines; then `apply_assignment.py`, renet J4's pads, `../fpga-check/check.sh` |
| `apply_assignment.py <schematic> <assignment.txt>` | python3 | rewires those pins in the schematic by editing the labels on the pin ends, then checks every pin against a fresh netlist (restores the file if any is wrong) |
| `stub_estimate.py <geometry.json>` | python3 | stub length of every P1 line on the board as wired, against its own limit from the chips on it (B3's 18 pF) |

`placement_search.py` and `assign_channels.py` predate the 2026-11-16 parts change (four '126s, the dual OR gate, the
'165 on the INT fingers) and still name U5; update them before running them again.

KiCad's Python on macOS: `/Applications/KiCad/KiCad.app/Contents/Frameworks/Python.framework/Versions/3.9/bin/python3`.
The netlist: `kicad-cli sch export netlist --format kicadsexpr -o net.net ../Multibus-FPGA.kicad_sch`.
