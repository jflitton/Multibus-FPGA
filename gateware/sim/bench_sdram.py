# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

"""sdram.v under mixed traffic, against the SDRAM model (docs/gateware.md, SDRAM, Bench).

Runs of blocks in one row, either way; a write straight after reads still on their way back, and a read straight
after a write to the same block; row and bank changes; idle spells long enough for refreshes to fall in them,
traffic that a refresh has to interrupt, and a refresh falling due at each clock around a row opening; reinits
(the power-up sequence again, as before a memory test from the host) straight after blocks either way, with rows
open and reads on their way back. Every read must return what was last written; the model must see no rule or
timing broken, and DQ never driven from both ends. Also: a run in one row goes at a block every 8 clocks. Reinits
also fall at each clock around a row opening.
"""

from __future__ import annotations

import random
from collections import deque

import cocotb
from cocotb.triggers import FallingEdge, ReadOnly, RisingEdge, Timer

ROWS = [0, 1, 2, 3, 7]  # under the model's 29 slots, so it keeps every row
BLOCKS_PER_ROW = 64     # 512 columns / 8


def addr(row: int, bank: int, blk: int) -> int:
    return (row << 8) | (bank << 6) | blk


class Port:
    def __init__(self, dut):
        self.dut = dut
        self.mem: dict[int, int] = {}
        self.pending: deque = deque()  # reads asked for: (address, data expected)
        self.errors: list[str] = []
        self.ops = 0
        self.turnarounds = 0           # writes asked for while reads were still on their way back
        cocotb.start_soon(self._returns())

    async def op(self, we: bool, a: int, data: int = 0) -> int:
        """One block, starting at a falling edge; returns once the controller takes it, at the next falling edge."""
        d = self.dut
        d.req_valid.value = 1
        d.req_we.value = int(we)
        d.req_addr.value = a
        d.req_wdata.value = data
        if we and self.pending:
            self.turnarounds += 1
        while True:
            await ReadOnly()
            took = str(d.req_ready.value) == "1"
            await FallingEdge(d.clk)
            if took:
                break
        d.req_valid.value = 0
        self.ops += 1
        if we:
            self.mem[a] = data
        else:
            self.pending.append((a, self.mem.get(a)))
        return cocotb.utils.get_sim_time("ns")

    async def idle(self, clocks: int) -> None:
        for _ in range(clocks):
            await FallingEdge(self.dut.clk)

    async def _returns(self) -> None:
        d = self.dut
        while True:
            await RisingEdge(d.clk)
            await ReadOnly()
            if str(d.rd_valid.value) != "1":
                continue
            if not self.pending:
                self.errors.append("a block came back that wasn't asked for")
                continue
            a, want = self.pending.popleft()
            got = d.rd_data.value
            if want is None:
                continue  # never written: anything
            if not got.is_resolvable:
                self.errors.append("block %06x came back with X in it" % a)
            elif int(got) != want:
                self.errors.append("block %06x: %032x, want %032x" % (a, int(got), want))

    async def drain(self) -> None:
        """Until the last block taken has gone out (it may wait behind a refresh) and every read is back."""
        for _ in range(100):
            await FallingEdge(self.dut.clk)
        if self.pending:
            self.errors.append("%d reads never came back" % len(self.pending))


@cocotb.test()
async def sdram_traffic_test(dut):
    rng = random.Random(796)
    while str(dut.ready.value) != "1":
        await Timer(1, unit="us")
    await FallingEdge(dut.clk)
    p = Port(dut)

    # Two rows of every bank, written and read straight through
    seq = [addr(r, b, k) for r in (0, 1) for b in range(4) for k in range(BLOCKS_PER_ROW)]
    for a in seq:
        await p.op(True, a, rng.getrandbits(128))
    for a in seq:
        await p.op(False, a)

    # A fresh row, one block every 8 clocks (a refresh may fall in it)
    t0 = await p.op(True, addr(2, 3, 0), rng.getrandbits(128))
    for k in range(1, BLOCKS_PER_ROW):
        t1 = await p.op(True, addr(2, 3, k), rng.getrandbits(128))
    clocks = (t1 - t0) / 10
    assert clocks <= 63 * 8 + 20, "64 blocks in one row took %d clocks" % clocks

    # A refresh falling due as a row opens, at each clock around it: the row stays open for tRAS first
    for d in range(16):
        while int(dut.sd.ref_t.value) != d:
            await FallingEdge(dut.clk)
        await p.op(d % 2 == 0, addr(ROWS[d % len(ROWS)], d % 4, d), rng.getrandbits(128))

    async def reinit() -> None:
        dut.reinit.value = 1
        await FallingEdge(dut.clk)
        dut.reinit.value = 0
        while str(dut.ready.value) == "1":
            await FallingEdge(dut.clk)
        while str(dut.ready.value) != "1":
            await FallingEdge(dut.clk)

    # A reinit at each clock around a row opening and its block: the row stays open for tRAS, and a write's
    # recovery, before the precharge
    reinits = 0
    for d in range(14):
        await p.op(d % 2 == 0, addr(ROWS[(d + 1) % len(ROWS)], d % 4, 40 + d), rng.getrandbits(128))
        for _ in range(d):
            await FallingEdge(dut.clk)
        await reinit()
        reinits += 1

    # Mixed
    for _ in range(300):
        row, bank, blk = rng.choice(ROWS), rng.randrange(4), rng.randrange(BLOCKS_PER_ROW)
        we = rng.random() < 0.5
        for _ in range(rng.choice([1, 1, 2, 3, 8, 20])):
            a = addr(row, bank, blk)
            await p.op(we, a, rng.getrandbits(128))
            r = rng.random()
            if r < 0.1:
                await p.op(not we, a, rng.getrandbits(128))  # straight back the other way, same block
            elif r < 0.15:
                we = not we                                   # carry on the other way
            blk = (blk + 1) % BLOCKS_PER_ROW
            if rng.random() < 0.02:
                await reinit()
                reinits += 1
        r = rng.random()
        if r < 0.02:
            await p.idle(1000)                                # a refresh or two with nothing to do
        elif r < 0.5:
            await p.idle(rng.randrange(1, 30))
    await p.drain()

    m = dut.sdram
    for name in ("errors", "violations", "evictions"):
        assert int(getattr(m, name).value) == 0, "SDRAM model: %d %s (see the log)" % (
            int(getattr(m, name).value), name)
    assert int(dut.dq_clash.value) == 0, "the FPGA and the SDRAM both drove DQ %d times" % int(dut.dq_clash.value)
    assert not p.errors, "%d bad reads, first: %s" % (len(p.errors), p.errors[0])
    assert int(m.reads.value) + int(m.writes.value) == 8 * p.ops, "the model saw %d words for %d blocks" % (
        int(m.reads.value) + int(m.writes.value), p.ops)
    assert p.turnarounds >= 20, "only %d writes followed reads in flight" % p.turnarounds
    assert reinits >= 14 + 5, "only %d reinits" % reinits
    gap = float(m.max_ref_gap.value)
    assert gap <= 7812.5, "longest time between refreshes %.0f ns" % gap
    dut._log.info("%d blocks, %d writes behind reads in flight, %d reinits, %d refreshes, longest gap %.0f ns",
                  p.ops, p.turnarounds, reinits, int(m.refreshes.value), gap)
