# Licence

Copyright © 2026 Jeff Flitton

Multibus-FPGA is open hardware and free software. Everything in this repository is under one of two strongly
reciprocal licences:

| Part | What | Licence |
|---|---|---|
| Hardware | the KiCad project, symbols and footprints, fabrication files, and the documentation and photos (`hardware/`, `docs/`, `images/`, `README.md`) | [CERN-OHL-S-2.0](LICENSES/CERN-OHL-S-2.0.txt) |
| Gateware | the Verilog in `gateware/`, and the data it's built from | [CERN-OHL-S-2.0](LICENSES/CERN-OHL-S-2.0.txt) |
| Software | the Python and shell scripts: `analyzer.py`, the bench, and the build, layout and pin-check scripts | [GPL-3.0-or-later](LICENSES/GPL-3.0-or-later.txt) |

Each source file names its licence in an SPDX line at the top. [`REUSE.toml`](REUSE.toml) covers the files that can't
carry one.

These licences, and the disclaimer below, also apply to every earlier version of these files in this repository's
history.

In short: you may build, use, change, share and sell boards, bitstreams and tools made from this repository. If you
share a changed version, or ship boards or bitstreams made from one, you must publish your changes under the same
licence and say where to get them. For other terms, such as a commercial licence, write to jeff@flitton.dev.

## Hardware and gateware notice

This source describes Open Hardware and is licensed under the CERN-OHL-S v2.

You may redistribute and modify this source and make products using it under the terms of the CERN-OHL-S v2
(https://ohwr.org/cern_ohl_s_v2.txt).

This source is distributed WITHOUT ANY EXPRESS OR IMPLIED WARRANTY, INCLUDING OF MERCHANTABILITY, SATISFACTORY QUALITY
AND FITNESS FOR A PARTICULAR PURPOSE. Please see the CERN-OHL-S v2 for applicable conditions.

Source location: https://github.com/jflitton/Multibus-FPGA

As per CERN-OHL-S v2 section 4, should You produce hardware based on this source, You must where practicable maintain
the Source Location visible on the board, or else on the packaging or documentation, of any product you make using
this source.

## Software notice

This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later
version.

This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied
warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

## Parts that came from elsewhere

These keep their own licences (they're "Available Components" in CERN-OHL-S's terms). Their sources are listed in
[`hardware/lib/README.md`](hardware/lib/README.md).

- The SN74LVTH162245, SN74LVTH162244 and SN74LVTH126 symbols come from CERN's KiCad library, under CERN-OHL-P-2.0.
- The 74HC595, 74HC165, 74LVC2G32 and AP1117 symbol bodies come from KiCad's libraries, under CC-BY-SA-4.0 with
  KiCad's exception for designs made with them.
- The TE_1473149-4 footprint started as an Ultra Librarian export, and was corrected against TE's drawing C-1473149.
- The silkscreen's TeX Gyre Heros font, embedded in the board file, is under the GUST Font License.
- `hardware/Multibus-FPGA-ibom.html` is made by
  [InteractiveHtmlBom](https://github.com/openscopeproject/InteractiveHtmlBom). The viewer code in it is
  InteractiveHtmlBom, Split.js and PEP, under the [MIT licence](LICENSES/MIT.txt), and lz-string, under the
  [WTFPL](LICENSES/WTFPL.txt).

## No warranty, and not for production systems

Read this before building or using anything from this repository.

THE HARDWARE DESIGNS, GATEWARE, SOFTWARE AND DOCUMENTATION IN THIS REPOSITORY, AND ANY BOARD, BITSTREAM OR OTHER
PRODUCT MADE FROM THEM, ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT
LIMITED TO THE IMPLIED WARRANTIES OF MERCHANTABILITY, SATISFACTORY QUALITY, FITNESS FOR A PARTICULAR PURPOSE, ACCURACY
AND NON-INFRINGEMENT. THE ENTIRE RISK AS TO THEIR QUALITY, PERFORMANCE AND USE IS WITH YOU.

THEY ARE A HOBBY PROJECT FOR STUDYING, PRESERVING AND RUNNING VINTAGE COMPUTERS. THEY ARE NOT DESIGNED, TESTED,
CERTIFIED OR INTENDED FOR USE IN ANY SYSTEM WHERE A FAILURE COULD LEAD TO DEATH, PERSONAL INJURY, DAMAGE TO PROPERTY OR
THE ENVIRONMENT, OR FINANCIAL OR OPERATIONAL LOSS. THAT INCLUDES INDUSTRIAL CONTROL, PROCESS CONTROL, MANUFACTURING,
UTILITY, TRANSPORT, MEDICAL, MILITARY AND OTHER PRODUCTION SYSTEMS, MANY OF WHICH STILL RUN ON MULTIBUS I. DO NOT USE
THEM IN SUCH A SYSTEM. IF YOU DO ANYWAY, YOU DO SO ENTIRELY AT YOUR OWN RISK, AND YOU ALONE ARE RESPONSIBLE FOR
DESIGNING, TESTING, VALIDATING AND CERTIFYING THE RESULT FOR THAT USE.

In plain terms: a card made from this design drives a live bus. A fault in the board, its assembly, the gateware or
its settings can stop a system, corrupt its memory or disks, or damage the other boards in it. A role that stands in
for an original board is a copy built from manuals, ROMs and bus traces, not the original, and it may behave
differently in cases nobody has tried. Disk images the 215B role writes can be corrupted or lost, so keep backups. The
documentation may contain errors.

TO THE MAXIMUM EXTENT PERMITTED BY APPLICABLE LAW, IN NO EVENT SHALL THE AUTHOR, COPYRIGHT HOLDER OR ANY CONTRIBUTOR BE
LIABLE FOR ANY CLAIM, LOSS, DAMAGES OR OTHER LIABILITY, WHETHER DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY,
PUNITIVE OR CONSEQUENTIAL, INCLUDING BUT NOT LIMITED TO LOSS OF DATA, PROFITS, PRODUCTION OR USE, BUSINESS
INTERRUPTION, DAMAGE TO EQUIPMENT, PERSONAL INJURY OR DEATH, HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
CONTRACT, WARRANTY, STRICT LIABILITY, PRODUCT LIABILITY OR TORT (INCLUDING NEGLIGENCE), ARISING IN ANY WAY OUT OF THE
USE OF, OR INABILITY TO USE, ANYTHING IN THIS REPOSITORY OR ANYTHING MADE FROM IT, EVEN IF ADVISED OF THE POSSIBILITY
OF SUCH DAMAGES.

BY BUILDING, USING OR DISTRIBUTING ANYTHING FROM THIS REPOSITORY, YOU ACCEPT THIS DISCLAIMER.

This disclaimer adds to the warranty disclaimers and liability limits in CERN-OHL-S-2.0 (section 6) and
GPL-3.0-or-later (sections 15 to 17), and limits neither. Under CERN-OHL-S-2.0 section 6.2, anyone using the hardware
or gateware also holds the licensor harmless from any liability, costs and claims, third parties' claims included,
arising from that use. If any part of this disclaimer is held unenforceable, the rest still applies, and that part
applies as far as the law allows.

## Trademarks

Intel, Multibus and iSBC are trademarks of Intel Corporation, and other names are trademarks of their owners. This
project isn't affiliated with, endorsed by or supported by Intel or any other company named in it.
