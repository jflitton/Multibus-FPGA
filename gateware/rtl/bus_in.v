// Every bus line the FPGA receives, synchronised to the 100 MHz clock and made active high: 1 = the bus line is low
// (asserted). The lines pass the same flops, so lines that change together are seen together (docs/gateware.md,
// Inputs).
//
// BCLK/, BUSY/, CBRQ/ and BPRN/ are sampled on both clock edges by the input DDR registers in their I/O cells, every
// 5 ns: bit [0] of each pair is the earlier sample, [1] the later. That takes IDDRX1F's Q0 as the rising-edge sample
// and Q1 as the falling edge after it, Lattice's usual DDR order; no Lattice document at hand states it. Were it the
// other way round, BCLK/ would show a 5 ns glitch at about half its edges, and the fix is swapping Q0 and Q1 here.
// The DDR pairs line up with the other lines to within a clock.

module bus_in (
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
    output wire        bhen, lock, inta, mrdc, mwtc, iorc, iowc,
    output wire        xack, init, inh1, inh2, cclk,
    output reg  [1:0]  bclk, busy, cbrq, bprn
);
    initial {bclk, busy, cbrq, bprn} = 8'h00;
    localparam W = 24 + 16 + 7 + 5;
    reg [W-1:0] s1 = {W{1'b0}}, s2 = {W{1'b0}};
    always @(posedge clk) begin
        s1 <= ~{A, D, BHEN, LOCK, INTA, MRDC, MWTC, IORC, IOWC, XACK_IN, INIT_IN, INH1_IN, INH2_IN, CCLK_IN};
        s2 <= s1;
    end
    assign {adr, dat, bhen, lock, inta, mrdc, mwtc, iorc, iowc, xack, init, inh1, inh2, cclk} = s2;

    wire [1:0] bclk_q, busy_q, cbrq_q, bprn_q;
    IDDRX1F bclk_ddr (.D(BCLK_IN), .SCLK(clk), .RST(1'b0), .Q0(bclk_q[0]), .Q1(bclk_q[1]));
    IDDRX1F busy_ddr (.D(BUSY_IN), .SCLK(clk), .RST(1'b0), .Q0(busy_q[0]), .Q1(busy_q[1]));
    IDDRX1F cbrq_ddr (.D(CBRQ_IN), .SCLK(clk), .RST(1'b0), .Q0(cbrq_q[0]), .Q1(cbrq_q[1]));
    IDDRX1F bprn_ddr (.D(BPRN_IN), .SCLK(clk), .RST(1'b0), .Q0(bprn_q[0]), .Q1(bprn_q[1]));
    always @(posedge clk) begin
        bclk <= ~bclk_q;
        busy <= ~busy_q;
        cbrq <= ~cbrq_q;
        bprn <= ~bprn_q;
    end
endmodule
