# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

"""Build the bench at each timing corner and run the cocotb tests (docs/gateware.md, Bench).

    PATH=<oss-cad-suite>/bin:$PATH .venv/bin/pytest gateware/sim            # all corners
    ... pytest gateware/sim -k min                                         # one corner
    ... pytest gateware/sim -k inputs                                      # one test
    ... pytest gateware/sim -k i215                                        # the 215 role
    SIM_WAVES=1 ...        # record sim_build/<bench>/<corner>/<test>/<top>.fst for GTKWave or Surfer

Also checks that carrier.v still matches the schematic, when kicad-cli is installed.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
GATEWARE = HERE.parent
CORNERS = {"min": 0, "typ": 1, "max": 2}
RTL = sorted((GATEWARE / "rtl").glob("*.v"))
BENCHES = {  # bench: (top level, sources, cocotb module, defines)
    "tb_card": ("tb_card", RTL + sorted((GATEWARE / "analyzer").glob("*.v")) +
                [HERE / f for f in ("ecp5.v", "parts.v", "is42s16.v", "carrier.v", "tb_card.v")], "bench_card", {}),
    "tb_215": ("tb_card", RTL + sorted((GATEWARE / "i215").glob("*.v")) +
               [HERE / f for f in ("ecp5.v", "parts.v", "is42s16.v", "carrier.v", "tb_card.v")], "bench_215", {"ROLE_215": 1}),
    "tb_sdram": ("tb_sdram", RTL + [HERE / f for f in ("ecp5.v", "is42s16.v", "tb_sdram.v")], "bench_sdram", {}),
    "tb_uart": ("tb_uart", [GATEWARE / "rtl" / "uart.v", HERE / "tb_uart.v"], "bench_uart", {}),
}
sys.path.insert(0, str(HERE))


CARD_TESTS = ["power_up_test", "inputs_test", "init_from_bus_test", "sdram_test", "capture_test", "link_test",
              "arm_test", "phase_test", "stuck_test"]  # bench_card.py's
I215_TESTS = ["ops_test", "data_test", "fat_test", "csu_test"]  # bench_215.py's
_runners: dict = {}


def run(bench: str, test: str, corner: str) -> None:
    """One cocotb test in its own simulation: the simulator doesn't reset between tests, and each starts cold."""
    from cocotb_tools.check_results import get_results
    from cocotb_tools.runner import get_runner

    top, sources, module, defines = BENCHES[bench]
    build = HERE / "sim_build" / bench / corner
    waves = bool(os.environ.get("SIM_WAVES"))
    if (bench, corner) not in _runners:
        runner = get_runner("icarus")
        runner.build(sources=sources, hdl_toplevel=top, defines={"CORNER": CORNERS[corner], **defines},
                     build_dir=build, timescale=("1ns", "1ps"), waves=waves, always=True)
        _runners[(bench, corner)] = runner
    runner = _runners[(bench, corner)]
    test_dir = build / test
    test_dir.mkdir(parents=True, exist_ok=True)
    results = runner.test(hdl_toplevel=top, test_module=module, testcase=test, build_dir=build,
                          test_dir=test_dir, waves=waves)
    total, failed = get_results(results)
    assert total == 1 and failed == 0, "%s failed at the %s corner; see %s" % (test, corner, test_dir)


@pytest.mark.parametrize("test", CARD_TESTS)
@pytest.mark.parametrize("corner", list(CORNERS))
def test_card(corner: str, test: str) -> None:
    run("tb_card", test, corner)


@pytest.mark.parametrize("test", I215_TESTS)
@pytest.mark.parametrize("corner", list(CORNERS))
def test_i215(corner: str, test: str) -> None:
    run("tb_215", test, corner)


@pytest.mark.parametrize("corner", list(CORNERS))
def test_sdram_traffic(corner: str) -> None:
    run("tb_sdram", "sdram_traffic_test", corner)


@pytest.mark.parametrize("test", ["uart_rx_test", "uart_tx_test"])
def test_uart(test: str) -> None:  # no I/O delays in it: one corner
    run("tb_uart", test, "typ")


def test_full_times() -> None:
    """analyzer.py's wraps of the 32-bit trace times, with the long quiet gaps of a windowed trace."""
    sys.path.insert(0, str(GATEWARE / "analyzer"))
    import analyzer as an

    w = 1 << 32
    cyc = lambda t: dict(kind="cycle", time=t % w)  # noqa: E731
    mark = lambda kind, t: dict(kind="marker", type=kind, time=t % w, epoch=t // w)  # noqa: E731
    want = [
        5 * w - 1000, 5 * w - 10,           # the ring wrapped: no marker before these
        5 * w,                              # wrap marker
        5 * w - 50,                         # a cycle that began before the wrap, written after its marker
        5 * w + 100, 5 * w + 200,           # a cycle, the trigger
        5 * w + 0x0100_0000,
        5 * w + 0xF000_0000,                # 40 s on, still before the next wrap
        6 * w, 6 * w + 10,                  # wrap marker, records lost
        7 * w, 8 * w,                       # two wraps with nothing between
        8 * w + 0x9000_0000, 8 * w + 0x9000_0005,  # over half a wrap after the last marker
    ]
    recs = [cyc(t) for t in want]
    for k, kind in ((2, "wrap"), (5, "trigger"), (8, "wrap"), (10, "wrap"), (11, "wrap")):
        recs[k] = mark(kind, want[k])
    recs[9] = dict(mark("lost", want[9]), count=3)
    assert an.full_times(recs) == want
    assert an.full_times(recs[:2]) == [w - 1000, w - 10]  # no marker: from epoch 0
    assert an.full_times([]) == []


def test_carrier_matches_schematic() -> None:
    if not (os.environ.get("KICAD_CLI") or shutil.which("kicad-cli") or
            Path("/Applications/KiCad/KiCad.app/Contents/MacOS/kicad-cli").exists()):
        pytest.skip("kicad-cli not installed")
    r = subprocess.run([sys.executable, str(HERE / "gen_carrier.py"), "--check"], capture_output=True, text=True)
    assert r.returncode == 0, r.stdout + r.stderr
