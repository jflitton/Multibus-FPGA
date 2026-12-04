# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

"""uart.v at 1 Mbaud (docs/gateware.md, Host link; tb_uart.v).

  - receive: bytes back to back from a host 3 % slow, exact and 3 % fast, each at a random phase to the clock, all
    taken; a 300 ns pulse on the idle line taken for nothing; a byte with its stop bit low dropped (and flagged), and
    the byte after it taken;
  - send: every bit 1000 ns to the clock, the stop bit its whole time before the next start bit.
"""

from __future__ import annotations

import random

import cocotb
from cocotb.triggers import Edge, FallingEdge, ReadOnly, RisingEdge, Timer

BIT_NS = 1000.0


async def collect(dut, out: list, ferr: list) -> None:
    while True:
        await RisingEdge(dut.clk)
        await ReadOnly()
        if str(dut.rx_valid.value) == "1":
            out.append(int(dut.rx_data.value))
        if str(dut.rx_ferr.value) == "1":
            ferr.append(cocotb.utils.get_sim_time("ns"))


async def send(dut, data: bytes, bit_ns: float, stop: int = 1) -> None:
    for b in data:
        for bit in [0] + [(b >> i) & 1 for i in range(8)] + [stop]:
            dut.rx.value = bit
            await Timer(round(bit_ns, 3), unit="ns", round_mode="round")
    dut.rx.value = 1


@cocotb.test()
async def uart_rx_test(dut):
    rng = random.Random(796)
    got, ferr = [], []
    cocotb.start_soon(collect(dut, got, ferr))
    await Timer(5, unit="us")
    for rate in (0.97, 1.0, 1.03):
        data = bytes(rng.randrange(256) for _ in range(64)) + b"\x00\xff\x55\xaa"
        got.clear()
        await Timer(round(rng.uniform(0, 10), 3), unit="ns", round_mode="round")
        await send(dut, data, BIT_NS / rate)
        await Timer(20, unit="us")
        assert bytes(got) == data, "host at %.2f of the rate: %d of %d bytes right, first wrong at %s" % (
            rate, sum(a == b for a, b in zip(got, data)), len(data),
            next((i for i, (a, b) in enumerate(zip(got, data)) if a != b), len(got)))
    assert not ferr, "framing errors at %s ns" % ferr[:3]

    got.clear()
    dut.rx.value = 0
    await Timer(300, unit="ns")
    dut.rx.value = 1
    await Timer(20, unit="us")
    assert not got and not ferr, "a 300 ns pulse was taken for a byte: %s, framing errors %d" % (got, len(ferr))

    await send(dut, b"\x5a", BIT_NS, stop=0)
    await Timer(5, unit="us")
    await send(dut, b"\xa5", BIT_NS)
    await Timer(20, unit="us")
    assert got == [0xA5] and len(ferr) == 1, "stop bit low: got %s, %d framing errors" % (got, len(ferr))


@cocotb.test()
async def uart_tx_test(dut):
    rng = random.Random(1)
    data = bytes(rng.randrange(256) for _ in range(32)) + b"\x00\xff"
    edges = []

    async def watch() -> None:
        while True:
            await Edge(dut.tx)
            edges.append((cocotb.utils.get_sim_time("ns"), int(dut.tx.value)))

    cocotb.start_soon(watch())
    await Timer(1, unit="us")
    await FallingEdge(dut.clk)
    for b in data:
        while str(dut.tx_ready.value) != "1":
            await FallingEdge(dut.clk)
        dut.go.value, dut.tx_data.value = 1, b
        await FallingEdge(dut.clk)
        dut.go.value = 0
        await FallingEdge(dut.clk)
    await Timer(20, unit="us")

    # Rebuild the line from its edges and decode it at the bit centres, from each start bit's edge
    def level(t: float) -> int:
        v = 1
        for te, x in edges:
            if te > t:
                break
            v = x
        return v

    got, t, i = [], 0.0, 0
    while i < len(edges):
        t0, v = edges[i]
        if v == 0 and t0 > t:
            assert level(t0 - 0.5) == 1
            bits = [level(t0 + (k + 0.5) * BIT_NS) for k in range(10)]
            assert bits[0] == 0 and bits[9] == 1, "byte %d: start %d stop %d" % (len(got), bits[0], bits[9])
            got.append(sum(bits[k + 1] << k for k in range(8)))
            off = [te - t0 for te, _ in edges if t0 < te < t0 + 9.5 * BIT_NS]
            assert all(abs(o / BIT_NS - round(o / BIT_NS)) < 1e-6 for o in off), \
                "byte %d: edges at %s ns from its start" % (len(got) - 1, off)
            t = t0 + 9.5 * BIT_NS
            nxt = next((te for te, x in edges if te > t and x == 0), None)
            if nxt is not None:
                assert nxt - t0 >= 10 * BIT_NS, "next start bit %.0f ns after this one's" % (nxt - t0)
        i += 1
    assert bytes(got) == data, "sent %s, the line carried %s" % (data.hex(), bytes(got).hex())
