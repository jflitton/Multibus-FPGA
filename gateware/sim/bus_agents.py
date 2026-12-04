# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

"""The rest of the Multibus for tb_card.v: BCLK/, other masters that arbitrate like Intel 8289s and run bus cycles once
they hold the bus, serial or parallel priority, a memory board and an I/O board (docs/gateware.md, Bench).

Every edge another board makes lands where the spec allows: `Edges` picks the earliest moment (the worst case for
hold times), the latest (for setup), or anywhere in between. tb_card.v's agent registers take logical levels, 1 = the
line low; bus values here are logical too. Times are integer ps.
"""

from __future__ import annotations

import random
from dataclasses import dataclass, field

import cocotb
from cocotb.triggers import First, FallingEdge, ReadOnly, RisingEdge, Timer
from cocotb.utils import get_sim_time

NS = 1000

# Arbitration, after BCLK/'s falling edge, and BPRN/ to BPRO/ [spec]
T_BREQ, T_BPRO, T_BPRNO, T_BUSY, T_CBRQ = 35 * NS, 40 * NS, 30 * NS, 70 * NS, 60 * NS
T_PD = 3 * NS          # backplane, slot to slot
T_PRIORITY = 40 * NS   # a parallel-priority module's BREQ/ to BPRN/ (its designer's budget, not the spec's)
# Transfers [spec]
T_AS = T_DS = 50 * NS  # address and write data before the command
T_CMD = 100 * NS       # command width
T_CMPH = 20 * NS       # command held after XACK/
T_AH = T_DHW = 50 * NS # address and write data held after the command
T_CSEP = 100 * NS      # between commands
T_XAH = T_DHR = 65 * NS  # XACK/ and read data released after the command, at most
T_DB = 50 * NS         # after taking BUSY/, before driving the bus

CMDS = ("mr", "mw", "ir", "iw", "ia")  # MRDC/, MWTC/, IORC/, IOWC/, INTA/: tb_card.v's om_cmd bits, cycles.v's codes
CMD_NETS = ("MRDC_n", "MWTC_n", "IORC_n", "IOWC_n", "INTA_n")
READS = ("mr", "ir", "ia")


def now() -> int:
    return int(round(get_sim_time("ps")))


def bit(handle) -> int | None:
    """A 1-bit signal's value, or None if it's X or Z."""
    s = str(handle.value)
    return int(s) if s in ("0", "1") else None


class Edges:
    """Where in its allowed window another board's edge lands."""

    def __init__(self, mode: str, rng: random.Random):
        assert mode in ("early", "late", "random")
        self.mode, self.rng = mode, rng

    def pick(self, limit: int) -> int:
        if self.mode == "early":
            return 0
        if self.mode == "late":
            return limit
        r = self.rng.random()
        if r < 0.25:
            return 0
        if r < 0.5:
            return limit
        return self.rng.randint(0, limit)


class Line:
    """A signal another board drives. Each change lands after its own delay, never ahead of an earlier one."""

    def __init__(self, handle):
        self.h = handle
        self.last = 0

    def set(self, value: int, delay: int) -> None:
        t = max(now() + delay, self.last)
        self.last = t
        cocotb.start_soon(self._apply(value, t - now()))

    async def _apply(self, value: int, delay: int) -> None:
        if delay > 0:
            await Timer(delay, unit="ps")
        self.h.value = value


async def bclk_source(dut, period_ns: float, low_fraction: float) -> None:
    """BCLK/ from one place on the backplane; the spec allows 35-65 % for each phase."""
    low = int(round(period_ns * low_fraction * NS))
    high = int(round(period_ns * NS)) - low
    dut.bclk_src.value = 1
    dut.bclk_on.value = 1
    while True:
        await Timer(high, unit="ps")
        dut.bclk_src.value = 0
        await Timer(low, unit="ps")
        dut.bclk_src.value = 1


def lanes(addr: int, bhen: bool) -> list[tuple[int, int]]:
    """(byte lane, byte offset from addr): lane 0 is DAT0-7, lane 1 DAT8-F."""
    if bhen and addr & 1 == 0:
        return [(0, 0), (1, 1)]   # word
    if bhen:
        return [(1, 0)]           # odd byte from a 16-bit master
    return [(0, 0)]               # even byte, or an 8-bit master's odd byte (swapped onto DAT0-7)


def lane_mask(addr: int, bhen: bool) -> int:
    return sum(0xFF << (8 * lane) for lane, _ in lanes(addr, bhen))


def word(c: "Cycle") -> int:
    """The bus word a cycle's data makes: its lanes, the others high (0)."""
    w = 0
    for lane, off in lanes(c.addr, c.bhen):
        w |= (c.data.get(off) or 0) << (8 * lane)
    return w


@dataclass
class Cycle:
    master: str
    kind: str
    addr: int
    bhen: bool
    lock: bool = False
    data: dict[int, int] = field(default_factory=dict)  # byte offset -> byte, written or read
    t_cmd: int = 0
    t_xack: int | None = None
    t_end: int = 0


@dataclass
class Work:
    """Bus tenure a master wants: jobs of a few cycles, separated by random gaps."""

    rng: random.Random
    gap_ns: float = 2000.0
    max_len: int = 8
    next_at: int = 0
    left: int = 0

    def start(self) -> None:
        self.next_at = now() + int(self.rng.expovariate(1.0 / self.gap_ns) * NS)

    def due(self) -> bool:
        if self.left == 0 and now() >= self.next_at:
            self.left = self.rng.randint(1, self.max_len)
        return self.left > 0

    def stop(self) -> None:
        """No more jobs after the current one."""
        self.gap_ns = 1e12
        self.next_at = 10**18

    def used(self, n: int) -> None:
        self.left = max(0, self.left - n)
        if self.left == 0:
            self.start()


class Pins:
    """The bus owner's drivers (one master at a time)."""

    def __init__(self, dut):
        self.dut = dut

    def address(self, c: Cycle) -> None:
        self.dut.om_a.value = c.addr & 0xFFFFF
        self.dut.om_bhen.value = int(c.bhen)
        self.dut.om_a_oe.value = 1

    def data(self, c: Cycle) -> None:
        self.dut.om_d.value = word(c)
        self.dut.om_d_oe.value = lane_mask(c.addr, c.bhen)

    def command(self, kind: str | None) -> None:
        self.dut.om_cmd.value = 0 if kind is None else 1 << CMDS.index(kind)

    def release(self) -> None:
        self.dut.om_cmd.value = 0
        self.dut.om_a_oe.value = 0
        self.dut.om_d_oe.value = 0
        self.dut.om_lock.value = 0


def bus_word(dut) -> int | None:
    s = str(dut.DAT_n.value)
    return None if not set(s) <= {"0", "1"} else ~int(s, 2) & 0xFFFF


def read_lanes(dut, c: Cycle) -> dict[int, int | None]:
    w = bus_word(dut)
    return {off: None if w is None else (w >> (8 * lane)) & 0xFF for lane, off in lanes(c.addr, c.bhen)}


class Master:
    """Another bus master: arbitrates the way an 8289 does, at BCLK/'s falling edges, and runs cycles while it holds
    the bus.

    - Requests at an edge: BREQ/ low, BPRO/ high. Takes the bus at a later edge where it samples BPRN/ low and BUSY/
      high: asserts BUSY/. While it waits on a busy bus, asserts CBRQ/.
    - Its job is a few cycles; if it samples BPRN/ high or CBRQ/ low meanwhile, it finishes the cycle in progress and
      lets go at the next edge.
    - While not requesting, passes BPRN/ through to BPRO/.
    """

    def __init__(self, dut, i: int, work: Work, edges: Edges, pins: Pins, plan, log: list[Cycle],
                 timeout_ns: int = 2000):
        self.dut, self.name = dut, f"m{i}"
        self.work, self.edges, self.rng = work, edges, work.rng
        self.pins, self.plan, self.log = pins, plan, log
        self.timeout = timeout_ns * NS
        self.busy = Line(getattr(dut, f"m{i}_busy"))
        self.cbrq = Line(getattr(dut, f"m{i}_cbrq"))
        self.breq = Line(getattr(dut, f"m{i}_BREQ_n"))
        self.bpro = Line(getattr(dut, f"m{i}_BPRO_n"))
        self.bprn_h = getattr(dut, f"m{i}_BPRN_n")
        self.bpro_h = getattr(dut, f"m{i}_BPRO_n")
        self.breq_h = getattr(dut, f"m{i}_BREQ_n")
        self.req = self.owner = self.cbrq_on = self.running = self.stop = False
        self.req_k = 0
        self.cycles_left = 0
        self.last_end = -10**12
        self.errors: list[str] = []

    def start(self) -> None:
        cocotb.start_soon(self._follow_bprn())
        cocotb.start_soon(self._arbitrate())

    def bpro_value(self) -> int:
        return 1 if self.req else int(self.bprn_h.value)

    async def _follow_bprn(self) -> None:
        while True:
            await self.bprn_h.value_change
            if not self.req:
                self.bpro.set(self.bpro_value(), self.edges.pick(T_BPRNO))

    async def _arbitrate(self) -> None:
        self.work.start()
        d, k = self.dut, 0
        while True:
            await FallingEdge(d.BCLK_n)
            k += 1
            bprn, busy, cbrq = int(self.bprn_h.value), bit(d.BUSY_n), bit(d.CBRQ_n)
            if self.owner:
                if not self.running:
                    self.owner = self.req = False
                    self.busy.set(0, self.edges.pick(T_BUSY))
                    self.breq.set(1, self.edges.pick(T_BREQ))
                    self.bpro.set(self.bpro_value(), self.edges.pick(T_BPRO))
                    if not self.cycles_left:
                        self.work.used(self.work.left)
                elif not self.stop and (bprn == 1 or cbrq == 0):
                    self.stop = True
            elif self.req:
                if k > self.req_k and bprn == 0 and busy == 1:
                    self.owner, self.stop = True, False
                    self.busy.set(1, self.edges.pick(T_BUSY))
                    if self.cbrq_on:
                        self.cbrq_on = False
                        self.cbrq.set(0, self.edges.pick(T_CBRQ))
                    if not self.cycles_left:
                        self.cycles_left = self.work.left
                    self.running = True
                    cocotb.start_soon(self._tenure())
                elif busy == 0 and not self.cbrq_on:
                    self.cbrq_on = True
                    self.cbrq.set(1, self.edges.pick(T_CBRQ))
            elif self.cycles_left or self.work.due():
                self.req, self.req_k = True, k
                self.breq.set(0, self.edges.pick(T_BREQ))
                self.bpro.set(1, self.edges.pick(T_BPRO))

    async def _tenure(self) -> None:
        if self.busy.last > now():  # BUSY/ lands up to 70 ns after the edge; T_DB counts from there
            await Timer(self.busy.last - now(), unit="ps")
        await Timer(T_DB, unit="ps")
        while self.cycles_left and not self.stop:
            await self.one(self.plan(self.name))
            self.cycles_left -= 1
        self.pins.release()
        self.running = False

    async def one(self, c: Cycle) -> None:
        d = self.dut
        t_cmd = self.last_end + T_CSEP + self.edges.pick(100 * NS)
        t_adr = max(now(), t_cmd - T_AS - self.edges.pick(60 * NS))
        if t_adr > now():
            await Timer(t_adr - now(), unit="ps")
        self.pins.address(c)
        d.om_lock.value = int(c.lock)
        if c.kind in ("mw", "iw"):
            # Not before the last read's slave may still be driving (tDHR after its command)
            t_dat = max(now(), self.last_end + T_DHR)
            if t_dat > now():
                await Timer(t_dat - now(), unit="ps")
            self.pins.data(c)
        t_cmd = max(t_cmd, t_adr + T_AS, now() + T_DS)
        await Timer(t_cmd - now(), unit="ps")
        while bit(d.XACK_n) != 1:  # the last slave's XACK/ hasn't risen yet
            await RisingEdge(d.XACK_n)
        self.pins.command(c.kind)
        c.t_cmd = now()
        t_min = now() + T_CMD
        timeout = Timer(self.timeout, unit="ps")
        got = await First(FallingEdge(d.XACK_n), timeout)
        if got is not timeout:
            c.t_xack = now()
            if c.kind in READS:
                await ReadOnly()  # read data must be valid at XACK/ (tDXL >= 0)
                c.data = read_lanes(d, c)
        hold = T_CMPH + self.edges.pick(80 * NS)
        await Timer(max(hold, t_min - now()), unit="ps")
        self.pins.command(None)
        c.t_end = self.last_end = now()
        self.log.append(c)
        await Timer(T_AH + self.edges.pick(40 * NS), unit="ps")
        d.om_d_oe.value = 0
        d.om_lock.value = 0


class Slot:
    """A slot's priority pins, whoever is in it."""

    def __init__(self, name: str, bprn, bpro, breq):
        self.name, self.bprn, self.bpro, self.breq = name, bprn, bpro, breq


def serial_priority(slots: list[Slot], edges: Edges, rng: random.Random) -> None:
    """BPRN/ of the top slot is grounded; each BPRO/ feeds the next slot's BPRN/ after tPD."""
    slots[0].bprn.value = 0
    for above, below in zip(slots, slots[1:]):
        tpd = {"early": 0, "late": T_PD}.get(edges.mode, rng.randint(0, T_PD))
        cocotb.start_soon(_link(above.bpro, Line(below.bprn), tpd))
        below.bprn.value = int(above.bpro.value)


async def _link(src, dst: Line, delay: int) -> None:
    while True:
        await src.value_change
        dst.set(int(src.value), delay)


def parallel_priority(slots: list[Slot], edges: Edges) -> None:
    """A priority module: the highest-priority slot with BREQ/ low gets BPRN/ low. With no requests, nobody does."""
    outs = [Line(s.bprn) for s in slots]
    for s in slots:
        s.bprn.value = 1

    async def resolve() -> None:
        while True:
            await First(*[s.breq.value_change for s in slots])
            winner = next((i for i, s in enumerate(slots) if str(s.breq.value) == "0"), None)
            for i, out in enumerate(outs):
                out.set(0 if i == winner else 1, edges.pick(T_PRIORITY))

    cocotb.start_soon(resolve())


class Slaves:
    """A memory board over [mem) (or a list of such ranges) and an I/O board on `io_ports`, which also answers INTA/. Each answers its own cycles:
    read data, then XACK/ after a delay; both released 0-65 ns after the command ends. `answers` maps each answered
    command's start to (XACK/ asserted, released)."""

    def __init__(self, dut, edges: Edges, rng: random.Random, mem, io_ports: list[int],
                 max_xack_ns: int = 600):
        self.dut, self.edges, self.rng = dut, edges, rng
        self.mem_ranges = [mem] if isinstance(mem[0], int) else list(mem)
        self.io_ports = set(io_ports)
        self.max_xack = max_xack_ns * NS
        self.store: dict[tuple[str, int], int] = {}
        self.answers: dict[int, tuple[int, int]] = {}
        self.errors: list[str] = []

    def byte(self, space: str, addr: int) -> int:
        if (space, addr) not in self.store:
            self.store[(space, addr)] = self.rng.randrange(256)
        return self.store[(space, addr)]

    def decode(self) -> tuple[str, int, bool] | None:
        d = self.dut
        active = [k for k, n in zip(CMDS, CMD_NETS) if bit(getattr(d, n)) == 0]
        if len(active) != 1:
            return None
        kind = active[0]
        s = str(d.ADR_n.value)
        if not set(s) <= {"0", "1"}:
            return None
        addr = ~int(s, 2) & 0xFFFFF
        bhen = bit(d.BHEN_n) == 0
        if kind in ("mr", "mw"):
            mine = any(lo <= addr < hi for lo, hi in self.mem_ranges)
        else:
            mine = kind == "ia" or (addr & 0xFFFF) in self.io_ports
        return (kind, addr, bhen) if mine else None

    async def run(self) -> None:
        d = self.dut
        while True:
            await First(*[FallingEdge(getattr(d, n)) for n in CMD_NETS])
            t = now()
            got = self.decode()
            if got is not None:
                cocotb.start_soon(self.answer(t, *got))

    async def answer(self, t_cmd: int, kind: str, addr: int, bhen: bool) -> None:
        d = self.dut
        cmd = getattr(d, CMD_NETS[CMDS.index(kind)])
        space = "mem" if kind in ("mr", "mw") else "io"
        if space == "io":
            addr &= 0xFFFF
        c = Cycle("?", kind, addr, bhen)
        if kind in READS:
            delay = self.edges.pick(self.max_xack)
            lead = self.edges.pick(min(delay, 50 * NS))  # the data some time before XACK/ (tDXL >= 0)
            if delay - lead:
                await First(Timer(delay - lead, unit="ps"), RisingEdge(cmd))
            if bit(cmd) != 0:
                return
            c.data = {off: self.byte(space, addr + off) for _, off in lanes(addr, bhen)}
            d.sl_d.value = word(c)
            d.sl_d_oe.value = lane_mask(addr, bhen)
            if lead:
                await Timer(lead, unit="ps")
        else:
            delay = self.edges.pick(self.max_xack)
            if delay:
                await First(Timer(delay, unit="ps"), RisingEdge(cmd))
            if bit(cmd) != 0:
                return
            for off, v in read_lanes(d, c).items():
                if v is None:
                    self.errors.append(f"{now() / NS:.1f} ns: write data unknown at XACK/ ({kind} {addr:05x})")
                else:
                    self.store[(space, addr + off)] = v
        d.sl_xack.value = 1
        t_xack = now()
        await RisingEdge(cmd)
        release = self.edges.pick(min(T_XAH, T_DHR))
        if release:
            await Timer(release, unit="ps")
        d.sl_xack.value = 0
        d.sl_d_oe.value = 0
        self.answers[t_cmd] = (t_xack, now())


class LineLog:
    """Every change of a bus line, as (time, 1 if now low)."""

    def __init__(self, handle):
        self.h = handle
        self.changes: list[tuple[int, int]] = []
        cocotb.start_soon(self._run())

    async def _run(self) -> None:
        while True:
            await self.h.value_change
            v = bit(self.h)
            self.changes.append((now(), 1 if v == 0 else 0))


class BclkLog:
    """BCLK/'s falling edges."""

    def __init__(self, dut):
        self.dut = dut
        self.falls: list[int] = []
        cocotb.start_soon(self._run())

    async def _run(self) -> None:
        while True:
            await FallingEdge(self.dut.BCLK_n)
            self.falls.append(now())
