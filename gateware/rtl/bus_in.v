// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// Every bus line the FPGA receives, synchronised to the 100 MHz clock and made active high: 1 = the bus line is low
// (asserted). The lines pass the same flops, so lines that change together are seen together (docs/gateware.md,
// Inputs).
//
// The control lines (the five commands, XACK/, INIT/, LOCK/, INH1/, INH2/) are filtered: a new level counts once two
// samples in a row have it. Anything held 20 ns counts, as it must: XACK/ can be low for no longer (tCMPH, with tXAH
// 0). A change that goes back sooner is a glitch: dropped, and a one-clock pulse on its `glitch` bit. The filter
// delays every edge by two clocks, and the address, BHEN/ and data come out two clocks later too, so a command's
// samples and the address's line up: the address at the clock a command is first seen is the one sampled with the
// command's first sample.
//
// BCLK/, BUSY/, CBRQ/ and BPRN/ are sampled on both clock edges by the input DDR registers in their I/O cells, every
// 5 ns, and come out unfiltered: bit [0] of each pair is the earlier sample, [1] the later, and [0] is taken at the
// same edge as the other lines' samples. That takes IDDRX1F's Q0 as the rising-edge sample and Q1 as the falling edge
// after it, Lattice's usual DDR order; no Lattice document at hand states it. Were it the other way round, BCLK/
// would show a 5 ns glitch at about half its edges, and the fix is swapping Q0 and Q1 here. CCLK/ is unfiltered too.
// A master role sets ARB_DDR 0: BUSY/, CBRQ/ and BPRN/ then go to its arbitration sampler, since a pin's I/O register
// can't feed both (docs/gateware.md, Arbitration sampler), and these four outputs read 0.

`default_nettype none

module bus_in #(
    parameter integer ARB_DDR = 1  // 1: sample BCLK/, BUSY/, CBRQ/, BPRN/ every 5 ns (the analyzer)
) (
    input  wire        clk,
    // pins: bus levels through the buffers, active low
    input  wire [23:0] A,
    input  wire [15:0] D,
    input  wire        BHEN, LOCK, INTA, MRDC, MWTC, IORC, IOWC,
    input  wire        XACK_IN, INIT_IN, INH1_IN, INH2_IN, CCLK_IN,
    input  wire        BCLK_IN, BUSY_IN, CBRQ_IN, BPRN_IN,
    // synchronised, 1 = asserted
    output wire [23:0] adr,
    output wire [15:0] dat,
    output wire        bhen,
    output wire        mrdc, mwtc, iorc, iowc, inta, xack, init, lock, inh1, inh2,  // filtered
    output reg  [9:0]  glitch = 10'd0,  // in the order above, mrdc = bit 0
    output wire        cclk,
    output wire [1:0]  bclk, busy, cbrq, bprn
);
    localparam W = 24 + 16 + 1 + 10 + 1;
    reg [W-1:0] s1 = {W{1'b0}}, s2 = {W{1'b0}};
    always @(posedge clk) begin
        s1 <= ~{A, D, BHEN, INH2_IN, INH1_IN, LOCK, INIT_IN, XACK_IN, INTA, IOWC, IORC, MWTC, MRDC, CCLK_IN};
        s2 <= s1;
    end
    wire [40:0] ad = s2[W-1 -: 41];
    wire [9:0]  ctl = s2[10:1];
    assign cclk = s2[0];

    // The address and data, two clocks on
    reg [40:0] d1 = 41'd0, d2 = 41'd0;
    always @(posedge clk) begin
        d1 <= ad;
        d2 <= d1;
    end
    assign {adr, dat, bhen} = d2;

    // The filter: n marks a sample that differed from the level
    reg [9:0] f = 10'd0, n = 10'd0;
    integer i;
    always @(posedge clk) begin
        glitch <= 10'd0;
        for (i = 0; i < 10; i = i + 1) begin
            if (ctl[i] == f[i]) begin
                if (n[i]) glitch[i] <= 1'b1;
                n[i] <= 1'b0;
            end else if (n[i]) begin
                f[i] <= ctl[i];
                n[i] <= 1'b0;
            end else
                n[i] <= 1'b1;
        end
    end
    assign {inh2, inh1, lock, init, xack, inta, iowc, iorc, mwtc, mrdc} = f;

    generate if (ARB_DDR) begin : arb_ddr
        wire [1:0] bclk_q, busy_q, cbrq_q, bprn_q;
        IDDRX1F bclk_ddr (.D(BCLK_IN), .SCLK(clk), .RST(1'b0), .Q0(bclk_q[0]), .Q1(bclk_q[1]));
        IDDRX1F busy_ddr (.D(BUSY_IN), .SCLK(clk), .RST(1'b0), .Q0(busy_q[0]), .Q1(busy_q[1]));
        IDDRX1F cbrq_ddr (.D(CBRQ_IN), .SCLK(clk), .RST(1'b0), .Q0(cbrq_q[0]), .Q1(cbrq_q[1]));
        IDDRX1F bprn_ddr (.D(BPRN_IN), .SCLK(clk), .RST(1'b0), .Q0(bprn_q[0]), .Q1(bprn_q[1]));
        assign bclk = ~bclk_q;
        assign busy = ~busy_q;
        assign cbrq = ~cbrq_q;
        assign bprn = ~bprn_q;
    end else begin : no_arb_ddr
        assign {bclk, busy, cbrq, bprn} = 8'd0;
    end endgenerate
endmodule

`default_nettype wire
