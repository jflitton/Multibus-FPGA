# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

"""The 215 role on the carrier (docs/gateware.md, 215 role), with tb_card.v built with ROLE_215. Run through
run_tests.py, which gives each test its own simulation.

The rest of the system: a memory board (bus_agents.Slaves) holding the host's control blocks and buffers; the host,
writing the wake-up port as the CPIO (a byte on DAT0-7) or the SPU (an odd byte on DAT8-F) through bus_agents.Master,
above the card in a serial priority chain; and a microSD card in SPI mode (SdCard) holding the disk image. The checks
follow the MAME model that boots iNDX (nrm-mame's isbc215_cmd.cpp), the 215B's firmware and its trace:
  - ops: the first channel attention, Initialize of units 0-3 (answered within 50 us; 1-3 not ready, as the 215B's
    firmware posts a unit with no drive, unless the table is zeros), Diagnostic and its interrupt, the status semaphore wait, hard errors and
    Transfer Status (the manual's layout and error bits), an unknown function, and the serial log;
  - data: Read across a track into an odd buffer address, Write with a short last sector, both read back, and Buffer
    I/O in and out;
  - fat: images as HD0*.img to HD3*.img files on a FAT32 card (Fat32): the scan's choices and log lines, each unit
    reading and writing its own file, its bounds, and geometry from Initialize's table;
  - csu: the CSU role beside the 215 (tb_card.v builds it with CSU 1; the memory board then sits below 60000, and in
    this test below 30000 and at 40000-5FFFF): the 8741, the map, memory for 8- and 16-bit masters, and the 215's own
    transfers into the map.
The first two and the last use a raw card (block 0 doesn't end in 55AAh), which is unit 0.
"""

from __future__ import annotations

import random

import cocotb
from cocotb.triggers import FallingEdge, RisingEdge, Timer

import bus_agents as ba

NS = ba.NS
WUA = 0x2063
WUB = WUA * 16
MEM = (0x20000, 0x60000)                      # below the CSU role's 60000-DFFFF
CYLS, HEADS, SECTORS = 525, 5, 23
CCB, CIB, IOPB = 0x20A98, 0x20AC8, 0x20AF8   # as the boot ROM lays them out (20A0:0098, CIB + 4 at 20A0:00CC)
TABLE = 0x20BD9                               # the boot ROM's drive table, at an odd address
UART_BIT = 40                                 # ns: 25 Mbaud (UART_DIV 4)
INT_US = 2                                    # the INT lines' shift registers: two 0.9 us frames (sr_int.v)


def image_byte(lba: int, i: int) -> int:
    return (lba * 7 + i * 13 + (lba >> 8)) & 0xFF


def lba_of(cyl: int, head: int, sector: int) -> int:
    return (cyl * HEADS + head) * SECTORS + sector


def lv(h) -> str:
    return str(h.value).lower()


class SdCard:
    """A microSD card in SPI mode: CMD0, CMD8, CMD55 + ACMD41 (ready at the second), CMD58 (SDHC: block addresses),
    CMD16, CMD17 and CMD24. It takes MOSI at SCLK's rising edge and changes DAT0 5 ns after its falling edge."""

    def __init__(self, dut, sdhc: bool = True, image=None):
        self.dut, self.sdhc, self.image = dut, sdhc, image
        self.blocks: dict[int, bytes] = {}
        self.reads: list[int] = []
        self.writes: list[int] = []
        self.q: list[int] = []
        self.cmd: list[int] = []
        self.idle, self.app, self.acmd41 = True, False, 0
        self.state, self.wlba, self.wbuf = "cmd", 0, bytearray()
        self.inb = self.inpos = self.outpos = 0
        self.outb = 0xFF

    def block(self, lba: int) -> bytes:
        if lba in self.blocks:
            return self.blocks[lba]
        if self.image:
            return self.image.block(lba)
        return bytes(image_byte(lba, i) for i in range(512))

    def start(self) -> None:
        cocotb.start_soon(self._cs())
        cocotb.start_soon(self._rx())
        cocotb.start_soon(self._tx())

    def selected(self) -> bool:
        return lv(self.dut.mc_cs_n) == "0"

    async def _cs(self) -> None:
        d = self.dut
        while True:
            await d.mc_cs_n.value_change
            self.inb = self.inpos = self.outpos = 0
            if self.selected():
                self.outb = self.q.pop(0) if self.q else 0xFF
                d.mc_miso.value = self.outb >> 7
                d.mc_miso_oe.value = 1
            else:
                d.mc_miso_oe.value = 0

    async def _rx(self) -> None:
        d = self.dut
        while True:
            await RisingEdge(d.SD_CLK)
            if not self.selected():
                continue
            self.inb = (self.inb << 1 | int(lv(d.mc_mosi) == "1")) & 0xFF
            self.inpos += 1
            if self.inpos == 8:
                self.inpos = 0
                self.byte(self.inb)

    async def _tx(self) -> None:
        d = self.dut
        while True:
            await FallingEdge(d.SD_CLK)
            if not self.selected():
                continue
            self.outpos += 1
            if self.outpos == 8:
                self.outpos = 0
                self.outb = self.q.pop(0) if self.q else 0xFF
            await Timer(5, unit="ns")
            d.mc_miso.value = (self.outb >> (7 - self.outpos)) & 1

    def byte(self, b: int) -> None:
        if self.state == "wtoken":
            if b == 0xFE:
                self.state, self.wbuf = "wdata", bytearray()
            return
        if self.state == "wdata":
            self.wbuf.append(b)
            if len(self.wbuf) == 514:
                self.blocks[self.wlba] = bytes(self.wbuf[:512])
                self.writes.append(self.wlba)
                self.q += [0x05, 0x00, 0x00, 0x00, 0xFF]   # accepted, busy three bytes, done
                self.state = "cmd"
            return
        if not self.cmd and b & 0xC0 != 0x40:
            return
        self.cmd.append(b)
        if len(self.cmd) == 6:
            self.command(self.cmd)
            self.cmd = []

    def command(self, f: list[int]) -> None:
        idx, arg = f[0] & 0x3F, int.from_bytes(bytes(f[1:5]), "big")
        r1 = 0x01 if self.idle else 0x00
        r = [0xFF]                                         # NCR: a byte before the reply
        if idx == 0:
            assert f[5] == 0x95, "CMD0 CRC %02X" % f[5]
            self.idle, self.acmd41 = True, 0
            r.append(0x01)
        elif idx == 8:
            assert f[5] == 0x87, "CMD8 CRC %02X" % f[5]
            r += [r1, 0x00, 0x00, 0x01, arg & 0xFF]
        elif idx == 55:
            r.append(r1)
        elif idx == 41 and self.app:
            self.acmd41 += 1
            if self.acmd41 >= 2:
                self.idle = False
            r.append(0x01 if self.idle else 0x00)
        elif idx == 58:
            r += [r1, 0xC0 if self.sdhc else 0x80, 0xFF, 0x80, 0x00]
        elif idx == 16:
            r.append(r1)
        elif idx == 17:
            lba = arg if self.sdhc else arg // 512
            self.reads.append(lba)
            r += [0x00, 0xFF, 0xFF, 0xFE] + list(self.block(lba)) + [0x12, 0x34]
        elif idx == 24:
            self.wlba = arg if self.sdhc else arg // 512
            self.state = "wtoken"
            r.append(0x00)
        else:
            r.append(r1 | 0x04)                            # illegal command
        self.app = idx == 55
        self.q += r


class Fat32:
    """A FAT32 card as macOS formats one: a partition table with one FAT32 partition, its boot sector, two FATs, and
    a root directory over two clusters that aren't adjacent. add() puts a file in the root directory, with a long
    name (LFN entries) unless `lfn` is False; block k of a file reads as image_byte(100000 * seed + k)."""

    SPC = 8                                       # sectors a cluster

    def __init__(self, part: int = 2048, rsv: int = 32, clusters: int = 4096):
        self.part, self.rsv = part, rsv
        self.fatsz = ((clusters + 2) * 4 + 511) // 512
        self.fat_lba = part + rsv
        self.data_lba = self.fat_lba + 2 * self.fatsz
        self.fat = [0x0FFFFFF8, 0x0FFFFFFF] + [0] * clusters
        self.root = [2, 9]                        # the root directory: cluster 2, then 9
        self.fat[2], self.fat[9] = 9, 0x0FFFFFFF
        self.next = 16
        self.dir: list[list[bytes]] = [[], []]
        self.files: dict[str, tuple[list[int], int, int]] = {}   # long name: (clusters, size, seed)
        self.owner: dict[int, tuple[int, int]] = {}            # cluster: (seed, its index in the file)

    def clus_lba(self, c: int) -> int:
        return self.data_lba + (c - 2) * self.SPC

    def add(self, long: str, short: str, size: int, where: int = 0, lfn: bool = True, attr: int = 0x20,
            fragment: bool = False, deleted: bool = False) -> None:
        n = max(1, -(-size // (512 * self.SPC))) if size or attr & 0x10 else 0
        if fragment:                              # two runs, apart
            first = list(range(self.next, self.next + n // 2))
            self.next += n // 2 + 3
            chain = first + list(range(self.next, self.next + n - n // 2))
            self.next += n - n // 2
        else:
            chain = list(range(self.next, self.next + n))
            self.next += n
        for a, b in zip(chain, chain[1:] + [0x0FFFFFFF]):
            self.fat[a] = b
        seed = len(self.files) + 1
        for k, c in enumerate(chain):
            self.owner[c] = (seed, k)
        self.files[long] = (chain, size, seed)
        name = short.encode("latin-1")
        assert len(name) == 11
        if lfn:
            check = 0
            for b in name:
                check = (((check & 1) << 7) + (check >> 1) + b) & 0xFF
            chars = [ord(c) for c in long]
            if len(chars) % 13:
                chars += [0x0000] + [0xFFFF] * (12 - len(chars) % 13)
            parts = [chars[i:i + 13] for i in range(0, len(chars), 13)]
            for k in range(len(parts), 0, -1):
                c = parts[k - 1]
                e = bytearray(32)
                e[0] = 0xE5 if deleted else k | (0x40 if k == len(parts) else 0)
                for j, off in enumerate([1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30]):
                    e[off:off + 2] = c[j].to_bytes(2, "little")
                e[11], e[13] = 0x0F, check
                self.dir[where].append(bytes(e))
        e = bytearray(32)
        e[0:11] = (b"\xe5" + name[1:]) if deleted else name
        e[11] = attr
        c0 = chain[0] if chain else 0
        e[20:22] = (c0 >> 16).to_bytes(2, "little")
        e[26:28] = (c0 & 0xFFFF).to_bytes(2, "little")
        e[28:32] = (0 if attr & 0x10 else size).to_bytes(4, "little")
        self.dir[where].append(bytes(e))

    def file_block(self, long: str, k: int) -> bytes:
        seed = self.files[long][2]
        return bytes(image_byte(100000 * seed + k, i) for i in range(512))

    def first_block(self, long: str) -> int:
        return self.clus_lba(self.files[long][0][0])

    def block(self, lba: int) -> bytes:
        if lba == 0:                              # the partition table
            b = bytearray(512)
            b[0x1C2], b[0x1C6:0x1CA] = 0x0C, self.part.to_bytes(4, "little")
            b[0x1CA:0x1CE] = (self.data_lba + len(self.fat) * self.SPC - self.part).to_bytes(4, "little")
            b[510:512] = b"\x55\xaa"
            return bytes(b)
        if lba == self.part:                      # the volume's boot sector
            b = bytearray(512)
            b[0:3], b[3:11] = b"\xeb\x58\x90", b"BSD  4.4"
            b[0x0B:0x0D], b[0x0D], b[0x0E:0x10], b[0x10] = (512).to_bytes(2, "little"), self.SPC, \
                self.rsv.to_bytes(2, "little"), 2
            b[0x15], b[0x24:0x28], b[0x2C:0x30] = 0xF8, self.fatsz.to_bytes(4, "little"), (2).to_bytes(4, "little")
            b[0x52:0x5A], b[510:512] = b"FAT32   ", b"\x55\xaa"
            return bytes(b)
        if self.fat_lba <= lba < self.data_lba:   # either FAT
            k = (lba - self.fat_lba) % self.fatsz
            ents = (self.fat + [0] * (self.fatsz * 128))[128 * k:128 * k + 128]
            return b"".join(e.to_bytes(4, "little") for e in ents)
        if lba >= self.data_lba:
            c, s = 2 + (lba - self.data_lba) // self.SPC, (lba - self.data_lba) % self.SPC
            if c in self.root:                    # the root directory: cluster 2 filled up with deleted entries
                ents = self.dir[self.root.index(c)]
                if c == self.root[0]:
                    ents = ents + [b"\xe5" + bytes(31)] * (16 * self.SPC - len(ents))
                ents = ents + [bytes(32)] * (16 * self.SPC)
                return b"".join(ents[16 * s:16 * s + 16])
            if c in self.owner:
                seed, k = self.owner[c]
                return bytes(image_byte(100000 * seed + k * self.SPC + s, i) for i in range(512))
        return bytes(512)


class Jobs(ba.Work):
    """bus_agents.Work for a host that has particular cycles to run, in order."""

    def __init__(self, rng: random.Random):
        super().__init__(rng)
        self.q: list[ba.Cycle] = []

    def start(self) -> None:
        pass

    def due(self) -> bool:
        if self.left == 0 and self.q:
            self.left = len(self.q)
        return self.left > 0

    def used(self, n: int) -> None:
        self.left = max(0, self.left - n)


class System:
    """The bus around the card: memory, the host, the microSD."""

    def __init__(self, dut, seed: int = 1, image=None, mem=MEM):
        self.dut = dut
        self.rng = random.Random(seed)
        self.edges = ba.Edges("random", self.rng)
        self.mem = ba.Slaves(dut, self.edges, self.rng, mem, [])
        self.log: list[ba.Cycle] = []
        self.jobs = Jobs(self.rng)
        self.host = ba.Master(dut, 0, self.jobs, self.edges, ba.Pins(dut), lambda name: self.jobs.q.pop(0), self.log)
        self.sd = SdCard(dut, image=image)
        self.lines: list[str] = []

    async def start(self) -> None:
        d = self.dut
        await bring_up(d)
        cocotb.start_soon(ba.bclk_source(d, 100.0, 0.5))
        cocotb.start_soon(self.mem.run())
        ba.serial_priority([ba.Slot("m0", d.m0_BPRN_n, d.m0_BPRO_n, d.m0_BREQ_n),
                            ba.Slot("card", d.bprn_drv, d.BPRO_n, d.BREQ_n)], self.edges, self.rng)
        d.bprn_oe.value = 1
        self.host.start()
        self.sd.start()
        cocotb.start_soon(self._uart())
        for _ in range(400):
            if lv(d.fpga.sd_ready) == "1":
                break
            await Timer(1, unit="us")
        assert lv(d.fpga.sd_ready) == "1", "the microSD didn't start up"
        for _ in range(20000):
            if lv(d.fpga.scan.first) == "0":
                break
            await Timer(1, unit="us")
        assert lv(d.fpga.scan.first) == "0", "the microSD's scan didn't finish"

    # host memory
    def poke(self, addr: int, data: bytes) -> None:
        for i, b in enumerate(data):
            self.mem.store[("mem", addr + i)] = b

    def peek(self, addr: int, n: int) -> bytes:
        return bytes(self.mem.store.get(("mem", addr + i), 0xEE) for i in range(n))

    def r32(self, addr: int) -> int:
        return int.from_bytes(self.peek(addr, 4), "little")

    def blocks(self) -> None:
        """The boot ROM's layout: WUB -> CCB 20A98 -> CIB 20AC8 -> IOPB 20AF8."""
        self.poke(WUB, bytes([0x01, 0x00]) + (CCB - 0x20A00).to_bytes(2, "little") + (0x20A0).to_bytes(2, "little"))
        self.poke(CCB, bytes([0x01, 0xFF]) + (CIB + 4 - 0x20A00).to_bytes(2, "little") + (0x20A0).to_bytes(2, "little")
                  + bytes([0, 0, 0x01, 0x00]) + (0x00A6).to_bytes(2, "little") + (0x20A0).to_bytes(2, "little"))
        self.poke(CIB, bytes(8) + (IOPB - 0x20A00).to_bytes(2, "little") + (0x20A0).to_bytes(2, "little"))

    async def wake(self, val: int, spu: bool = False) -> ba.Cycle:
        """A write to the wake-up port: the CPIO's 8088 (DAT0-7) or the SPU's 8086 (odd byte on DAT8-F, BHEN/)."""
        c = ba.Cycle("m0", "iw", WUA, spu, data={0: val})
        self.jobs.q.append(c)
        for _ in range(20000):
            if any(x is c for x in self.log):
                break
            await Timer(100, unit="ns")
        assert any(x is c for x in self.log), "the host's wake-up write didn't run"
        assert c.t_xack is not None, "no XACK/ for the wake-up write"
        return c

    async def cycle(self, kind: str, addr: int, data: bytes = b"", bhen: bool = False, us: float = 50) -> ba.Cycle:
        """One of the host's cycles: an 8-bit master's (bhen False: a byte on DAT0-7) or a 16-bit master's."""
        c = ba.Cycle("m0", kind, addr, bhen, data=dict(enumerate(data)))
        self.jobs.q.append(c)
        await self.until(lambda: any(x is c for x in self.log[-4:]), us, "the host's %s at %05X" % (kind, addr))
        return c

    async def until(self, cond, us: float, what: str) -> float:
        """Poll every 100 ns; the time it took, in us."""
        t0 = ba.now()
        for _ in range(int(us * 10)):
            if cond():
                return (ba.now() - t0) / 1e6
            await Timer(100, unit="ns")
        raise AssertionError("%s: not in %.0f us" % (what, us))

    def iopb(self, func: int, unit: int = 0, mod: int = 0x0001, cyl: int = 0, head: int = 0, sector: int = 0,
             buf: int = 0, count: int = 0) -> None:
        """The IOPB's fields; the actual count A5A5A5A5 until the board writes it."""
        self.poke(IOPB, bytes(4) + bytes([0xA5] * 4) + bytes([0, 0, unit, func]) + mod.to_bytes(2, "little")
                  + cyl.to_bytes(2, "little") + bytes([head, sector]) + (buf & 0xF).to_bytes(2, "little")
                  + (buf >> 4).to_bytes(2, "little") + count.to_bytes(4, "little") + bytes(4))

    async def op(self, func: int, spu: bool = False, us: float = 4000, **fields) -> tuple[int, int, float]:
        """An operation through the IOPB: (status, actual count, microseconds from the wake-up's XACK/ to the
        status). Checks the busy flags, then clears the status semaphore, as the host does."""
        p = IOPB
        self.iopb(func, **fields)
        c = await self.wake(1, spu)
        t0 = c.t_xack
        await self.until(lambda: self.peek(CIB + 3, 1) == b"\xff", us, "status for function %02X" % func)
        took = (ba.now() - t0) / 1e6
        status, actual = self.peek(CIB + 1, 1)[0], self.r32(p + 4)
        await self.until(lambda: self.peek(CCB + 1, 1) == b"\x00" and self.peek(CCB + 9, 1) == b"\xff", 20,
                         "busy flags after function %02X" % func)
        self.poke(CIB + 3, b"\x00")
        return status, actual, took

    async def _uart(self) -> None:
        d, line = self.dut, ""
        while True:
            await FallingEdge(d.UART_TX)
            await Timer(UART_BIT * 1.5, unit="ns")
            v = 0
            for i in range(8):
                v |= int(lv(d.UART_TX) == "1") << i
                await Timer(UART_BIT, unit="ns")
            if v == 0x0A:
                self.lines.append(line.strip())
                line = ""
            else:
                line += chr(v)


async def bring_up(dut) -> None:
    """Rails, configuration, and the card's bring-up (card_io.v) to `ready`."""
    dut.vcc3v3.value = 1
    dut.vcc5.value = 1
    await Timer(2, unit="us")
    dut.cfg.value = 1
    await FallingEdge(dut.INIT_EN)
    await Timer(100, unit="ns")
    assert lv(dut.fpga.ready) == "1"
    assert lv(dut.MASTER) == "0" and lv(dut.BUSY_EN) == "0", "the card drives the bus straight after bring-up"


def int2(dut) -> bool:
    return lv(dut.INT2_n) == "0"


async def first_attention(s: System) -> None:
    s.blocks()
    await s.wake(2)
    await s.wake(0)
    await s.wake(1)
    await s.until(lambda: s.peek(CCB + 1, 1) == b"\x00", 50, "the CCB's busy flag after the first channel attention")


@cocotb.test()
async def ops_test(dut):
    s = System(dut)
    await s.start()
    await first_attention(s)

    # Initialize: the drive table at an odd address, within 50 us. Units 1-3, with no drive, not ready, as the 215B's
    # firmware posts it to a table with cylinders (the power-up test's first round, which prints NOT INSTALLED)
    s.poke(TABLE, bytes([0x0D, 0x02, 0x05, 0x00, 0x17, 0x00, 0x02, 0x0B]))
    for unit in range(4):
        st, actual, took = await s.op(0x00, unit=unit, buf=TABLE)
        assert st == (0x01 if unit == 0 else 0xC1) | unit << 4, "Initialize unit %d: status %02X" % (unit, st)
        assert actual == (0xCFCE7B45 if unit == 0 else 8), "Initialize unit %d: actual count %08X" % (unit, actual)
        assert took < 50, "Initialize unit %d took %.1f us (iNDX polls 50 us)" % (unit, took)
        assert not int2(dut), "INT2 after an Initialize with modifier bit 0 set"
        dut._log.info("Initialize unit %d: status %02X in %.1f us" % (unit, st, took))
    st, actual, _ = await s.op(0x01, buf=0x32000, count=12)
    assert (st, actual) == (0x01, 12), "Transfer Status: status %02X actual %d" % (st, actual)
    assert s.peek(0x32000, 3) == b"\x00\x40\x00", "Transfer Status after unit 3: %s" % s.peek(0x32000, 3).hex()
    # a table of zeros passes any unit without looking for a drive (the firmware's 0297h): the boot ROM's and iNDX's
    # units 1-3, and the power-up test's second round
    s.poke(TABLE + 0x10, bytes(8))
    for unit in range(4):
        st, actual, took = await s.op(0x00, unit=unit, buf=TABLE + 0x10)
        assert st == 0x01 | unit << 4, "Initialize unit %d, table of zeros: status %02X" % (unit, st)
        assert actual == (0xCFCE7B45 if unit == 0 else 8), "Initialize unit %d: actual count %08X" % (unit, actual)
        assert took < 50, "Initialize unit %d, table of zeros, took %.1f us" % (unit, took)

    # Diagnostic from the SPU, with an interrupt; a wake-up write of 00 clears it
    st, actual, took = await s.op(0x0F, mod=0x0200, spu=True)
    assert (st, actual) == (0x01, 0), "Diagnostic: status %02X actual %d" % (st, actual)
    await s.until(lambda: int2(dut), INT_US, "INT2 after Diagnostic")
    await s.wake(0, spu=True)
    await s.until(lambda: not int2(dut), INT_US, "INT2 released after the wake-up write of 00")

    # the status waits for the host to clear the semaphore (checked again every 100 us)
    s.poke(CIB + 1, b"\x00")
    s.poke(CIB + 3, b"\xff")
    s.iopb(0x0F)
    await s.wake(1)
    await Timer(60, unit="us")
    assert s.peek(CIB + 1, 1) == b"\x00", "status posted while the semaphore was still FF"
    assert s.peek(CCB + 1, 1) == b"\xff", "busy cleared before the status was posted"
    s.poke(CIB + 3, b"\x00")
    took = await s.until(lambda: s.peek(CIB + 3, 1) == b"\xff", 300, "the status once the semaphore was cleared")
    assert s.peek(CIB + 1, 1) == b"\x01"
    dut._log.info("status posted %.0f us after the semaphore was cleared" % took)
    await s.until(lambda: s.peek(CCB + 1, 1) == b"\x00", 20, "busy after the semaphore wait")
    s.poke(CIB + 3, b"\x00")

    # a hard error, then Transfer Status: invalid address (D), with the failed Read's address (the manual's Table 3-1);
    # an unknown function: invalid command (B); a unit byte out of range: D and E, as the firmware gives it
    st, actual, _ = await s.op(0x04, cyl=CYLS, head=3, sector=7, buf=0x32000, count=512)
    assert (st, actual) == (0xC1, 0), "Read past the last cylinder: status %02X actual %d" % (st, actual)
    st, actual, _ = await s.op(0x01, buf=0x32001, count=12)
    assert (st, actual) == (0x01, 12), "Transfer Status: status %02X actual %d" % (st, actual)
    want = bytes([0x00, 0x20, 0x00]) + CYLS.to_bytes(2, "little") + bytes([3, 7]) + CYLS.to_bytes(2, "little") \
        + bytes([3, 7, 0])
    assert s.peek(0x32001, 12) == want, "Transfer Status: %s, not %s" % (s.peek(0x32001, 12).hex(), want.hex())
    st, actual, _ = await s.op(0x09, unit=2)
    assert st == 0xE1, "Function 09 (invalid, as the firmware's 00B9h): status %02X" % st
    st, actual, _ = await s.op(0x01, buf=0x32001, count=12)
    assert s.peek(0x32001, 2) == b"\x00\x08", "Transfer Status after function 09: %s" % s.peek(0x32001, 2).hex()
    st, _, _ = await s.op(0x04, unit=1, count=512, buf=0x32000)
    assert st == 0xD1, "Read of unit 1 (no drive): status %02X" % st
    st, _, _ = await s.op(0x0F, unit=4)
    assert st == 0xC1, "Diagnostic of unit byte 04: status %02X" % st
    st, actual, _ = await s.op(0x01, buf=0x32001, count=12)
    assert (st, s.peek(0x32001, 2)) == (0x01, b"\x00\x60"), "Transfer Status after unit 04: %02X %s" % (
        st, s.peek(0x32001, 2).hex())
    st, actual, _ = await s.op(0x01, buf=0x32001, count=12)
    assert s.peek(0x32001, 2) == b"\x00\x00", "Transfer Status didn't clear the last error"

    await Timer(20, unit="us")
    assert s.lines[0] == "HD0 raw card      FFFFFFFF RAW", "the scan's line: %r" % s.lines[0]
    ops = s.lines[1:]
    n_ops = 4 + 1 + 4 + 1 + 1 + 8
    assert len(ops) == n_ops, "serial log: %d lines, %d operations: %s" % (len(ops), n_ops, ops)
    assert ops[0] == "0 00 0001 0000 00 00 20BD9 0000 01 CE7B45", ops[0]
    assert ops[1] == "1 00 0001 0000 00 00 20BD9 0000 D1 000008", ops[1]
    assert ops[6] == "1 00 0001 0000 00 00 20BE9 0000 11 000008", ops[6]
    assert ops[9].startswith("0 0F 0200 "), ops[9]
    assert not s.mem.errors, s.mem.errors[0]


@cocotb.test()
async def data_test(dut):
    s = System(dut, seed=2)
    await s.start()
    await first_attention(s)
    rng = random.Random(3)

    # Read: 3 sectors from the last of cylinder 1 on, into an odd address, the last one partly
    first = lba_of(1, 4, 22)
    st, actual, took = await s.op(0x04, mod=0x0000, cyl=1, head=4, sector=22, buf=0x40001, count=1124, spu=True)
    assert (st, actual) == (0x01, 1124), "Read: status %02X actual %d" % (st, actual)
    await s.until(lambda: int2(dut), INT_US, "INT2 after Read")
    await s.wake(0, spu=True)
    want = b"".join(s.sd.block(first + i) for i in range(3))[:1124]
    got = s.peek(0x40001, 1124)
    assert got == want, "Read: first difference at byte %d" % next(i for i in range(1124) if got[i] != want[i])
    assert s.sd.reads[-3:] == [first, first + 1, first + 2], "Read: blocks %s" % s.sd.reads[-3:]
    dut._log.info("Read of 3 sectors (1,124 bytes): %.0f us" % took)

    # Write: 600 bytes, so the second sector is 88 bytes and zeros; then read both back
    data = bytes(rng.randrange(256) for _ in range(600))
    s.poke(0x50000, data)
    w = lba_of(10, 2, 5)
    st, actual, _ = await s.op(0x06, mod=0x0000, cyl=10, head=2, sector=5, buf=0x50000, count=600)
    assert (st, actual) == (0x01, 600), "Write: status %02X actual %d" % (st, actual)
    await s.wake(0)
    assert s.sd.blocks.get(w) == data[:512], "Write: the first sector differs"
    assert s.sd.blocks.get(w + 1) == data[512:] + bytes(424), "Write: the short sector isn't its bytes and zeros"
    st, actual, _ = await s.op(0x04, cyl=10, head=2, sector=5, buf=0x51000, count=1024)
    assert (st, actual) == (0x01, 1024)
    assert s.peek(0x51000, 1024) == data + bytes(424), "Write: read back differs"

    # Buffer I/O: 1,536 bytes into the board's RAM at 4000, then out to an odd address
    pattern = bytes([0x55, 0xAA] * 768)
    s.poke(0x30000, pattern)
    st, actual, _ = await s.op(0x0E, cyl=0x4000, head=0xFF, buf=0x30000, count=1536)
    assert (st, actual) == (0x01, 1536), "Buffer I/O in: status %02X actual %d" % (st, actual)
    st, actual, _ = await s.op(0x0E, cyl=0x4000, head=0x00, buf=0x31001, count=1536)
    assert (st, actual) == (0x01, 1536), "Buffer I/O out: status %02X actual %d" % (st, actual)
    assert s.peek(0x31001, 1536) == pattern, "Buffer I/O: the pattern came back different"
    assert not s.mem.errors, s.mem.errors[0]


@cocotb.test()
async def fat_test(dut):
    fat = Fat32()
    fat.add("MULTIBUS", "MULTIBUS   ", 0, lfn=False, attr=0x08)              # the volume label
    fat.add("._HD0 iNDX boot.img", "_HD0IN~1IMG", 4096)                      # macOS's metadata for the next
    fat.add("HD2 old.img", "HD2OLD~1IMG", 512, deleted=True)
    fat.add("HD3", "HD3        ", 0, attr=0x10, lfn=False)                   # a directory
    fat.add("HD0 iNDX boot.img", "HD0IND~1IMG", 64 * 1024)
    fat.add("HD1 fragmented.img", "HD1FRA~1IMG", 32 * 1024, fragment=True)
    fat.add("HD0 second.img", "HD0SEC~1IMG", 16 * 1024)                      # a second image for unit 0
    fat.add("HD3 notes.txt", "HD3NOT~1TXT", 100)
    fat.add("hd2.img", "HD2     IMG", 16 * 1024, where=1, lfn=False)        # in the root's second cluster
    s = System(dut, seed=4, image=fat)
    await s.start()
    await Timer(20, unit="us")
    assert s.lines[:4] == ["HD0 HD0 second.im 00000020 DUP", "HD0 HD0 iNDX boot 00000080 OK",
                           "HD1 HD1 fragmente 00000040 FRAG", "HD2 HD2     .IMG  00000020 OK"], s.lines
    assert int(dut.fpga.scan.present.value) == 0b0101, "units found: %s" % dut.fpga.scan.present.value
    await first_attention(s)

    # Initialize with a drive table: a unit with no image (or only a fragmented one) isn't there
    s.poke(TABLE, bytes([0x0D, 0x02, 0x05, 0x00, 0x17, 0x00, 0x02, 0x0B]))
    for unit, want in enumerate([0x01, 0xD1, 0x21, 0xF1]):
        st, _, _ = await s.op(0x00, unit=unit, buf=TABLE)
        assert st == want, "Initialize unit %d: status %02X, not %02X" % (unit, st, want)

    # each unit reads its own file; past its end is an invalid address
    st, actual, _ = await s.op(0x04, unit=2, cyl=0, head=0, sector=5, buf=0x40001, count=1024)
    assert (st, actual) == (0x21, 1024), "Read unit 2: status %02X actual %d" % (st, actual)
    assert s.peek(0x40001, 1024) == fat.file_block("hd2.img", 5) + fat.file_block("hd2.img", 6), "Read unit 2"
    st, _, _ = await s.op(0x04, unit=2, cyl=0, head=1, sector=9, buf=0x40000, count=512)
    assert st == 0xE1, "Read unit 2 past its 32 blocks: status %02X" % st
    st, _, _ = await s.op(0x01, buf=0x32000, count=12)
    assert s.peek(0x32000, 2) == b"\x00\x20", "Transfer Status: %s" % s.peek(0x32000, 2).hex()

    # Write lands in unit 0's file, and reads back
    data = bytes(random.Random(5).randrange(256) for _ in range(512))
    s.poke(0x50000, data)
    st, _, _ = await s.op(0x06, unit=0, cyl=1, head=0, sector=0, buf=0x50000, count=512)
    assert st == 0x01, "Write unit 0: status %02X" % st
    assert s.sd.blocks.get(fat.first_block("HD0 iNDX boot.img") + 115) == data, "Write unit 0: not in its file"
    st, _, _ = await s.op(0x04, unit=0, cyl=1, head=0, sector=0, buf=0x51000, count=512)
    assert st == 0x01 and s.peek(0x51000, 512) == data, "Write unit 0: read back"

    # Initialize's table sets the unit's geometry: 2 cylinders, 2 heads, 8 sectors over hd2.img's 32 blocks
    s.poke(TABLE + 0x20, bytes([0x02, 0x00, 0x02, 0x00, 0x08, 0x00, 0x02, 0x00]))
    st, _, _ = await s.op(0x00, unit=2, buf=TABLE + 0x20)
    assert st == 0x21, "Initialize unit 2, 2/2/8: status %02X" % st
    st, _, _ = await s.op(0x04, unit=2, cyl=1, head=1, sector=7, buf=0x40000, count=512)
    assert st == 0x21 and s.peek(0x40000, 512) == fat.file_block("hd2.img", 31), "Read unit 2 C1 H1 S7: %02X" % st
    for cyl, head in ((0, 2), (2, 0)):
        st, _, _ = await s.op(0x04, unit=2, cyl=cyl, head=head, buf=0x40000, count=512)
        assert st == 0xE1, "Read unit 2 C%d H%d, outside 2/2/8: status %02X" % (cyl, head, st)

    # Format: every sector of the track gets the buffer's pattern (its bytes 1-4), as iNDX's FORMAT sends it (type
    # 00, pattern CCh, interleave 3; the sector field left as it was); the buffer here at an odd address
    s.poke(0x50001, bytes([0x00, 0x12, 0x34, 0x56, 0x78, 0x03]))
    base = fat.first_block("hd2.img")
    st, actual, _ = await s.op(0x02, unit=2, cyl=1, head=0, sector=0x0C, buf=0x50001, count=1024, us=20000)
    assert (st, actual) == (0x21, 0), "Format unit 2 C1 H0: status %02X actual %d" % (st, actual)
    track = bytes([0x12, 0x34, 0x56, 0x78]) * 128
    for k in range(8):
        assert s.sd.blocks.get(base + 16 + k) == track, "Format unit 2 C1 H0: sector %d" % k
    assert base + 15 not in s.sd.blocks and base + 24 not in s.sd.blocks, "Format wrote outside its track"
    st, _, _ = await s.op(0x04, unit=2, cyl=1, head=0, sector=5, buf=0x40000, count=512)
    assert st == 0x21 and s.peek(0x40000, 512) == track, "Read after Format: status %02X" % st
    st, _, _ = await s.op(0x02, unit=2, cyl=2, head=0, sector=0x0C, buf=0x50001)
    assert st == 0xE1, "Format unit 2 C2, outside 2/2/8: status %02X" % st
    st, _, _ = await s.op(0x02, unit=1, buf=0x50001)
    assert st == 0xD1, "Format unit 1 (no image): status %02X" % st
    assert not s.mem.errors, s.mem.errors[0]


@cocotb.test()
async def csu_test(dut):
    """The CSU role (CSU 1): the 8741 as the power-up test and the boot ROM use it, memory through the map for 8- and
    16-bit masters, the boot ROM's map change, the 215's own transfers into the map (one spanning 3FFFF/40000 into a
    bus board), the host at the CSU meanwhile, and INIT/ bringing back the power-on map."""
    s = System(dut, seed=5, mem=[(0x20000, 0x30000), (0x40000, 0x60000)])  # the CPIO's RAM and the SPU's
    await s.start()
    await s.until(lambda: lv(dut.fpga.sdram_ready) == "1", 50, "the SDRAM's power-up")
    xack_ns: list[float] = []

    async def cyc(kind: str, addr: int, data: bytes = b"", bhen: bool = False, answered: bool = True) -> ba.Cycle:
        c = await s.cycle(kind, addr, data, bhen)
        if answered:
            assert c.t_xack is not None, "no XACK/ for the host's %s at %05X" % (kind, addr)
            xack_ns.append((c.t_xack - c.t_cmd) / NS)
        else:
            assert c.t_xack is None, "XACK/ for the host's %s at %05X, which nothing should answer" % (kind, addr)
        return c

    async def status() -> int:
        return (await cyc("ir", 0x60)).data[0]

    async def until_status(mask: int, us: float = 20) -> int:
        for _ in range(int(us)):
            st = await status()
            if st & mask:
                return st
        raise AssertionError("8741 status bits %02X not set" % mask)

    async def rd_word(addr: int) -> bytes:
        c = await cyc("mr", addr, bhen=True)
        return bytes([c.data[0], c.data[1]])

    # the 8741 idle, then the power-up test's exchange: 00h, 0Dh, the result 08h
    assert await status() == 0xFF, "8741 status after INIT/"
    assert (await cyc("ir", 0x61)).data[0] == 0xFF, "the result port before any result"
    await until_status(0x04)
    await cyc("iw", 0x60, b"\x00")
    assert await status() == 0xF7, "status after command 00h"
    await cyc("iw", 0x60, b"\x0d")
    st = await status()
    assert st == 0xF6, "status after command 0Dh: %02X (bit 0 low: a result)" % st
    assert (await cyc("ir", 0x61)).data[0] == 0x08, "0Dh's result (the power-up test's PASSED)"
    assert await status() == 0xF7, "status after the result was read"
    await cyc("iw", 0x60, b"\x0d")
    assert (await cyc("ir", 0x61, bhen=True)).data[0] == 0x08, "the result to a 16-bit master, on DAT8-F"

    # memory in the power-on map (60000-DFFFF): bytes and words, 8- and 16-bit masters
    await cyc("mw", 0x60000, b"\x11")                  # even byte
    await cyc("mw", 0x60001, b"\x22")                  # an 8-bit master's odd byte, on DAT0-7
    await cyc("mw", 0x60002, b"\x33\x44", bhen=True)   # a word
    await cyc("mw", 0x60004, b"\x66")
    await cyc("mw", 0x60005, b"\x55", bhen=True)       # a 16-bit master's odd byte, on DAT8-F
    assert await rd_word(0x60000) == b"\x11\x22"
    assert (await cyc("mr", 0x60001)).data[0] == 0x22, "an 8-bit master's odd byte read"
    assert (await cyc("mr", 0x60005, bhen=True)).data[0] == 0x55, "a 16-bit master's odd byte read"
    assert await rd_word(0x60002) == b"\x33\x44"
    assert await rd_word(0x60004) == b"\x66\x55"
    await cyc("mw", 0xD0000, b"\xa5\x5a", bhen=True)   # physical page 38h, which the boot ROM moves to 30000
    await cyc("mw", 0xDFFFE, b"\xc3\x3c", bhen=True)   # the last word
    await cyc("mr", 0x30000, answered=False)
    await cyc("mr", 0xE0000, answered=False)
    await cyc("ir", 0x62, answered=False)

    # the boot ROM's map change (07FB), polling as it does: 30000-3FFFF onto pages 38h-3Fh, D0000-DFFFF unmapped
    for i in range(4):
        for params in ([i, 0x18, 0x08, 0x00, 0x38], [i, 0x68, 0x08, 0x01, 0x38]):
            await until_status(0x06)
            await cyc("iw", 0x60, b"\x88")
            st = await status()
            assert st == 0xF3, "status after 88h: %02X" % st
            for k, p in enumerate(params):
                await until_status(0x02)
                await cyc("iw", 0x61, bytes([p]))
                if k < 4:
                    st = await status()
                    assert st == 0xFB, "status after 88h's parameter %d: %02X" % (k + 1, st)
            await until_status(0x04)
    assert await status() == 0xFF, "status after the map change"
    assert await rd_word(0x30000) == b"\xa5\x5a", "30000 after the map change: not physical page 38h"
    assert await rd_word(0x3FFFE) == b"\xc3\x3c", "3FFFE after the map change: not the last word"
    await cyc("mr", 0xD0000, answered=False)
    assert await rd_word(0x60000) == b"\x11\x22", "60000 moved"

    # the 215: a Read into the CSU from 3FF01, running on past 40000 into the SPU's memory on the bus
    await first_attention(s)
    src = lba_of(2, 0, 3)
    st, actual, _ = await s.op(0x04, cyl=2, head=0, sector=3, buf=0x3FF01, count=512)
    assert (st, actual) == (0x01, 512), "Read across 40000: status %02X actual %d" % (st, actual)
    want = s.sd.block(src)
    got = bytes([(await cyc("mr", 0x3FF01)).data[0]])  # 3FF00 was never written: the model holds X there
    got += b"".join([await rd_word(a) for a in range(0x3FF02, 0x40000, 2)])
    assert got == want[:255], "Read across 40000: the CSU's part differs at %d" % next(
        i for i in range(255) if got[i] != want[i])
    assert s.peek(0x40000, 257) == want[255:], "Read across 40000: the bus board's part differs"

    # a Read wholly in the CSU, then a Write from there, with the host at the CSU meanwhile
    st, actual, _ = await s.op(0x04, cyl=2, head=1, sector=0, buf=0x61000, count=512)
    assert (st, actual) == (0x01, 512)
    hammer = {"n": 0, "run": True}

    async def host_at_csu():
        while hammer["run"]:
            assert await rd_word(0x60002) == b"\x33\x44", "the host's read during a 215 transfer"
            hammer["n"] += 1
    task = cocotb.start_soon(host_at_csu())
    dst = lba_of(3, 4, 22)
    st, actual, _ = await s.op(0x06, cyl=3, head=4, sector=22, buf=0x61000, count=512)
    hammer["run"] = False
    await task
    assert (st, actual) == (0x01, 512), "Write from the CSU: status %02X actual %d" % (st, actual)
    assert s.sd.blocks.get(dst) == s.sd.block(lba_of(2, 1, 0)), "Write from the CSU: the sector differs"
    assert hammer["n"] > 0, "the host didn't get in during the Write"
    assert await rd_word(0x61000) == s.sd.block(lba_of(2, 1, 0))[:2], "the Read's data, seen from the bus"

    # INIT/: the power-on map again; the memory keeps its data
    dut.INIT_lo.value = 1
    await Timer(5, unit="us")
    dut.INIT_lo.value = 0
    await Timer(5, unit="us")
    await cyc("mr", 0x30000, answered=False)
    assert await rd_word(0xD0000) == b"\xa5\x5a", "D0000 after INIT/"
    assert await status() == 0xFF, "8741 status after INIT/"

    dut._log.info("CSU: %d host cycles, XACK/ %.0f-%.0f ns, %d host reads during the Write" % (
        len(xack_ns), min(xack_ns), max(xack_ns), hammer["n"]))
    assert max(xack_ns) < 1000, "XACK/ took %.0f ns (the real CSU: 490)" % max(xack_ns)
    assert int(dut.sdram.errors.value) == 0 and int(dut.sdram.violations.value) == 0, "SDRAM model complaints"
    assert int(dut.dq_clash.value) == 0, "the FPGA and the SDRAM both drove DQ"
    assert not s.mem.errors, s.mem.errors[0]
