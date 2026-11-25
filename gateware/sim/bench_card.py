"""The analyzer on the carrier: power-up, bring-up, and every bus line reaching the RTL (docs/gateware.md, Bench).

Run through run_tests.py, which gives each test its own simulation, so each starts cold:
  - power_up: B14, B16, B18 and the bring-up order, with BPRN/ toggling throughout;
  - inputs: each bus line pulled low on its own reaches its own signal in the RTL and no other, through the
    netlist's buffers and pin map;
  - init_from_bus: another board's INIT/ is seen and doesn't reset the card;
  - sdram: the SDRAM's power-up and memtest.v, against the data sheet's timing (is42s16.v).
Every test also fails on any SDRAM rule or timing broken, or both ends driving its data lines.
"""

from __future__ import annotations

import random

import cocotb
from cocotb.triggers import Edge, FallingEdge, ReadOnly, RisingEdge, Timer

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
        await check(line, 3000 if line.startswith("INT") else 60)
        lo(dut, line).value = 0
        await Timer(3000 if line.startswith("INT") else 60, unit="ns")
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
    in time, refreshes on time, and exactly the commands the test needs."""
    watch = Watch(dut)
    watch.start()
    await power_up(dut, watch)
    f, m = dut.fpga, dut.sdram
    t0 = cocotb.utils.get_sim_time("us")
    while lv(f.mt_done) != "1":
        await Timer(5, unit="us")
        assert cocotb.utils.get_sim_time("us") - t0 < 400, "memtest not done after 400 us"
    assert lv(m.ready) == "1", "the SDRAM's power-up sequence didn't finish"
    assert int(f.mt_bad.value) == 0, "memtest: %d blocks bad, data lines %s, first at block %d" % (
        int(f.mt_bad.value), lv(f.mt_bad_bits), int(f.mt_first_bad.value))
    blocks = 22 + 2 * 300  # the address walk (21 address bits and block 0), then two passes over 300 blocks
    assert int(m.writes.value) == int(m.reads.value) == 8 * blocks, "%d writes, %d reads, for %d blocks" % (
        int(m.writes.value), int(m.reads.value), blocks)
    assert int(m.evictions.value) == 0, "the model lost rows; the test didn't check what it wrote"
    gap = float(m.max_ref_gap.value)
    assert 7000 < gap <= 7812.5, "longest time between refreshes %.0f ns" % gap
    assert lv(dut.LED_G) == "1" and lv(dut.LED_B) == "0" and lv(dut.LED_R) == "0"
    watch.check()
