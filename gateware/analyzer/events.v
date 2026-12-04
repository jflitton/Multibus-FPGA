// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// Events (docs/gateware.md, Bus cycles): a record whenever BUSY/, CBRQ/, BPRN/, INIT/, LOCK/, INH1/, INH2/ or an INT
// line changes, with all their levels, which changed, whether the card itself is holding INIT/, and the time since
// BCLK/'s last falling edge in 5 ns samples (arb.v): to the earliest first sample among the lines that changed.
//
//   [1:0] 1  [33:2] time  [48:34] levels  [63:49] changed  [64] the card holds INIT/  [80:65] since BCLK/
// Levels and changed, bit 0 up: BUSY/, CBRQ/, BPRN/, INIT/, LOCK/, INH1/, INH2/, INT0/-INT7/; 1 = low.

`default_nettype none

module events (
    input  wire         clk,
    input  wire         rst,
    input  wire [31:0]  now,
    input  wire [14:0]  lvl,
    input  wire         init_held,
    input  wire [2:0]   half,        // arb.v's, for BUSY/, CBRQ/, BPRN/
    input  wire [15:0]  p0, p1,
    output reg          valid = 1'b0,
    output reg  [127:0] rec = 128'd0
);
    // Inputs registered first, all together, for timing; `now` with them, so the time is the change's
    reg  [14:0] l = 15'd0, last = 15'd0;
    reg         held = 1'b0;
    reg  [2:0]  hf = 3'd0;
    reg  [15:0] q0 = 16'd0, q1 = 16'd0;
    reg  [31:0] t = 32'd0;
    wire [14:0] chg = l ^ last;
    wire        early = (chg[2:0] & ~hf) != 3'd0 || chg[14:3] != 12'd0;

    always @(posedge clk) begin
        l <= lvl; held <= init_held; hf <= half; q0 <= p0; q1 <= p1; t <= now;
        last <= l;
        valid <= !rst && chg != 15'd0;
        rec <= {47'd0, early ? q0 : q1, held, chg, l, t, 2'd1};  // every clock: only valid waits on a change
    end
endmodule

`default_nettype wire
