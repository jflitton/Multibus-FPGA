// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The carrier's pins in, and the card's bring-up (docs/gateware.md, Pins and safe state; docs/carrier.md, Control
// pins at power-up): every bus line the FPGA receives, made active high in this one place, the INT lines through the
// shift registers, BUF_OE_N and INIT_EN.
//
// BUF_OE_N and INIT_EN leave configuration in their safe states, from the registers' initial values: buffers off,
// INIT/ held. After reset (the PLL locked):
//   1. two shift-register frames of zeros: the '595 holds every INT enable off;
//   2. BUF_OE_N low: receivers on, MASTER and DAT_DIR low, so every transceiver points into the FPGA;
//   3. 10 µs for the input flops;
//   4. INIT_EN low: INIT/ released (B18), and `ready`.
// The bus drivers (MASTER, DAT_DIR, the bus lines a role drives, the Q enables, BREQ_N, REQ, the clock outputs) are
// the top level's: the analyzer ties them off (R1.2); a role holds them in their carrier.md states until `ready`.
// The INT enables are held off here until then.

module card_io #(
    parameter integer ARB_DDR = 1  // 0 for a master: its arbitration sampler takes BUSY/, CBRQ/, BPRN/ (bus_in.v)
) (
    input  wire        clk,
    input  wire        rst,
    // carrier pins: what the FPGA receives
    input  wire [23:0] A,
    input  wire [15:0] D,
    input  wire        BHEN, LOCK, INTA, MRDC, MWTC, IORC, IOWC,
    input  wire        XACK_IN, BUSY_IN, BPRN_IN, BCLK_IN, CCLK_IN, INIT_IN, CBRQ_IN, INH1_IN, INH2_IN,
    output reg         BUF_OE_N = 1'b1,
    output reg         INIT_EN = 1'b1,
    output wire        SR_STB, SR_CLK, SR_DOUT,
    input  wire        SR_DIN,
    // the INT lines the role pulls low, by INT number
    input  wire [7:0]  int_en,
    // the bus, synchronised, 1 = asserted, the control lines filtered (bus_in.v)
    output wire [23:0] adr,
    output wire [15:0] dat,
    output wire        bhen, lock, inta, mrdc, mwtc, iorc, iowc,
    output wire        xack, init, inh1, inh2, cclk,
    output wire [9:0]  glitch,
    output wire [1:0]  bclk, busy, cbrq, bprn,
    output wire [7:0]  int_in,
    // state
    output reg         ready = 1'b0,
    output wire        init_held      // the card itself is holding INIT/
);
    assign init_held = INIT_EN;

    bus_in #(.ARB_DDR(ARB_DDR)) bus (
        .clk(clk), .A(A), .D(D), .BHEN(BHEN), .LOCK(LOCK), .INTA(INTA), .MRDC(MRDC), .MWTC(MWTC),
        .IORC(IORC), .IOWC(IOWC), .XACK_IN(XACK_IN), .INIT_IN(INIT_IN), .INH1_IN(INH1_IN), .INH2_IN(INH2_IN),
        .CCLK_IN(CCLK_IN), .BCLK_IN(BCLK_IN), .BUSY_IN(BUSY_IN), .CBRQ_IN(CBRQ_IN), .BPRN_IN(BPRN_IN),
        .adr(adr), .dat(dat), .bhen(bhen), .lock(lock), .inta(inta), .mrdc(mrdc), .mwtc(mwtc), .iorc(iorc),
        .iowc(iowc), .xack(xack), .init(init), .inh1(inh1), .inh2(inh2), .cclk(cclk), .glitch(glitch),
        .bclk(bclk), .busy(busy), .cbrq(cbrq), .bprn(bprn)
    );

    wire frame;
    sr_int sr (
        .clk(clk), .rst(rst), .int_en(ready ? int_en : 8'h00), .int_in(int_in), .frame(frame),
        .SR_CLK(SR_CLK), .SR_STB(SR_STB), .SR_DOUT(SR_DOUT), .SR_DIN(SR_DIN)
    );

    localparam SETTLE = 1000;  // 10 µs
    reg [1:0]  frames = 2'd0;
    reg [9:0]  n = 10'd0;
    always @(posedge clk) begin
        if (rst) begin
            BUF_OE_N <= 1'b1;
            INIT_EN <= 1'b1;
            ready <= 1'b0;
            frames <= 2'd0;
            n <= 10'd0;
        end else if (frames != 2'd2) begin
            if (frame) frames <= frames + 2'd1;
        end else if (BUF_OE_N) begin
            BUF_OE_N <= 1'b0;
        end else if (n != SETTLE - 1) begin
            n <= n + 10'd1;
        end else begin
            INIT_EN <= 1'b0;
            ready <= 1'b1;
        end
    end
endmodule
