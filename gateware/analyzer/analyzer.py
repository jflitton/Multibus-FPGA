#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Jeff Flitton
# SPDX-License-Identifier: GPL-3.0-or-later

"""The bus analyzer's host tool (docs/gateware.md, Host tool), over the iCELink's USB serial port.

    analyzer.py status
    analyzer.py stats                  the statistics, with the open questions' answers (O1-O3)
    analyzer.py clear                  the statistics back to 0
    analyzer.py arm [--window W]... [--no-events] [--trigger T] [--post N]
    analyzer.py stop
    analyzer.py read FILE              the trace, oldest first, 16 bytes a record
    analyzer.py list FILE              the trace as text, in time order
    analyzer.py memtest [--sweep]

A window is commands and an address range, `mr,mw:C0000-FFFFF` (hex): mr mw ir iw ia, `two` (two commands at once)
or `all`, and no range for every address. A trigger is `at-once` (the default), `init` (INIT/ released: arm, press
RESET, and the boot is traced from its first cycle), or a window with the data lines as recorded, `iw:30=5A/FF`
(=DATA alone: every bit). --post is how many records the trace keeps after the trigger (default: the ring, all but
the start and trigger markers); the ring keeps what came before it.

The port: --port, or $ANALYZER_PORT, or the only USB modem port there is. Run from the repo's .venv (pyserial).

The functions above main() are the protocol (link.v, analyzer_top.v, filter.v, capture.v, cycles.v, events.v,
stats.v); the bench (gateware/sim/bench_card.py) runs them against the RTL.
"""

from __future__ import annotations

import argparse
import os
import struct
import sys
import time
import zlib
from dataclasses import dataclass

# ---- the link (link.v) ---------------------------------------------------------------------------------------------

BAUD = 1_000_000
ARGS = {"s": 0, "t": 4, "c": 0, "r": 6, "a": 48, "x": 0, "m": 4, "p": 0}  # each command's argument bytes
REFUSED = {3: "the memory test has the SDRAM", 4: "count too large"}
GARBLED = {1: "the command's CRC was wrong", 2: "unknown command"}
MAX_WORDS, MAX_RECORDS = 1024, 256  # in one reply
NS = 22                             # status words
PHASE_STEPS = 48                    # PLL phase steps in a turn of the SDRAM's clock (pll.v)


class LinkError(Exception):
    """No good reply: lost, garbled, or the card isn't there."""


class Refused(Exception):
    """The card refused the command (REFUSED)."""

    def __init__(self, code: int):
        super().__init__(REFUSED.get(code, "status %d" % code))
        self.code = code


def command(cmd: str, args: bytes = b"") -> bytes:
    """One command's bytes: the command, its arguments, the CRC-32 of both."""
    assert len(args) == ARGS[cmd], "%r takes %d argument bytes" % (cmd, ARGS[cmd])
    body = cmd.encode() + args
    return body + struct.pack("<I", zlib.crc32(body))


def reply_size(head: bytes) -> int:
    """A reply's whole length from its first 4 bytes."""
    return 8 + struct.unpack_from("<H", head, 2)[0]


def parse_reply(data: bytes, cmd: str) -> bytes:
    """A whole reply to `cmd`: its payload. LinkError if it's damaged or garbled, Refused if the card said no."""
    if len(data) < 8 or len(data) != reply_size(data):
        raise LinkError("reply %d bytes long" % len(data))
    n = len(data) - 8
    if zlib.crc32(data[:4 + n]) != struct.unpack_from("<I", data, 4 + n)[0]:
        raise LinkError("reply CRC wrong")
    if data[0] != ord(cmd):
        raise LinkError("reply to %r, not %r" % (chr(data[0]), cmd))
    if data[1] in GARBLED:
        raise LinkError(GARBLED[data[1]])
    if data[1] != 0:
        raise Refused(data[1])
    return data[4:4 + n]


# ---- status (analyzer_top.v) ---------------------------------------------------------------------------------------

STATES = ("idle", "armed", "triggered", "stopped")


def decode_status(p: bytes) -> dict:
    w = struct.unpack("<%dI" % NS, p)
    if w[0] != 0x0141424D:
        raise LinkError("not the analyzer (status starts %08x)" % w[0])
    f = w[1]
    return dict(
        state=STATES[f & 3], drained=bool(f >> 2 & 1), wrapped=bool(f >> 3 & 1), ready=bool(f >> 4 & 1),
        sdram_ready=bool(f >> 5 & 1), mt_running=bool(f >> 6 & 1), mt_done=bool(f >> 7 & 1),
        mt_failed=bool(f >> 8 & 1), init_held=bool(f >> 9 & 1), phase=f >> 16 & 63, aw=f >> 24 & 31,
        wp=w[2], lost=w[3], time=(w[5] & 0xFFFF) << 32 | w[4], mt_bad=w[6] & 0xFFFF, mt_bad_bits=w[6] >> 16,
        cmds_low=w[5] >> 16 & 31, cmds_stuck=w[5] >> 21 & 31,
        mt_first_bad=w[7], uart_div=w[8] >> 16, sdram_phase=w[8] >> 8 & 0xFF, clk_window=w[8] & 0xFF,
        mt_blocks=w[9], cfg=decode_cfg(p[40:88]))


# ---- the filter and trigger (filter.v) ----------------------------------------------------------------------------

CMDS = ["mr", "mw", "ir", "iw", "ia", "two"]  # record command codes 0-5, filter bits 0-5
CMD_NAMES = ["MRDC/", "MWTC/", "IORC/", "IOWC/", "INTA/", "two at once"]
TRIGGERS = ("at-once", "window", "init")


@dataclass
class Window:
    cmds: int = 0          # bit k: command code k
    lo: int = 0
    hi: int = 0xFFFFFF

    def pack(self) -> bytes:
        return bytes([self.cmds]) + self.lo.to_bytes(3, "little") + self.hi.to_bytes(3, "little")

    @classmethod
    def unpack(cls, b: bytes) -> "Window":
        return cls(b[0], int.from_bytes(b[1:4], "little"), int.from_bytes(b[4:7], "little"))

    @classmethod
    def parse(cls, text: str) -> "Window":
        names, _, rng = text.partition(":")
        cmds = 0
        for n in names.split(","):
            if n == "all":
                cmds |= 0x3F
            elif n in CMDS:
                cmds |= 1 << CMDS.index(n)
            else:
                raise ValueError("command %r: one of %s or all" % (n, " ".join(CMDS)))
        lo, hi = 0, 0xFFFFFF
        if rng:
            a, _, b = rng.partition("-")
            lo = int(a, 16)
            hi = int(b, 16) if b else lo
        if not 0 <= lo <= hi <= 0xFFFFFF:
            raise ValueError("address range %r" % rng)
        return cls(cmds, lo, hi)

    def __str__(self) -> str:
        if not self.cmds:
            return "nothing"
        names = "all" if self.cmds == 0x3F else ",".join(n for k, n in enumerate(CMDS) if self.cmds >> k & 1)
        return names + ("" if (self.lo, self.hi) == (0, 0xFFFFFF) else ":%X-%X" % (self.lo, self.hi))


@dataclass
class Config:
    windows: list
    events: bool = True
    trigger: str = "at-once"
    twindow: Window | None = None
    data: int = 0
    mask: int = 0
    post: int = 0

    def pack(self) -> bytes:
        b = bytearray(48)
        for i, w in enumerate(self.windows[:4]):
            b[7 * i:7 * i + 7] = w.pack()
        b[28] = int(self.events)
        b[29] = TRIGGERS.index(self.trigger)
        b[30:37] = (self.twindow or Window(0, 0, 0)).pack()
        b[37:45] = struct.pack("<HHI", self.data, self.mask, self.post)
        return bytes(b)

    def __str__(self) -> str:
        win = ", ".join(str(w) for w in self.windows if w.cmds) or "nothing"
        trig = self.trigger
        if trig == "window":
            trig = str(self.twindow) + ("" if not self.mask else "=%04X/%04X" % (self.data, self.mask))
        return "cycles %s; events %s; trigger %s; %d records after it" % (
            win, "kept" if self.events else "dropped", trig, self.post)


def decode_cfg(b: bytes) -> Config:
    data, mask, post = struct.unpack_from("<HHI", b, 37)
    kind = b[29]
    return Config([Window.unpack(b[7 * i:7 * i + 7]) for i in range(4)], bool(b[28] & 1),
                  TRIGGERS[kind] if kind < 3 else "?", Window.unpack(b[30:37]) if kind == 1 else None,
                  data, mask, post)


def parse_trigger(text: str) -> tuple[str, Window | None, int, int]:
    if text in ("at-once", "init"):
        return text, None, 0, 0
    w, _, d = text.partition("=")
    data, mask = 0, 0
    if d:
        v, _, m = d.partition("/")
        data, mask = int(v, 16), int(m, 16) if m else 0xFFFF
    return "window", Window.parse(w), data & mask, mask


# ---- the trace (cycles.v, events.v, capture.v) --------------------------------------------------------------------

EVENT_LINES = ["BUSY", "CBRQ", "BPRN", "INIT", "LOCK", "INH1", "INH2"] + ["INT%d" % i for i in range(8)]
MARKERS = ("start", "wrap", "trigger", "lost")


def field(r: int, lo: int, width: int) -> int:
    return (r >> lo) & ((1 << width) - 1)


def decode_record(r: int | bytes) -> dict:
    """One trace record, 16 bytes little-endian or as an integer. Times in 10 ns clocks."""
    if isinstance(r, (bytes, bytearray)):
        r = int.from_bytes(r, "little")
    kind = field(r, 0, 2)
    out = {"kind": ("cycle", "event", "marker", "?")[kind], "time": field(r, 2, 32)}
    if kind == 0:
        out.update(cmd=field(r, 34, 3), addr=field(r, 37, 24), bhen=field(r, 61, 1), lock=field(r, 62, 1),
                   inh1=field(r, 63, 1), inh2=field(r, 64, 1), data=field(r, 65, 16), xd=field(r, 81, 16),
                   width=field(r, 97, 16), rel=field(r, 113, 8), noxack=field(r, 121, 1),
                   achg=field(r, 122, 1), dchg=field(r, 123, 1), rest=field(r, 124, 4))
    elif kind == 1:
        out.update(levels=field(r, 34, 15), changed=field(r, 49, 15), held=field(r, 64, 1),
                   since=field(r, 65, 16), rest=field(r, 81, 47))
    elif kind == 2:
        out.update(type=MARKERS[field(r, 34, 2)], epoch=field(r, 36, 16), count=field(r, 52, 32),
                   rest=field(r, 84, 44))
    return out


TIME_SLACK = 1 << 24  # 168 ms: more than a record is ever written out of time order (a cycle goes in when it ends)


def full_times(recs: list[dict]) -> list[int]:
    """Each record's time with its wraps (2^32 clocks, 43 s). Start, wrap and trigger markers carry the wraps so far,
    and a wrap marker goes in at every wrap, ahead of any record, so each record lies between the last such marker
    before it in the file and the next wrap, give or take TIME_SLACK (a cycle that began before a wrap is written
    after its marker). Records before the first such marker are timed back from it the same way. A file without one
    (the ring wrapped in under 43 s) takes each record as the nearest to the one before it."""
    wrap = 1 << 32

    def fits(t: int, lo: int, hi: int) -> range:  # the times in [lo, hi) whose low 32 bits are t
        return range(lo + (t - lo) % wrap, hi, wrap)

    def near(a: int, t: int) -> int:
        return a + (t - a + wrap // 2) % wrap - wrap // 2

    out = [0] * len(recs)
    first = next((i for i, r in enumerate(recs) if r["kind"] == "marker" and r["type"] != "lost"), None)
    if first is None:
        a = recs[0]["time"] if recs else 0
        for i, r in enumerate(recs):
            a = out[i] = near(a, r["time"])
        return out
    epoch = ref = 0
    for i in range(first, len(recs)):
        r = recs[i]
        if r["kind"] == "marker" and r["type"] != "lost":
            epoch, ref = r["epoch"], r["epoch"] * wrap + r["time"]
            out[i] = ref
            continue
        c = fits(r["time"], ref - TIME_SLACK, (epoch + 1) * wrap + TIME_SLACK)
        out[i] = c[0] if c else near(ref, r["time"])
        ref = max(ref, out[i])
    r0 = recs[first]
    epoch, ref = r0["epoch"] - (r0["type"] == "wrap"), out[first]
    for i in range(first - 1, -1, -1):
        c = fits(recs[i]["time"], epoch * wrap - TIME_SLACK, ref + TIME_SLACK + 1)
        out[i] = c[-1] if c else near(ref, recs[i]["time"])
        ref = min(ref, out[i])
    return out


def describe(r: dict) -> str:
    """One record as text (without its time)."""
    if r["kind"] == "cycle":
        s = "%-5s %06X %s %04X" % (CMD_NAMES[r["cmd"]][:5] if r["cmd"] < 5 else "TWO", r["addr"],
                                   "BHEN" if r["bhen"] else "    ", r["data"])
        if r["noxack"]:
            s += "  no XACK/          width %5d ns" % (r["width"] * 10)
        else:
            s += "  XACK/ %5d ns  width %5d ns  release %3d ns" % (r["xd"] * 10, r["width"] * 10, r["rel"] * 10)
        flags = [n for n, k in (("LOCK/", "lock"), ("INH1/", "inh1"), ("INH2/", "inh2"),
                                ("address moved", "achg"), ("data moved", "dchg")) if r[k]]
        return s + ("  " + ", ".join(flags) if flags else "")
    if r["kind"] == "event":
        ch = [("%s/ %s" % (n, "low" if r["levels"] >> i & 1 else "high"))
              for i, n in enumerate(EVENT_LINES) if r["changed"] >> i & 1]
        s = "      " + ", ".join(ch)
        if r["changed"] & 7:
            s += "  (%d ns after BCLK/ fell)" % (r["since"] * 5)
        return s + ("  the card holds INIT/" if r["held"] else "")
    if r["kind"] == "marker":
        return {"start": "---- armed", "wrap": "---- time wrapped", "trigger": "---- trigger",
                "lost": "---- %d records lost from here" % r["count"]}[r["type"]]
    return "?"


# ---- statistics (stats.v) ------------------------------------------------------------------------------------------

GLITCH_LINES = ["MRDC", "MWTC", "IORC", "IOWC", "INTA", "XACK", "INIT", "LOCK", "INH1", "INH2", "BUSY", "CBRQ", "BPRN"]
REGS = (0x000, 0x60)        # counts, times and extremes
HIST_X = (0x400, 2 * 160)   # XACK/ delays: command k, bin b at 2 * (32k + b), two words each; 5 commands
HIST_E = (0x600, 2 * 192)   # BUSY/, CBRQ/, BPRN/ edges: line i, released r, bin b at 2 * (64i + 32r + b)


def decode_stats(regs: list[int], hx: list[int], he: list[int], window: int) -> dict:
    def w48(a: int) -> int:
        return regs[a] | (regs[a + 1] & 0xFFFF) << 32

    def h(words: list[int], i: int) -> int:
        return words[2 * i] | (words[2 * i + 1] & 0xF) << 32

    def clock(base: int) -> dict:
        total, low, ext, windows = regs[base:base + 4]
        lo, hi = ext & 0xFFFF, ext >> 16
        return dict(windows=windows, period=total * 5 / (1 << window) if windows else None,
                    low=low / total if total else None, shortest=lo * 5 if lo != 0xFFFF else None,
                    longest=hi * 5 if hi else None)

    d = dict(clocks=regs[0] | (regs[1] & 0xFFFF) << 32, busy=w48(2), cbrq=w48(4), bprn=w48(6),
             bclk=clock(0x08), cclk=clock(0x0C),
             init=dict(n=regs[0x10], held=regs[0x11], last=regs[0x12], last_held=bool(regs[0x13] & 1),
                       shortest=regs[0x14] if regs[0x10] else None, longest=regs[0x15] if regs[0x10] else None),
             missed=regs[0x16], lost=regs[0x17],
             rel=(regs[0x18] & 0xFF, regs[0x18] >> 8 & 0xFF), cmph=(regs[0x19] & 0xFFFF, regs[0x19] >> 16),
             noxack=regs[0x1A], flagged=regs[0x1B], lock=regs[0x1C], inh1=regs[0x1D], inh2=regs[0x1E],
             two=regs[0x1F], glitches=dict(zip(GLITCH_LINES, regs[0x50:0x5D])), cmds=[], edges={})
    for k in range(5):
        b = 0x20 + 8 * k
        n, nx, ext = w48(b), regs[b + 2], regs[b + 3]
        d["cmds"].append(dict(n=n, xack=nx, shortest=ext & 0xFFFF if nx else None, longest=ext >> 16 if nx else None,
                              total=w48(b + 4), hist=[h(hx, 32 * k + i) for i in range(17)]))
    for i, line in enumerate(("BUSY", "CBRQ", "BPRN")):
        for rel, way in ((0, "falling"), (1, "rising")):
            d["edges"][line, way] = [h(he, 64 * i + 32 * rel + b) for b in range(32)]
    return d


def print_stats(d: dict) -> None:
    secs = d["clocks"] * 1e-8
    pct = lambda n: 100.0 * n / d["clocks"] if d["clocks"] else 0.0
    print("Over %.3f s since the card was ready or the last clear." % secs)

    print("\nO1, clocks and INIT/")
    for name in ("bclk", "cclk"):
        c = d[name]
        if c["period"] is None:
            print("  %s/: no full window of periods yet%s" % (name.upper(), "" if c["shortest"] is None else
                  " (periods %d-%d ns)" % (c["shortest"], c["longest"])))
        else:
            print("  %s/: %.3f MHz, period %.2f ns, low %.1f %%; single periods %d-%d ns" % (
                name.upper(), 1e3 / c["period"], c["period"], 100 * c["low"], c["shortest"], c["longest"]))
    i = d["init"]
    if i["n"]:
        print("  INIT/: asserted %d times, %d of them while the card held it too; the last %.1f us%s, "
              "shortest %.1f us, longest %.1f us" % (i["n"], i["held"], i["last"] / 100,
                                                    " (the card holding it)" if i["last_held"] else "",
                                                    i["shortest"] / 100, i["longest"] / 100))
        print("        another board drives INIT/" if i["n"] > i["held"] else
              "        only while the card held it: press RESET to see who else drives it")
    else:
        print("  INIT/: not asserted (press RESET once the card is ready: B18 masks the power-up one)")

    bprn_edges = sum(sum(d["edges"]["BPRN", w]) for w in ("falling", "rising"))
    print("\nO2, priority")
    print("  BPRN/ low %.1f %% of the time, %d edges: %s" % (
        pct(d["bprn"]), bprn_edges,
        "a serial chain (BPRN/ low whenever nothing above asks)" if pct(d["bprn"]) > 50 else
        "parallel priority (the card never asks, so its BPRN/ stays high)" if bprn_edges == 0 else
        "parallel, or a serial chain with busy boards above"))

    print("\nO3, LOCK/, INH1/, INH2/, INTA/")
    used = [n for n, v in (("LOCK/", d["lock"]), ("INH1/", d["inh1"]), ("INH2/", d["inh2"]),
                           ("INTA/", d["cmds"][4]["n"])) if v]
    print("  cycles with LOCK/ %d, INH1/ %d, INH2/ %d; INTA/ cycles %d: %s" % (
        d["lock"], d["inh1"], d["inh2"], d["cmds"][4]["n"], ", ".join(used) + " in use" if used else "none in use"))

    print("\nBus use")
    print("  BUSY/ low %.2f %%, CBRQ/ low %.2f %%" % (pct(d["busy"]), pct(d["cbrq"])))
    print("  %-12s %10s %10s %10s %10s %10s   XACK/ delays, powers of two (0, 1, 2-3, 4-7 ... x10 ns)" % (
        "", "cycles", "XACK/", "shortest", "mean", "longest"))
    for k, c in enumerate(d["cmds"]):
        mean = "%.0f ns" % (10 * c["total"] / c["xack"]) if c["xack"] else "-"
        lo = "%d ns" % (10 * c["shortest"]) if c["shortest"] is not None else "-"
        hi = "%d ns" % (10 * c["longest"]) if c["longest"] is not None else "-"
        last = max((b for b, v in enumerate(c["hist"]) if v), default=-1)
        print("  %-12s %10d %10d %10s %10s %10s   %s" % (CMD_NAMES[k], c["n"], c["xack"], lo, mean, hi,
                                                         " ".join(str(v) for v in c["hist"][:last + 1])))
    print("  two commands at once %d, no XACK/ %d, address or write data moving %d" % (
        d["two"], d["noxack"], d["flagged"]))
    if any(c["xack"] for c in d["cmds"]):
        print("  XACK/ released %d-%d ns after the command (tXAH plus the rise); command ended %d-%d ns after "
              "XACK/ (tCMPH)" % (d["rel"][0] * 10, d["rel"][1] * 10, d["cmph"][0] * 10, d["cmph"][1] * 10))

    print("\nEdges after BCLK/ fell (5 ns samples; the mean is good to well under 5 ns over many edges)")
    for (line, way), bins in d["edges"].items():
        n = sum(bins)
        if not n:
            print("  %s/ %-7s none" % (line, way))
            continue
        first = next(b for b, v in enumerate(bins) if v)
        mean = 5 * sum(b * v for b, v in enumerate(bins)) / n
        print("  %s/ %-7s %8d, earliest %s ns, mean %.1f ns" % (
            line, way, n, ("%d" % (5 * first)) if first < 31 else ">=155", mean))

    g = {k: v for k, v in d["glitches"].items() if v}
    print("\nGlitches (under 10 ns): %s" % (", ".join("%s/ %d" % kv for kv in g.items()) if g else "none"))
    print("Records lost: %d; histogram counts missed: %d" % (d["lost"], d["missed"]))


# ---- the SDRAM clock's phase (pll.v) ------------------------------------------------------------------------------

def sweep_window(passed: list[bool]) -> tuple[int, int, int]:
    """The longest run of passes round the circle of phase steps: (its length, its first step, its middle)."""
    n = len(passed)
    if all(passed):
        return n, 0, 0
    runs = []
    for i in range(n):
        if passed[i] and not passed[i - 1]:
            j = i
            while passed[j % n]:
                j += 1
            runs.append((j - i, -i))
    if not runs:
        return 0, 0, 0
    length, first = max(runs)
    first = -first
    return length, first, (first + (length - 1) // 2) % n


# ---- the card, over pyserial ---------------------------------------------------------------------------------------

class Card:
    def __init__(self, port: str):
        import serial
        self.s = serial.Serial(port, BAUD, timeout=0.5)

    def _quiet(self) -> None:
        """Until the line has been quiet 20 ms: past the card's 64 byte times, and any late reply."""
        self.s.timeout = 0.02
        while self.s.read(4096):
            pass
        self.s.timeout = 0.5

    def ask(self, cmd: str, args: bytes = b"", tries: int = 4) -> bytes:
        err = None
        for _ in range(tries):
            self.s.reset_input_buffer()
            self.s.write(command(cmd, args))
            head = self.s.read(4)
            if len(head) == 4:
                try:
                    return parse_reply(head + self.s.read(reply_size(head) - 4), cmd)
                except LinkError as e:
                    err = e
            else:
                err = LinkError("no reply")
            self._quiet()
        raise LinkError("%r: %s, %d times" % (cmd, err, tries))

    def status(self) -> dict:
        return decode_status(self.ask("s"))

    def words(self, addr: int, n: int) -> list[int]:
        out = []
        while len(out) < n:
            k = min(MAX_WORDS, n - len(out))
            p = self.ask("t", struct.pack("<HH", addr + len(out), k))
            out += struct.unpack("<%dI" % k, p)
        return out

    def stats(self, window: int) -> dict:
        return decode_stats(self.words(*REGS), self.words(*HIST_X), self.words(*HIST_E), window)

    def records(self, block: int, n: int) -> bytes:
        return self.ask("r", struct.pack("<IH", block, n))

    def stop_and_drain(self) -> dict:
        st = self.status()
        if st["state"] in ("armed", "triggered"):
            self.ask("x")
        for _ in range(100):
            st = self.status()
            if st["drained"] and st["state"] in ("idle", "stopped"):
                return st
            time.sleep(0.01)
        raise LinkError("the trace didn't drain")

    def phase_step(self) -> int:
        """One step later, checked against the status: a reply lost after the step mustn't make two."""
        before = self.status()["phase"]
        try:
            self.ask("p", tries=1)
        except LinkError:
            pass
        now = self.status()["phase"]
        if now == before:
            self.ask("p", tries=1)
            now = self.status()["phase"]
        if now != (before + 1) % PHASE_STEPS:
            raise LinkError("phase %d after a step from %d" % (now, before))
        return now

    def memtest(self, blocks: int = 0) -> dict:
        try:
            self.ask("m", struct.pack("<I", blocks))
        except Refused as e:  # the first try went through and only its reply was lost
            if e.code != 3:
                raise
        t0 = time.monotonic()
        while True:
            st = self.status()
            if not st["mt_running"]:
                return st
            if time.monotonic() - t0 > 30:
                raise LinkError("memtest still running after 30 s")
            time.sleep(0.05)


def find_port() -> str:
    if os.environ.get("ANALYZER_PORT"):
        return os.environ["ANALYZER_PORT"]
    from serial.tools import list_ports
    ports = sorted(p.device for p in list_ports.comports() if "usbmodem" in p.device or "ttyACM" in p.device)
    if len(ports) != 1:
        sys.exit("give --port (USB modem ports: %s)" % (", ".join(ports) or "none"))
    return ports[0]


# ---- the commands ---------------------------------------------------------------------------------------------------

def show_status(st: dict) -> None:
    ring = 1 << st["aw"]
    n = ring if st["wrapped"] else st["wp"]
    print("card %s; SDRAM %s; trace %s%s, %d of %d records%s; %d lost" % (
        "ready" if st["ready"] else "NOT READY", "ready" if st["sdram_ready"] else "not ready", st["state"],
        "" if st["drained"] else " (draining)", n, ring, " (the ring wrapped)" if st["wrapped"] else "", st["lost"]))
    print("  %s" % st["cfg"])
    if st["mt_running"]:
        mt = "running"
    elif not st["mt_done"]:
        mt = "not run"
    elif st["mt_failed"]:
        mt = "FAILED: %d blocks wrong, data lines %04X, first at block %d" % (
            st["mt_bad"], st["mt_bad_bits"], st["mt_first_bad"])
    else:
        mt = "passed"
    print("  memtest %s (%s blocks); SDRAM clock %.1f° (SDRAM_PHASE %d, %+d steps)" % (
        mt, st["mt_blocks"] or "all", 7.5 * ((st["sdram_phase"] + st["phase"]) % PHASE_STEPS),
        st["sdram_phase"], st["phase"]))
    print("  the card holds INIT/" if st["init_held"] else "  time %.6f s" % (st["time"] * 1e-8))
    names = lambda bits: ", ".join(n for k, n in enumerate(CMD_NAMES[:5]) if bits >> k & 1) or "none"
    print("  commands low now: %s; stuck (low over 1 ms, left out of cycles): %s" % (
        names(st["cmds_low"]), names(st["cmds_stuck"])))


def cmd_read(card: Card, path: str) -> None:
    st = card.status()
    if st["state"] in ("armed", "triggered"):
        print("stopping the trace (it's %s) so the file ends where the ring does" % st["state"])
    st = card.stop_and_drain()
    ring = 1 << st["aw"]
    n, first = (ring, st["wp"]) if st["wrapped"] else (st["wp"], 0)
    print("%d records, about %.0f s" % (n, n * 16 * 10 / BAUD * 1.05))
    t0 = time.monotonic()
    with open(path, "wb") as f:
        done = 0
        while done < n:
            k = min(MAX_RECORDS, n - done)
            f.write(card.records((first + done) % ring, k))
            done += k
            if done % (64 * MAX_RECORDS) == 0 or done == n:
                print("  %d (%.0f s)" % (done, time.monotonic() - t0), flush=True)
    print("wrote %s" % path)


def cmd_list(path: str) -> None:
    data = open(path, "rb").read()
    recs = [decode_record(data[i:i + 16]) for i in range(0, len(data) - 15, 16)]
    if not recs:
        print("no records")
        return
    times = full_times(recs)
    order = sorted(range(len(recs)), key=lambda i: times[i])
    trig = next((times[i] for i in order if recs[i].get("type") == "trigger"), times[order[0]] if order else 0)
    print("%14s  (us from the %s)" % ("time", "trigger" if any(r.get("type") == "trigger" for r in recs) else
                                      "first record"))
    for i in order:
        print("%14.2f  %s" % ((times[i] - trig) / 100, describe(recs[i])))


def cmd_sweep(card: Card) -> None:
    st = card.status()
    start = st["phase"]
    print("memtest at each of %d phases, %.1f° apart (about a second each)" % (PHASE_STEPS, 360 / PHASE_STEPS))
    passed = []
    for i in range(PHASE_STEPS):
        r = card.memtest()
        passed.append(not r["mt_failed"])
        deg = 7.5 * ((st["sdram_phase"] + r["phase"]) % PHASE_STEPS)
        print("  %+3d  %5.1f°  %s" % (i, deg, "pass" if passed[-1] else "fail (%d blocks)" % r["mt_bad"]), flush=True)
        card.phase_step()
    print("  " + "".join("#" if p else "." for p in passed) + "   (# passes, from %+d steps)" % start)
    length, first, best = sweep_window(passed)
    if not length:
        print("no phase passes: check the SDRAM, then the clock")
        return
    if length == PHASE_STEPS:
        print("every phase passes")
    else:
        print("passes over %d steps (%.1f°), from %+d; the middle is %+d" % (length, 7.5 * length, first, best))
    for _ in range(best):
        card.phase_step()
    r = card.memtest()
    phase = (st["sdram_phase"] + r["phase"]) % PHASE_STEPS
    print("now at the middle, %.1f°: memtest %s" % (7.5 * phase, "FAILED" if r["mt_failed"] else "passed"))
    print("to build it in: SDRAM_PHASE = %d in analyzer_top.v (CLKOS_CPHASE %d, CLKOS_FPHASE %d)" % (
        phase, 2 + phase // 8, phase % 8))
    print("the trace is idle: arm it again")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--port", help="the iCELink's serial port")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("status")
    sub.add_parser("stats")
    sub.add_parser("clear")
    a = sub.add_parser("arm")
    a.add_argument("--window", action="append", default=[], help="up to 4 (default: all)")
    a.add_argument("--no-events", action="store_true")
    a.add_argument("--trigger", default="at-once")
    a.add_argument("--post", type=int)
    sub.add_parser("stop")
    r = sub.add_parser("read")
    r.add_argument("file")
    li = sub.add_parser("list")
    li.add_argument("file")
    m = sub.add_parser("memtest")
    m.add_argument("--sweep", action="store_true")
    args = ap.parse_args()

    if args.cmd == "list":
        return cmd_list(args.file)
    card = Card(args.port or find_port())
    if args.cmd == "status":
        show_status(card.status())
    elif args.cmd == "stats":
        st = card.status()
        print_stats(card.stats(st["clk_window"]))
    elif args.cmd == "clear":
        card.ask("c")
    elif args.cmd == "arm":
        st = card.status()
        ring = 1 << st["aw"]
        if len(args.window) > 4:
            sys.exit("4 windows at most")
        try:
            windows = [Window.parse(w) for w in args.window] or [Window(0x3F)]
            kind, tw, data, mask = parse_trigger(args.trigger)
        except ValueError as e:
            sys.exit(str(e))
        post = ring - 2 if args.post is None else args.post
        if not 0 <= post < 2 * ring:
            sys.exit("--post: 0 to %d" % (2 * ring - 1))
        cfg = Config(windows + [Window(0, 0, 0)] * (4 - len(windows)), not args.no_events, kind, tw, data, mask,
                     post)
        card.ask("a", cfg.pack())
        show_status(card.status())
    elif args.cmd == "stop":
        show_status(card.stop_and_drain())
    elif args.cmd == "read":
        cmd_read(card, args.file)
    elif args.cmd == "memtest":
        if args.sweep:
            cmd_sweep(card)
        else:
            r = card.memtest()
            show_status(r)


if __name__ == "__main__":
    try:
        main()
    except (LinkError, Refused) as e:
        sys.exit("analyzer: %s" % e)
