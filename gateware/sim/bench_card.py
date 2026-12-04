# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

"""The analyzer on the carrier: power-up, bring-up, and every bus line reaching the RTL (docs/gateware.md, Bench).

Run through run_tests.py, which gives each test its own simulation, so each starts cold:
  - power_up: B14, B16, B18 and the bring-up order, with BPRN/ toggling throughout;
  - inputs: each bus line pulled low on its own reaches its own signal in the RTL and no other, through the
    netlist's buffers and pin map;
  - init_from_bus: another board's INIT/ is seen and doesn't reset the card;
  - sdram: the SDRAM's power-up and memtest.v, against the data sheet's timing (is42s16.v);
  - capture: other masters' cycles and the bus's events, through the carrier, into the trace (bus_agents.py);
  - link, arm, phase: the host link with analyzer.py's protocol on the serial pins: readback, the filter and
    trigger, the memory test from the host and the SDRAM clock's phase sweep.
Every test also fails on any SDRAM rule or timing broken, or both ends driving its data lines (phase allows timing
misses while the phase is outside its window, as a real sweep does).
"""

from __future__ import annotations

import random
import struct
import sys
from pathlib import Path

import cocotb
from cocotb.triggers import Edge, FallingEdge, ReadOnly, RisingEdge, Timer

import bus_agents as ba

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "analyzer"))
import analyzer as an  # noqa: E402

# Bus lines the bench pulls low (tb_card.v's *_lo registers)
ADR = ["ADR%X" % i for i in range(16)] + ["ADR1%X" % i for i in range(4)]  # ADR0-ADRF, ADR10-ADR13 = A0-A19
DAT = ["DAT%X" % i for i in range(16)]
CMDS = ["BHEN", "LOCK", "INTA", "MRDC", "MWTC", "IORC", "IOWC"]
CTRL = ["XACK", "INIT", "INH1", "INH2"]
ARB = ["BUSY", "CBRQ"]
INTS = ["INT%d" % i for i in range(8)]
LINES = ADR + DAT + CMDS + CTRL + ARB + INTS

ENABLES = ["XACK_EN", "BUSY_EN", "CBRQ_EN", "INH1_EN", "INH2_EN", "BCLK_EN", "CCLK_EN", "REQ", "MASTER", "DAT_DIR"]
INT_ENABLES = ["INT%d_EN" % i for i in range(8)]
BPRO_DELAY = 4.8  # the gate's slowest (U10, B12)


def lv(h) -> str:
    return str(h.value).lower()


def lo(dut, line: str):
    return getattr(dut, line + "_lo")


class Watch:
    """Checks that run the whole test: BPRO/ follows BPRN/ (B14), and once the card is ready, it drives nothing
    (R1.2). Errors are collected and asserted at the end."""

    def __init__(self, dut):
        self.dut = dut
        self.errors: list[str] = []
        self.ready = False
        self.sr_violations = 0  # the '595 and '165's count just after configuration

    def error(self, msg: str) -> None:
        if len(self.errors) < 20:
            self.dut._log.error(msg)
        self.errors.append(msg)

    def start(self) -> None:
        cocotb.start_soon(self._bpro())
        for name in ENABLES + INT_ENABLES + ["BREQ_N"]:
            h = getattr(self.dut, name) if hasattr(self.dut, name) else getattr(self.dut.c, name)
            cocotb.start_soon(self._steady(name, h))

    async def _bpro(self) -> None:
        dut = self.dut
        while True:
            await Edge(dut.BPRN_n)
            want = lv(dut.BPRN_n)
            await Timer(BPRO_DELAY + 0.1, unit="ns", round_mode="round")
            if lv(dut.VCC3V3) == "1" and lv(dut.BPRO_n) != want and lv(dut.BPRN_n) == want:
                self.error("BPRO/ %s, BPRN/ %s %.1f ns before" % (lv(dut.BPRO_n), want, BPRO_DELAY + 0.1))

    async def _steady(self, name: str, h) -> None:
        idle = "1" if name == "BREQ_N" else "0"
        while True:
            await Edge(h)
            await ReadOnly()
            if self.ready and lv(h) != idle:
                self.error("%s went %s after bring-up" % (name, lv(h)))

    def check(self) -> None:
        v = int(self.dut.c.U12.violations.value) + int(self.dut.c.U13.violations.value)
        if v != self.sr_violations:
            self.error("%d shift-register timing violations after configuration" % (v - self.sr_violations))
        m = self.dut.sdram
        for name in ("errors", "violations"):
            if int(getattr(m, name).value):
                self.error("SDRAM: %d %s (see the log)" % (int(getattr(m, name).value), name))
        if int(self.dut.dq_clash.value):
            self.error("the FPGA and the SDRAM both drove DQ %d times" % int(self.dut.dq_clash.value))
        assert not self.errors, "%d errors, first: %s" % (len(self.errors), self.errors[0])


async def power_up(dut, watch: Watch, bprn_toggles: bool = True) -> None:
    """Rails up with the FPGA unconfigured; check the safe state; configure; wait for ready, checking the order."""
    dut.vcc3v3.value = 1
    dut.vcc5.value = 1
    if bprn_toggles:
        cocotb.start_soon(toggle_bprn(dut))
    await Timer(5, unit="us")

    # Unconfigured (B16, B18): buffers off, INIT/ held, every driver off, BREQ/ inactive
    for name, want in (("BUF_OE_N", "1"), ("INIT_EN", "1"), ("BREQ_N", "1")):
        assert lv(getattr(dut, name)) == want, "%s is %s while unconfigured" % (name, lv(getattr(dut, name)))
    for name in ENABLES:
        assert lv(getattr(dut, name)) == "0", "%s is %s while unconfigured" % (name, lv(getattr(dut, name)))
    for name in INT_ENABLES:
        assert lv(getattr(dut.c, name)) == "0", "%s is %s while unconfigured" % (name, lv(getattr(dut.c, name)))
    assert lv(dut.INIT_n) == "0", "INIT/ not held while unconfigured"
    assert lv(dut.BREQ_n) == "1", "BREQ/ active while unconfigured"
    for line in LINES:
        if line != "INIT":
            assert lv(getattr(dut, line + "_n")) == "1", "%s/ driven while unconfigured" % line

    # Configured: the pins switch from the pull-down to driven, SR_STB high, which latches the '595's random shift
    # register while its outputs are still off (the real part sees the same edge). Timing violations count from
    # just after; the frames of zeros then have to leave the '595 clean.
    dut.cfg.value = 1
    await Timer(100, unit="ns")
    watch.sr_violations = int(dut.c.U12.violations.value) + int(dut.c.U13.violations.value)
    await FallingEdge(dut.BUF_OE_N)
    t_on = cocotb.utils.get_sim_time("ns")
    await ReadOnly()
    store = lv(dut.c.U12.store)
    assert store == "00000000", "'595 holds %s when the buffers turn on" % store
    assert lv(dut.MASTER) == "0" and lv(dut.DAT_DIR) == "0", "a transceiver points at the bus when they turn on"
    assert lv(dut.INIT_EN) == "1", "INIT/ released before the buffers are on"

    await FallingEdge(dut.INIT_EN)
    t_init = cocotb.utils.get_sim_time("ns")
    assert t_init - t_on >= 10000, "INIT/ released %.0f ns after the buffers turned on" % (t_init - t_on)
    await Timer(10, unit="ns")
    assert lv(dut.INIT_n) == "1", "INIT/ still low 10 ns after INIT_EN fell"
    await ReadOnly()
    assert lv(dut.fpga.ready) == "1"
    await Timer(1, unit="ns")
    watch.ready = True
    assert lv(dut.LED_R) == "0"


async def toggle_bprn(dut) -> None:
    rng = random.Random(1)
    dut.bprn_oe.value = 1
    while True:
        dut.bprn_drv.value = rng.randint(0, 1)
        await Timer(round(rng.uniform(20, 400), 3), unit="ns", round_mode="round")


def asserted(dut) -> set[str]:
    """The bus lines the RTL sees asserted (bus_in.v and sr_int.v outputs)."""
    f = dut.fpga
    seen = set()
    adr, dat = lv(f.adr)[::-1], lv(f.dat)[::-1]  # index = bit
    for i, name in enumerate(ADR):
        if adr[i] != "0":
            seen.add(name)
    for i in range(20, 24):
        if adr[i] != "0":
            seen.add("A%d" % i)
    for i, name in enumerate(DAT):
        if dat[i] != "0":
            seen.add(name)
    for name in CMDS + ["XACK", "INIT", "INH1", "INH2", "CCLK"]:
        if lv(getattr(f, name.lower())) != "0":
            seen.add(name)
    for name in ["BCLK", "BUSY", "CBRQ", "BPRN"]:
        if lv(getattr(f, name.lower())) != "00":
            seen.add(name)
    ints = lv(f.int_in)[::-1]
    for i in range(8):
        if ints[i] != "0":
            seen.add("INT%d" % i)
    return seen


@cocotb.test()
async def power_up_test(dut):
    """Silent until ready: B14, B16, B18 and the bring-up order (V3 in simulation)."""
    watch = Watch(dut)
    watch.start()
    await power_up(dut, watch)
    await Timer(20, unit="us")
    for line in LINES:
        assert lv(getattr(dut, line + "_n")) == "1", "%s/ driven after bring-up" % line
    watch.check()


@cocotb.test()
async def inputs_test(dut):
    """Each bus line pulled low reaches its own signal in the RTL, and only that one."""
    watch = Watch(dut)
    watch.start()
    await power_up(dut, watch, bprn_toggles=False)
    await Timer(3, unit="us")
    assert asserted(dut) == set(), "asserted with the bus idle: %s" % sorted(asserted(dut))

    async def check(name: str, settle_ns: float) -> None:
        await Timer(settle_ns, unit="ns")
        seen = asserted(dut)
        assert seen == {name}, "%s/ low: the RTL sees %s" % (name, sorted(seen) or "nothing")

    for line in LINES:
        lo(dut, line).value = 1
        await check(line, 3000 if line.startswith("INT") else 100)
        lo(dut, line).value = 0
        await Timer(3000 if line.startswith("INT") else 100, unit="ns")
    for name, on, val in (("BCLK", dut.bclk_on, dut.bclk_src), ("CCLK", dut.cclk_on, dut.cclk_src),
                          ("BPRN", dut.bprn_oe, dut.bprn_drv)):
        val.value = 0
        on.value = 1
        await check(name, 60)
        val.value = 1
        await Timer(60, unit="ns")
    assert asserted(dut) == set()
    watch.check()


@cocotb.test()
async def init_from_bus_test(dut):
    """Another board's INIT/ reaches the RTL and doesn't reset the card (B17 as the analyzer reads it, B18)."""
    watch = Watch(dut)
    watch.start()
    await power_up(dut, watch)
    dut.INIT_lo.value = 1
    await Timer(5, unit="us")
    assert lv(dut.fpga.init) == "1", "the RTL doesn't see INIT/"
    assert lv(dut.fpga.ready) == "1" and lv(dut.BUF_OE_N) == "0" and lv(dut.INIT_EN) == "0", "the card reset"
    dut.INIT_lo.value = 0
    await Timer(1, unit="us")
    assert lv(dut.fpga.init) == "0"
    watch.check()


@cocotb.test()
async def sdram_test(dut):
    """The SDRAM's power-up, then memtest.v's run at power-up: every block back as written, every command and input
    in time, refreshes on time, and exactly the commands the test and then the trace need (the bus is quiet, so the
    trace is its start and trigger markers)."""
    watch = Watch(dut)
    watch.start()
    await power_up(dut, watch, bprn_toggles=False)
    f, m = dut.fpga, dut.sdram
    t0 = cocotb.utils.get_sim_time("us")
    while lv(f.mt_done) != "1":
        await Timer(5, unit="us")
        assert cocotb.utils.get_sim_time("us") - t0 < 400, "memtest not done after 400 us"
    assert lv(m.ready) == "1", "the SDRAM's power-up sequence didn't finish"
    assert int(f.mt_bad.value) == 0, "memtest: %d blocks bad, data lines %s, first at block %d" % (
        int(f.mt_bad.value), lv(f.mt_bad_bits), int(f.mt_first_bad.value))
    await Timer(2, unit="us")
    blocks = 22 + 2 * 300  # the address walk (21 address bits and block 0), then two passes over 300 blocks
    assert int(dut.ntrace.value) == 2, "%d trace records with the bus quiet" % int(dut.ntrace.value)
    assert int(m.reads.value) == 8 * blocks and int(m.writes.value) == 8 * (blocks + 2), \
        "%d writes, %d reads, for %d blocks and 2 records" % (int(m.writes.value), int(m.reads.value), blocks)
    assert int(m.evictions.value) == 0, "the model lost rows; the test didn't check what it wrote"
    gap = float(m.max_ref_gap.value)
    assert 7000 < gap <= 7812.5, "longest time between refreshes %.0f ns" % gap
    assert lv(dut.LED_G) == "1" and lv(dut.LED_B) == "0" and lv(dut.LED_R) == "0"
    watch.check()


# ---- the trace ----------------------------------------------------------------------------------------------------

def field(r: int, lo: int, width: int) -> int:
    return (r >> lo) & ((1 << width) - 1)


decode = an.decode_record          # one trace record (docs/gateware.md, Bus cycles)
EVENT_LINES = an.EVENT_LINES       # events.v's bit order
GLITCH_LINES = an.GLITCH_LINES     # stats.v's
GLITCHES = 10
BCLK_NS, BCLK_LOW = 101.3, 0.45
CCLK_NS, CCLK_LOW = 123.7, 0.4  # neither a multiple of the samples, so the low ones average out


async def cclk_source(dut, period_ns: float, low_fraction: float) -> None:
    low = round(period_ns * low_fraction, 3)
    dut.cclk_src.value = 1
    dut.cclk_on.value = 1
    while True:
        await Timer(round(period_ns - low, 3), unit="ns", round_mode="round")
        dut.cclk_src.value = 0
        await Timer(low, unit="ns", round_mode="round")
        dut.cclk_src.value = 1


async def stat(dut, addr: int) -> int:
    """One word of the statistics, straight through stats.v's read port (link_test checks the host link's reads
    against these)."""
    f = dut.fpga
    f.lk.st_raddr.value = addr
    for _ in range(5):
        await RisingEdge(f.clk)
    await ReadOnly()
    v = int(f.st_rdata.value)
    await RisingEdge(f.clk)
    return v


async def stat48(dut, addr: int) -> int:
    return await stat(dut, addr) | await stat(dut, addr + 1) << 32
MEM = (0x00000, 0x40000)
IO_PORTS = [0x0030, 0x0031, 0x0080, 0x0081]


def make_cycle(rng: random.Random, master: str) -> "ba.Cycle":
    r = rng.random()
    if r < 0.03:  # nobody there: no XACK/
        c = ba.Cycle(master, rng.choice(("mr", "mw")), rng.randrange(0x80000, 0x100000), rng.random() < 0.5)
    elif r < 0.08:
        c = ba.Cycle(master, "ia", 0, False)
    elif r < 0.3:
        port = rng.choice(IO_PORTS)
        c = ba.Cycle(master, rng.choice(("ir", "iw")), port, bool(port & 1) and rng.random() < 0.5)
    else:
        addr = rng.randrange(*MEM)
        c = ba.Cycle(master, rng.choice(("mr", "mw")), addr,
                     rng.random() < 0.6 and (addr & 1 == 0 or rng.random() < 0.5))
    c.lock = rng.random() < 0.05
    if c.kind in ("mw", "iw"):
        c.data = {off: rng.randrange(256) for _, off in ba.lanes(c.addr, c.bhen)}
    return c


async def rule_breakers(dut, rng: random.Random) -> list[tuple[str, dict]]:
    """Cycles straight onto the quiet bus, some breaking the spec's rules, and what each must record: two commands at
    once, the address or write data changing during the command, INH1/ and INH2/; and in every one the address and data
    settling 4 ns before the command starts and changing 4 ns after it ends, neither of which is a change during it
    (the address and data line up with the commands to the sample). Then 8 ns glitches on MRDC/ and BUSY/, which must
    record nothing."""
    out = []

    async def one(what: str, kind: str, a: int, d: int, mid: str = "", second: str = "", inh: bool = False,
                  xack: bool = True) -> None:
        await Timer(round(rng.uniform(0, 10), 3), unit="ns", round_mode="round")  # every phase against the clock
        dut.om_a.value, dut.om_bhen.value, dut.om_a_oe.value = a ^ 0xFFFFF, 1, 1
        write = kind in ("mw", "iw")
        if write:
            dut.om_d.value, dut.om_d_oe.value = d ^ 0xFFFF, 0xFFFF
        await Timer(56, unit="ns")
        dut.om_a.value, dut.om_d.value = a, d
        await Timer(4, unit="ns")
        cmd = 1 << ba.CMDS.index(kind)
        dut.om_cmd.value = cmd
        await Timer(100, unit="ns")
        if mid == "address":
            a ^= 0x10
            dut.om_a.value = a
        if mid == "data":
            d ^= 0x100
            dut.om_d.value = d
        if second:
            dut.om_cmd.value = cmd | 1 << ba.CMDS.index(second)
        if inh:
            dut.INH1_lo.value = dut.INH2_lo.value = 1
        await Timer(50, unit="ns")
        dut.INH1_lo.value = dut.INH2_lo.value = 0
        dut.sl_xack.value = int(xack)
        await Timer(100, unit="ns")
        dut.om_cmd.value = 0
        await Timer(4, unit="ns")
        dut.om_a.value = a ^ 0xFFFFF
        dut.om_d.value = d ^ 0xFFFF
        await Timer(20, unit="ns")
        dut.sl_xack.value = 0
        await Timer(50, unit="ns")
        dut.om_a_oe.value = dut.om_d_oe.value = 0
        await Timer(300, unit="ns")
        out.append((what, dict(cmd=5 if second else ba.CMDS.index(kind), addr=a, bhen=1, data=d if write else 0,
                               achg=int(mid == "address"), dchg=int(mid == "data"), inh1=int(inh), inh2=int(inh),
                               noxack=int(not xack))))

    for i in range(10):
        await one("write %d" % i, "mw", rng.randrange(0xC0000, 0x100000), rng.randrange(0x10000))
    await one("two commands", "mr", 0xC1234, 0, second="mw")
    await one("address moves", "ir", 0x00F0, 0, mid="address")
    await one("data moves", "iw", 0x00F2, 0x1234, mid="data")
    await one("INH1/, INH2/", "mr", 0xC5678, 0, inh=True)
    await one("no XACK/", "mw", 0xC9ABC, 0x5A5A, xack=False)
    for line in ("MRDC_lo", "BUSY_lo"):
        for _ in range(GLITCHES):
            await Timer(round(rng.uniform(300, 400), 3), unit="ns", round_mode="round")
            getattr(dut, line).value = 1
            await Timer(8, unit="ns")
            getattr(dut, line).value = 0
    await Timer(1, unit="us")
    return out


@cocotb.test()
async def capture_test(dut):
    """Two other masters run cycles of every kind, arbitrating by serial priority through the card's BPRN/ and BPRO/,
    with a memory board and an I/O board answering and every edge placed anywhere the spec allows. Every cycle is in
    the trace, in order, every field right and every time within a sample; every edge of BUSY/, CBRQ/, BPRN/, LOCK/,
    INIT/ and INT3/ is an event, BUSY/, CBRQ/ and BPRN/'s with where they fell after BCLK/'s falling edge."""
    watch = Watch(dut)
    watch.start()
    await power_up(dut, watch, bprn_toggles=False)
    f = dut.fpga
    while lv(f.mt_done) != "1":
        await Timer(5, unit="us")
    assert lv(f.cap_state) == "10", "not recording after the memory test (state %s)" % lv(f.cap_state)

    rng = random.Random(796)
    edges = ba.Edges("random", rng)
    lines = {n: ba.LineLog(getattr(dut, n + "_n")) for n in ("BUSY", "CBRQ", "BPRN", "INIT", "LOCK", "INT3")}
    bclk = ba.BclkLog(dut)
    cocotb.start_soon(ba.bclk_source(dut, BCLK_NS, BCLK_LOW))
    cocotb.start_soon(cclk_source(dut, CCLK_NS, CCLK_LOW))
    slaves = ba.Slaves(dut, edges, rng, MEM, IO_PORTS)
    cocotb.start_soon(slaves.run())
    pins, log = ba.Pins(dut), []
    masters = [ba.Master(dut, i, ba.Work(rng), edges, pins, lambda name: make_cycle(rng, name), log)
               for i in range(2)]
    dut.bprn_oe.value = 1
    ba.serial_priority([ba.Slot("m0", dut.m0_BPRN_n, dut.m0_BPRO_n, dut.m0_BREQ_n),
                        ba.Slot("card", dut.bprn_drv, dut.BPRO_n, dut.BREQ_n),
                        ba.Slot("m1", dut.m1_BPRN_n, dut.m1_BPRO_n, dut.m1_BREQ_n)], edges, rng)
    await Timer(1, unit="us")
    t_go = ba.now()
    for m in masters:
        m.start()

    await Timer(40, unit="us")
    dut.INIT_lo.value = 1          # another board's reset
    await Timer(3, unit="us")
    dut.INIT_lo.value = 0
    await Timer(30, unit="us")
    dut.INT3_lo.value = 1
    await Timer(20, unit="us")
    dut.INT3_lo.value = 0
    await Timer(150, unit="us")
    for m in masters:
        m.work.stop()
    await Timer(30, unit="us")
    assert not any(m.req or m.owner for m in masters), "a master still has the bus"
    rules = await rule_breakers(dut, rng)
    assert lv(f.cap_drained) == "1", "the trace isn't all in the SDRAM"
    watch.check()

    # The trace
    n = int(dut.ntrace.value)
    assert int(dut.trace_misplaced.value) == 0, "%d records went to the wrong block" % int(dut.trace_misplaced.value)
    recs = [decode(int(dut.trace[i].value)) for i in range(n)]
    assert [r.get("type") for r in recs[:2]] == ["start", "trigger"], "the trace starts %s" % recs[:2]
    bad = [r for r in recs if r["kind"] == "marker" and r["type"] != "start" and r["type"] != "trigger"]
    assert not bad, "markers: %s" % bad[:3]
    assert all(r.get("rest", 0) == 0 for r in recs), "unused bits set"
    t_read = ba.now()
    cyc = cyc_all = [r for r in recs if r["kind"] == "cycle"]
    evs = [r for r in recs if r["kind"] == "event"]

    # The rule breakers, last
    assert len(cyc) == len(log) + len(rules), "%d cycles recorded, %d run" % (len(cyc), len(log) + len(rules))
    for r, (what, want) in zip(cyc[len(log):], rules):
        got = {k: r[k] for k in want}
        assert got == want, "%s: recorded %s, want %s" % (what, got, want)
    cyc = cyc[:len(log)]

    # Cycles, in order. The FPGA's times are its clock count; the offset to the bench's is fixed.
    log.sort(key=lambda c: c.t_cmd)
    offset = sorted(r["time"] * 10 - c.t_cmd / ba.NS for r, c in zip(cyc, log))[len(log) // 2]
    errors, kinds = [], set()
    tol = 12.0  # ns: a sample, and the buffers' skew

    def near(got_clocks: int, want_ns: float) -> bool:
        return abs(got_clocks * 10 - want_ns) <= tol

    for r, c in zip(cyc, log):
        kinds.add(c.kind)
        e = []
        if r["cmd"] != ba.CMDS.index(c.kind):
            e.append("command %d" % r["cmd"])
        if r["addr"] != c.addr or r["bhen"] != c.bhen or r["lock"] != c.lock or r["inh1"] or r["inh2"]:
            e.append("address %06x BHEN/ %d LOCK/ %d" % (r["addr"], r["bhen"], r["lock"]))
        if r["achg"] or r["dchg"]:
            e.append("flagged changed")
        if not near(r["time"], c.t_cmd / ba.NS + offset):
            e.append("time off by %.1f ns" % (r["time"] * 10 - c.t_cmd / ba.NS - offset))
        if not near(r["width"], (c.t_end - c.t_cmd) / ba.NS):
            e.append("width %d" % r["width"])
        if c.t_xack is None:
            if not r["noxack"] or r["xd"] or r["rel"]:
                e.append("no XACK/ not shown")
            if c.kind in ("mw", "iw") and r["data"] != ba.word(c):
                e.append("data %04x" % r["data"])
        else:
            t_x, t_rel = slaves.answers[c.t_cmd]
            if r["noxack"] or not near(r["xd"], (c.t_xack - c.t_cmd) / ba.NS):
                e.append("XACK/ delay %d noxack %d, want %.1f ns" % (r["xd"], r["noxack"], (c.t_xack - c.t_cmd) / ba.NS))
            if not near(r["rel"], (t_rel - c.t_end) / ba.NS):
                e.append("release %d, want %.1f ns" % (r["rel"], (t_rel - c.t_end) / ba.NS))
            if r["data"] != ba.word(c):
                e.append("data %04x" % r["data"])
        if e:
            errors.append("%s %s %05x at %.0f ns: %s, want %04x" % (c.master, c.kind, c.addr, c.t_cmd / ba.NS,
                                                                    "; ".join(e), ba.word(c)))
    assert not errors, "%d cycles wrong, first: %s" % (len(errors), errors[:5])
    assert kinds == set(ba.CMDS), "no %s cycles" % (set(ba.CMDS) - kinds)
    assert sum(c.t_xack is None for c in log) >= 3 and sum(c.lock for c in log) >= 3

    # Events, line by line: each edge once, at its time; BUSY/, CBRQ/, BPRN/'s since BCLK/ when alone in its event
    period = 101.3
    for name, ll in lines.items():
        b = EVENT_LINES.index(name)
        got = [(r["time"] * 10 - offset, field(r["levels"], b, 1), r) for r in evs if field(r["changed"], b, 1)]
        want = [(t / ba.NS, v) for t, v in ll.changes if t >= t_go]
        for i in range(len(want) - 2, -1, -1):  # pulses under 10 ns are glitches
            if i + 1 < len(want) and want[i + 1][0] - want[i][0] < 10:
                del want[i:i + 2]
        assert [g[1] for g in got] == [w[1] for w in want], "%s/: events %s, edges %s" % (
            name, [g[1] for g in got][:20], [w[1] for w in want][:20])
        ll.want = want
        for (tg, _, r), (tw, _) in zip(got, want):
            if name.startswith("INT"):
                continue  # through the shift registers, a frame at a time
            assert abs(tg - tw) <= tol, "%s/ edge at %.1f ns recorded at %.1f" % (name, tw, tg)
            if b < 3 and r["changed"] == 1 << b:
                fall = max(t for t in bclk.falls if t <= tw * ba.NS + 3 * ba.NS) / ba.NS
                d = r["since"] * 5 - (tw - fall)
                d = min(abs(d), abs(d - period), abs(d + period))
                assert d <= 7, "%s/ %.1f ns after BCLK/, recorded as %d samples" % (name, tw - fall, r["since"])
        assert len(want) >= (2 if name in ("INIT", "INT3") else 20), "only %d %s/ edges" % (len(want), name)
    await check_stats(dut, log, cyc_all, evs, lines, t_read)
    dut._log.info("%d records: %d cycles, %d events", n, len(cyc), len(evs))


async def check_stats(dut, log, cyc, evs, lines, t_read) -> None:
    """The statistics against what the bench made and what the trace holds (docs/gateware.md, Statistics)."""
    # BCLK/ and CCLK/, over 1024 periods, in 5 ns samples
    for base, period, low in ((0x08, BCLK_NS, BCLK_LOW), (0x0C, CCLK_NS, CCLK_LOW)):
        total, lows, ext, windows = [await stat(dut, base + i) for i in range(4)]
        assert windows >= 1, "no window of periods finished"
        mean = total / 1024 * 5
        assert abs(mean - period) < 0.1, "period %.2f ns, want %.2f" % (mean, period)
        assert abs(lows / total - low) < 0.01, "low %.3f of the period, want %.3f" % (lows / total, low)
        lo, hi = (ext & 0xFFFF) * 5, (ext >> 16) * 5
        step = 5 if base == 0x08 else 10
        assert period - step <= lo <= period <= hi <= period + step, "periods %d-%d ns, want %.1f" % (lo, hi, period)

    # Time each line spent low: within a sample per edge
    t_all = await stat48(dut, 0x00)
    for addr, name in ((0x02, "BUSY"), (0x04, "CBRQ"), (0x06, "BPRN")):
        ch = lines[name].want
        low_ns = sum((ch[i + 1][0] if i + 1 < len(ch) else t_read / ba.NS) - ch[i][0]
                     for i in range(len(ch)) if ch[i][1] == 1)
        got = await stat48(dut, addr) * 10
        assert abs(got - low_ns) <= 10 * len(ch) + 20, "%s/ low %d ns, want %.0f" % (name, got, low_ns)
        assert got < t_all * 10

    # Cycles: counts per command, with XACK/, and XACK/ times, against the trace's (each checked against the bench)
    for k in range(5):
        mine = [r for r in cyc if r["cmd"] == k]
        base = 0x20 + 8 * k
        n, nx, ext = await stat48(dut, base), await stat(dut, base + 2), await stat(dut, base + 3)
        xsum = await stat48(dut, base + 4)
        xs = [r["xd"] for r in mine if not r["noxack"]]
        assert n == len(mine) and nx == len(xs), "%s: %d cycles, %d with XACK/; the trace has %d, %d" % (
            ba.CMDS[k], n, nx, len(mine), len(xs))
        if xs:
            assert ext == (max(xs) << 16 | min(xs)) and xsum == sum(xs), "%s: XACK/ times %x, sum %d" % (
                ba.CMDS[k], ext, xsum)
        for b in range(17):  # the histogram: 0, 1, 2-3, 4-7, ...
            a = 0x400 + 2 * (k * 32 + b)
            got = await stat(dut, a) | await stat(dut, a + 1) << 32
            want = sum(1 for x in xs if x.bit_length() == b)
            assert got == want, "%s: XACK/ histogram bin %d holds %d, want %d" % (ba.CMDS[k], b, got, want)
    assert await stat(dut, 0x1F) == sum(r["cmd"] == 5 for r in cyc) == 1
    assert await stat(dut, 0x1A) == sum(r["noxack"] for r in cyc)
    assert await stat(dut, 0x1B) == sum(r["achg"] or r["dchg"] for r in cyc) == 2
    assert await stat(dut, 0x1C) == sum(r["lock"] for r in cyc) == sum(c.lock for c in log)
    assert await stat(dut, 0x1D) == await stat(dut, 0x1E) == 1
    xr = [r for r in cyc if not r["noxack"] and r["cmd"] < 5]
    ext = await stat(dut, 0x18)
    assert ext == (max(r["rel"] for r in xr) << 8 | min(r["rel"] for r in xr)), "XACK/ release %x" % ext
    cmph = [r["width"] - r["xd"] for r in xr]
    assert await stat(dut, 0x19) == (max(cmph) << 16 | min(cmph)), "command after XACK/"

    # Edges after BCLK/: each line's edges, each way, in 5 ns bins, against the trace's events
    for i, name in enumerate(("BUSY", "CBRQ", "BPRN")):
        for released in (0, 1):
            mine = [e for e in evs if field(e["changed"], i, 1) and field(e["levels"], i, 1) != released]
            got = []
            for b in range(32):
                a = 0x400 + 2 * (256 + (i * 2 + released) * 32 + b)
                got.append(await stat(dut, a) | await stat(dut, a + 1) << 32)
            want = [0] * 32
            for e in mine:
                want[min(e["since"], 31)] += 1
            shared = sum(1 for e in mine if e["changed"] & 7 != 1 << i)  # positions may differ by a sample
            assert sum(got) == len(mine), "%s/ %s: %d edges in the histogram, %d in the trace" % (
                name, "rising" if released else "falling", sum(got), len(mine))
            assert sum(abs(g - w) for g, w in zip(got, want)) <= 2 * shared, "%s/ histogram %s, want %s" % (
                name, got, want)

    # Glitches: only the ones made; INIT/; nothing missed or lost
    for i, name in enumerate(GLITCH_LINES):
        g = await stat(dut, 0x50 + i)
        if name == "BUSY":
            assert g == GLITCHES, "BUSY/: %d glitches, want %d" % (g, GLITCHES)
        elif name == "MRDC":
            assert 1 <= g <= GLITCHES, "MRDC/: %d glitches of %d (each 8 ns, so seen by one sample or none)" % (
                g, GLITCHES)
        else:
            assert g == 0, "%s/: %d glitches" % (name, g)
    assert await stat(dut, 0x10) == 1 and await stat(dut, 0x11) == 0, "INIT/ assertions"
    b = EVENT_LINES.index("INIT")
    t_init = [e["time"] for e in evs if field(e["changed"], b, 1)]  # low, high: the trace's own times
    w = await stat(dut, 0x12)
    assert w == t_init[1] - t_init[0] and await stat(dut, 0x14) == await stat(dut, 0x15) == w, \
        "INIT/ held %d clocks, the trace says %d" % (w, t_init[1] - t_init[0])
    assert await stat(dut, 0x16) == 0 and await stat(dut, 0x17) == 0, "histogram updates missed, or records lost"


# ---- the host link --------------------------------------------------------------------------------------------------

BIT_NS = 40.0  # tb_card.v: UART_DIV 4


class Host:
    """The host's end of the iCELink serial port, with analyzer.py's protocol: sends on host_tx, receives UART_TX."""

    def __init__(self, dut):
        self.dut = dut
        self.rx = bytearray()
        self.framing = 0
        cocotb.start_soon(self._receive())

    async def _receive(self) -> None:
        tx = self.dut.UART_TX
        while True:
            await FallingEdge(tx)
            await Timer(BIT_NS / 2, unit="ns")
            if lv(tx) != "0":
                continue
            b = 0
            for i in range(8):
                await Timer(BIT_NS, unit="ns")
                assert lv(tx) in "01", "UART_TX is %s" % lv(tx)
                b |= int(lv(tx)) << i
            await Timer(BIT_NS, unit="ns")
            if lv(tx) != "1":
                self.framing += 1
            self.rx.append(b)

    async def send(self, data: bytes) -> None:
        for b in data:
            for bit in [0] + [(b >> i) & 1 for i in range(8)] + [1]:
                self.dut.host_tx.value = bit
                await Timer(BIT_NS, unit="ns")

    async def raw(self, data: bytes, timeout_us: float = 3000) -> bytes:
        """Send bytes, return the whole reply (b'' if none comes)."""
        self.rx.clear()
        await self.send(data)
        t0 = cocotb.utils.get_sim_time("us")
        while len(self.rx) < 4 or len(self.rx) < an.reply_size(self.rx):
            await Timer(1, unit="us")
            if cocotb.utils.get_sim_time("us") - t0 > timeout_us:
                return bytes(self.rx)
        await Timer(1, unit="us")
        assert self.framing == 0, "%d bytes from the card with a low stop bit" % self.framing
        return bytes(self.rx)

    async def ask(self, cmd: str, args: bytes = b"") -> bytes:
        return an.parse_reply(await self.raw(an.command(cmd, args)), cmd)

    async def status(self) -> dict:
        return an.decode_status(await self.ask("s"))

    async def words(self, addr: int, n: int) -> list[int]:
        return list(struct.unpack("<%dI" % n, await self.ask("t", struct.pack("<HH", addr, n))))

    async def memtest(self, blocks: int) -> dict:
        """The memory test from the host, to its end (watched in the RTL, to save the polls), and its status."""
        await self.ask("m", struct.pack("<I", blocks))
        f = self.dut.fpga
        while lv(f.mt_pend) == "1" or lv(f.mt_busy) == "1":
            await Timer(2, unit="us")
        return await self.status()


async def cycle(dut, kind: str, a: int, d: int = 0) -> dict:
    """One cycle straight onto the quiet bus, well inside the spec: the address (and write data) 60 ns ahead of a
    260 ns command, a slave's read data 100 ns into it and XACK/ 50 ns later; and what its record must hold."""
    write = kind in ("mw", "iw")
    dut.om_a.value, dut.om_bhen.value, dut.om_a_oe.value = a, 1, 1
    if write:
        dut.om_d.value, dut.om_d_oe.value = d, 0xFFFF
    await Timer(60, unit="ns")
    dut.om_cmd.value = 1 << ba.CMDS.index(kind)
    await Timer(100, unit="ns")
    if not write:
        dut.sl_d.value, dut.sl_d_oe.value = d, 0xFFFF
    await Timer(50, unit="ns")
    dut.sl_xack.value = 1
    await Timer(110, unit="ns")
    dut.om_cmd.value = 0
    await Timer(30, unit="ns")
    dut.sl_xack.value = 0
    dut.om_a_oe.value = dut.om_d_oe.value = dut.sl_d_oe.value = 0
    await Timer(300, unit="ns")
    return dict(cmd=ba.CMDS.index(kind), addr=a, data=d)


def tap(dut) -> list[bytes]:
    """The records that went to the SDRAM since the bench last zeroed the tap (tb_card.v)."""
    return [int(dut.trace[i].value).to_bytes(16, "little") for i in range(int(dut.ntrace.value))]


def zero_tap(dut) -> None:
    dut.ntrace.value = 0
    dut.trace_misplaced.value = 0


@cocotb.test()
async def link_test(dut):
    """The host link, analyzer.py's protocol on the serial pins: the status; the statistics word for word against
    stats.v's port (registers, both kinds of histogram, a whole 4 KB reply); the trace word for word against what
    went to the SDRAM, also from past the ring's end; a wrong CRC, an unknown command, a command cut short; counts
    too large; clear."""
    watch = Watch(dut)
    watch.start()
    await power_up(dut, watch, bprn_toggles=False)
    f = dut.fpga
    while lv(f.mt_done) != "1":
        await Timer(5, unit="us")
    cocotb.start_soon(ba.bclk_source(dut, BCLK_NS, BCLK_LOW))  # every backplane has one; events time from it
    host = Host(dut)

    st = await host.status()
    now = int(f.now.value)
    assert st["state"] == "triggered" and st["drained"] and not st["wrapped"], "trace %s" % st["state"]
    assert st["ready"] and st["sdram_ready"] and st["mt_done"] and not st["mt_failed"] and not st["mt_running"]
    assert (st["aw"], st["mt_blocks"], st["uart_div"], st["clk_window"], st["sdram_phase"], st["phase"]) == \
        (21, 300, 4, 10, 35, 0), "status %s" % st
    cfg = st["cfg"]
    assert cfg.windows[0] == an.Window(0x3F) and cfg.events and cfg.trigger == "at-once" and \
        cfg.post == (1 << 21) - 2, "filter and trigger at power-up: %s" % cfg
    assert 0 < now - st["time"] < 5000, "status time %d, the RTL's %d after the reply" % (st["time"], now)

    # Some cycles of every kind, and BUSY/ pulses for the edge histograms
    rng = random.Random(5)
    made = []
    for i in range(15):
        kind = ba.CMDS[i % 5]
        a = rng.randrange(0x100000) if kind[0] == "m" else 0 if kind == "ia" else rng.randrange(0x10000)
        made.append(await cycle(dut, kind, a, rng.randrange(0x10000)))
    for _ in range(3):
        dut.BUSY_lo.value = 1
        await Timer(round(rng.uniform(200, 900), 3), unit="ns", round_mode="round")
        dut.BUSY_lo.value = 0
        await Timer(500, unit="ns")
    while int(f.st.bm.windows.value) < 1:  # BCLK/'s first 1024 periods
        await Timer(5, unit="us")
    # Statistics: registers, the XACK/ histograms, BUSY/'s edges, against stats.v's port
    # (the time and BCLK/'s totals run on: a window of 1024 periods closes every 104 us)
    regs = await host.words(0x000, 96)
    direct = [await stat(dut, a) for a in range(96)]
    live = (0x00, 0x08, 0x09, 0x0B)
    assert regs[0] < direct[0], "time %d through the link, then %d" % (regs[0], direct[0])
    assert [a for a in range(96) if a not in live and regs[a] != direct[a]] == [], \
        "registers through the link differ: %s" % ["%02x: %x, %x" % (a, regs[a], direct[a]) for a in range(96)
                                                    if a not in live and regs[a] != direct[a]][:5]
    assert regs[0x0B] >= 1 and abs(regs[0x08] * 5 / 1024 - BCLK_NS) < 0.1, "BCLK/ through the link"
    direct[:12] = regs[:12]
    assert [regs[0x20 + 8 * k] for k in range(5)] == [3] * 5, "cycles per command %s" % [
        regs[0x20 + 8 * k] for k in range(5)]
    for addr, n in ((0x400, 320), (0x600, 128)):
        got = await host.words(addr, n)
        want = [await stat(dut, addr + i) for i in range(n)]
        assert got == want, "histogram words from %03x differ at %s" % (
            addr, [i for i in range(n) if got[i] != want[i]][:5])
        assert any(want), "histogram words from %03x all 0" % addr
    big = await host.words(0x000, an.MAX_WORDS)  # a whole 4 KB reply (stats.v repeats 0x000-0x0FF up to 0x3FF)
    assert big[12:96] == direct[12:96] and not any(big[0x60:0x100]) and big[0x10C:0x160] == direct[12:96], \
        "the 1024-word readout"

    # The trace, against what went to the SDRAM; and from a block past the ring's end, which wraps
    st = await host.status()
    want = tap(dut)
    assert st["wp"] == len(want) == 2 + 15 + 6, "%d records in the ring, %d to the SDRAM" % (st["wp"], len(want))
    got = await host.ask("r", struct.pack("<IH", 0, len(want)))
    assert got == b"".join(want), "the trace read back differs from what was written"
    got = await host.ask("r", struct.pack("<IH", (1 << 21) + 3, 2))
    assert got == want[3] + want[4], "reading from past the ring's end"
    cyc = [r for r in map(an.decode_record, want) if r["kind"] == "cycle"]
    assert [{k: r[k] for k in ("cmd", "addr", "data")} for r in cyc] == made, "the cycles in the trace"

    # Garbled and refused
    bad = bytearray(an.command("s"))
    bad[-1] ^= 1
    r = await host.raw(bytes(bad))
    assert r[:4] == b"s\x01\x00\x00" and len(r) == 8, "a wrong CRC: %s" % r.hex()
    t0 = cocotb.utils.get_sim_time("us")
    r = await host.raw(b"z123")
    assert r[:4] == b"z\x02\x00\x00", "an unknown command: %s" % r.hex()
    assert cocotb.utils.get_sim_time("us") - t0 > 25.6, "answered before the line was quiet 64 byte times"
    r = await host.raw(b"t\x00", timeout_us=60)
    assert r == b"", "a command cut short was answered: %s" % r.hex()
    assert (await host.status())["state"] == "triggered"
    for cmd, args in (("t", struct.pack("<HH", 0, 1025)), ("r", struct.pack("<IH", 0, 257))):
        try:
            await host.ask(cmd, args)
            assert False, "%r with too large a count wasn't refused" % cmd
        except an.Refused as e:
            assert e.code == 4

    await host.ask("c")  # counts to 0, extremes to none seen (BCLK/'s run on)
    after = {a: await stat(dut, a) for a in range(2, 96) if a not in (0x08, 0x09, 0x0A, 0x0B)}
    none = {0x0E: 0xFFFF, 0x14: 0xFFFFFFFF, 0x18: 0xFF, 0x19: 0xFFFF, **{0x23 + 8 * k: 0xFFFF for k in range(5)}}
    want = {a: none.get(a, 0) for a in after}
    assert after == want, "statistics after clear: %s" % ["%02x: %x" % (a, v) for a, v in after.items()
                                                           if v != want[a]][:5]
    watch.check()


@cocotb.test()
async def arm_test(dut):
    """ARM from the host: filter windows (a memory range and an I/O range, writes only), events dropped, a trigger on
    a write of one value to one port; then INIT/ released as the trigger. Each time exactly the cycles that match are
    in the trace, and it stops after the set number of records from the trigger on. Then STOP."""
    watch = Watch(dut)
    watch.start()
    await power_up(dut, watch, bprn_toggles=False)
    f = dut.fpga
    while lv(f.mt_done) != "1":
        await Timer(5, unit="us")
    cocotb.start_soon(ba.bclk_source(dut, BCLK_NS, BCLK_LOW))
    host = Host(dut)

    cfg = an.Config([an.Window.parse("mw:C0000-DFFFF"), an.Window.parse("iw:F0-F1"), an.Window(0, 0, 0),
                     an.Window(0, 0, 0)], False, *an.parse_trigger("iw:F2=1234"), 5)
    zero_tap(dut)
    await host.ask("a", cfg.pack())
    st = await host.status()
    assert st["state"] == "armed" and st["cfg"].pack() == cfg.pack(), "after ARM: %s, %s" % (st["state"], st["cfg"])
    assert (lv(dut.LED_R), lv(dut.LED_G), lv(dut.LED_B)) == ("1", "1", "0"), "the LED isn't yellow armed"

    plan = [("mw", 0xC1000, 0x1111, 1), ("mw", 0xE0000, 0x2222, 0), ("mr", 0xC2000, 0x3333, 0),
            ("iw", 0x00F0, 0x4444, 1), ("iw", 0x00F1, 0x5555, 1), ("iw", 0x00F2, 0x1235, 0),
            ("ir", 0x00F2, 0x1234, 0), ("ia", 0, 0x0042, 0), ("mw", 0xBFFFF, 0x0001, 0),
            ("iw", 0x00F2, 0x1234, 1),                                                    # the trigger
            ("mw", 0xDFFFF, 0x6666, 1), ("mr", 0xC0000, 0x7777, 0), ("mw", 0xC0000, 0x8888, 1),
            ("iw", 0x00F0, 0x9999, 1), ("mw", 0xC0001, 0xAAAA, 1),                        # 5 from the trigger
            ("mw", 0xC0002, 0xBBBB, 1), ("iw", 0x00F1, 0xCCCC, 1)]                        # after the stop
    want = []
    for i, (kind, a, d, keep) in enumerate(plan):
        if i == 3:
            dut.INIT_lo.value = 1  # events, dropped
            await Timer(2, unit="us")
            dut.INIT_lo.value = 0
        c = await cycle(dut, kind, a, d)
        if keep:
            want.append(c)
    await Timer(2, unit="us")
    st = await host.status()
    assert st["state"] == "stopped" and st["drained"], "trace %s" % st["state"]
    assert (lv(dut.LED_R), lv(dut.LED_G), lv(dut.LED_B)) == ("0", "1", "1"), "the LED isn't cyan stopped"
    recs = [an.decode_record(r) for r in tap(dut)]
    assert int(dut.trace_misplaced.value) == 0
    assert [r.get("type") for r in recs if r["kind"] == "marker"] == ["start", "trigger"]
    assert not [r for r in recs if r["kind"] == "event"], "events kept"
    cyc = [{k: r[k] for k in ("cmd", "addr", "data")} for r in recs if r["kind"] == "cycle"]
    assert cyc == want[:len(want) - 2], "cycles in the trace:\n %s\nwant\n %s" % (cyc, want[:-2])
    trig = next(r for r in recs if r.get("type") == "trigger")
    tc = next(r for r in recs if r["kind"] == "cycle" and r["addr"] == 0xF2)
    assert 0 < trig["time"] - tc["time"] < tc["width"] + tc["rel"] + 10, "trigger at %d, its cycle at %d" % (
        trig["time"], tc["time"])
    assert await host.ask("r", struct.pack("<IH", 0, len(recs))) == b"".join(tap(dut))

    # INIT/ released: every cycle, events kept, 6 records from the trigger on: INIT/'s release, 5 cycles
    cfg = an.Config([an.Window(0x3F)] + [an.Window(0, 0, 0)] * 3, True, "init", None, 0, 0, 6)
    zero_tap(dut)
    await host.ask("a", cfg.pack())
    assert (await host.status())["state"] == "armed"
    await cycle(dut, "mw", 0x12345, 0x0F0F)
    dut.INIT_lo.value = 1
    await Timer(2, unit="us")
    dut.INIT_lo.value = 0
    await Timer(1, unit="us")
    for i in range(8):
        await cycle(dut, "ir", 0x0100 + i, i)
    await Timer(2, unit="us")
    st = await host.status()
    assert st["state"] == "stopped", "trace %s" % st["state"]
    recs = [an.decode_record(r) for r in tap(dut)]
    kinds = [(r["kind"], r.get("type") or r.get("addr") or r.get("levels")) for r in recs]
    rest = [r for r in recs if r["kind"] != "marker"]
    b = EVENT_LINES.index("INIT")
    assert [r["kind"] for r in rest] == ["cycle", "event", "event"] + ["cycle"] * 5, "the trace: %s" % kinds
    assert [field(r["levels"], b, 1) for r in rest[1:3]] == [1, 0], "INIT/'s events: %s" % kinds
    assert [r["addr"] for r in rest[3:]] == list(range(0x100, 0x105)), "the cycles after INIT/: %s" % kinds
    trig = next(r for r in recs if r.get("type") == "trigger")
    assert abs(trig["time"] - rest[2]["time"]) <= 4, "trigger at %d, INIT/ released at %d" % (
        trig["time"], rest[2]["time"])

    # At once, the whole ring; STOP
    await host.ask("a", an.Config([an.Window(0x3F)] + [an.Window(0, 0, 0)] * 3, True, "at-once", None, 0, 0,
                                  (1 << 21) - 2).pack())
    assert (await host.status())["state"] == "triggered"
    await host.ask("x")
    st = await host.status()
    assert st["state"] == "stopped" and st["drained"] and st["wp"] == 2, "after STOP: %s, %d records" % (
        st["state"], st["wp"])
    watch.check()


@cocotb.test()
async def phase_test(dut):
    """The memory test from the host: the trace forgets the ring, the SDRAM is initialised again and the test runs
    (the SDRAM's rules all kept); commands that need the SDRAM refused meanwhile. Then memtest --sweep's steps: the
    test at each of the 48 phases of the SDRAM's clock; the passes are one run that includes the built phase, the
    clock is back where it started after 48 steps, and the test passes there again with no timing missed."""
    watch = Watch(dut)
    watch.start()
    await power_up(dut, watch, bprn_toggles=False)
    f, m = dut.fpga, dut.sdram
    while lv(f.mt_done) != "1":
        await Timer(5, unit="us")
    cocotb.start_soon(ba.bclk_source(dut, BCLK_NS, BCLK_LOW))
    host = Host(dut)
    st = await host.status()
    assert st["state"] == "triggered"
    built = 7.5 * st["sdram_phase"]

    st = await host.memtest(64)
    assert st["mt_done"] and not st["mt_failed"] and st["mt_blocks"] == 64, "memtest from the host: %s" % st
    assert st["state"] == "idle" and st["wp"] == 0 and not st["wrapped"] and st["lost"] == 0, "the trace after it"
    assert (lv(dut.LED_R), lv(dut.LED_G), lv(dut.LED_B)) == ("0", "0", "0"), "the LED isn't dark when idle"
    watch.check()

    await host.ask("m", struct.pack("<I", 300))
    for cmd, args in (("r", struct.pack("<IH", 0, 1)), ("m", struct.pack("<I", 1)),
                      ("a", an.Config([an.Window(0x3F)] + [an.Window(0, 0, 0)] * 3).pack())):
        try:
            await host.ask(cmd, args)
            assert False, "%r while the memory test runs wasn't refused" % cmd
        except an.Refused as e:
            assert e.code == 3
    assert lv(f.mt_busy) == "1" and lv(dut.LED_B) == "1"
    while lv(f.mt_busy) == "1":
        await Timer(5, unit="us")
    watch.check()

    passed = []
    for i in range(an.PHASE_STEPS):
        st = await host.memtest(32)
        assert st["phase"] == i
        passed.append(not st["mt_failed"])
        await host.ask("p")
    assert (await host.status())["phase"] == 0 and int(f.pll.pll.steps.value) == an.PHASE_STEPS
    length, first, mid = an.sweep_window(passed)
    dut._log.info("passes %s from %.1f°: %d steps (%.1f°) from %+d, middle %+d (%.1f°)",
                  "".join("#" if p else "." for p in passed), built, length, 7.5 * length, first, mid,
                  (built + 7.5 * mid) % 360)
    assert passed[0], "the built phase failed"
    assert 0 < length < an.PHASE_STEPS and sum(passed) == length, "passes not one run: %s" % passed

    v = int(m.violations.value)
    st = await host.memtest(300)
    assert not st["mt_failed"] and int(m.violations.value) == v, "back at %.1f°: %d timing misses" % (built,
        int(m.violations.value) - v)
    assert int(m.errors.value) == 0 and int(dut.dq_clash.value) == 0, "SDRAM rules broken or DQ driven from both ends"


@cocotb.test()
async def stuck_test(dut):
    """A command line no board drives and nothing pulls up, which the receiver's bus-hold keeps low (INTA/ on the
    NRM): low but not stuck at first, stuck after STUCK_CLOCKS (200 us in tb_card.v), and the cycle it held open is
    dropped; meanwhile every other command's cycles are recorded and counted; high again, it's a command like the
    rest."""
    watch = Watch(dut)
    watch.start()
    await power_up(dut, watch, bprn_toggles=False)
    f = dut.fpga
    while lv(f.mt_done) != "1":
        await Timer(5, unit="us")
    cocotb.start_soon(ba.bclk_source(dut, BCLK_NS, BCLK_LOW))
    host = Host(dut)
    zero_tap(dut)
    inta = 1 << ba.CMDS.index("ia")

    dut.INTA_lo.value = 1
    await Timer(5, unit="us")
    st = await host.status()
    assert (st["cmds_low"], st["cmds_stuck"]) == (inta, 0), "INTA/ low 5 us: low %x, stuck %x" % (
        st["cmds_low"], st["cmds_stuck"])
    await Timer(200, unit="us")
    st = await host.status()
    assert (st["cmds_low"], st["cmds_stuck"]) == (inta, inta), "INTA/ low 250 us: low %x, stuck %x" % (
        st["cmds_low"], st["cmds_stuck"])

    rng = random.Random(7)
    made = []
    for kind in ("mr", "mw", "ir", "iw"):
        a = rng.randrange(0x100000) if kind[0] == "m" else rng.randrange(0x10000)
        made.append(await cycle(dut, kind, a, rng.randrange(0x10000)))
    dut.INTA_lo.value = 0
    await Timer(2, unit="us")
    st = await host.status()
    assert (st["cmds_low"], st["cmds_stuck"]) == (0, 0), "INTA/ high again: low %x, stuck %x" % (
        st["cmds_low"], st["cmds_stuck"])
    for kind in ("ia", "mr"):
        made.append(await cycle(dut, kind, 0 if kind == "ia" else rng.randrange(0x100000), rng.randrange(0x10000)))
    await Timer(2, unit="us")

    cyc = [r for r in map(an.decode_record, tap(dut)) if r["kind"] == "cycle"]
    assert [{k: r[k] for k in ("cmd", "addr", "data")} for r in cyc] == made, "cycles in the trace: %s" % [
        (r["cmd"], hex(r["addr"])) for r in cyc]
    counts = [await stat(dut, 0x20 + 8 * k) for k in range(5)]
    assert counts == [2, 1, 1, 1, 1], "cycles per command %s" % counts
    watch.check()
