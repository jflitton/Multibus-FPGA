// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// BUSY/, CBRQ/ and BPRN/ from their 5 ns samples (bus_in.v), filtered, with where each edge fell after BCLK/'s last
// falling edge (docs/gateware.md, Events; Statistics).
//
// A new level counts once three samples in a row have it, 10 ns, as bus_in.v's 10 ns lines need two; a change that
// goes back sooner is a glitch. Edges come out on the same clock as bus_in.v's filtered lines would show an edge
// sampled at the same time.
//
// Positions count 5 ns samples from BCLK/'s falling edge (the first sample with BCLK/ low is 0), saturating at
// 65535. p0 and p1 are the positions of the two samples taken with the first samples of whatever changes on the
// outputs this clock: a line in `moved` with its `half` bit 0 started at p0, with 1 at p1; bus_in.v's lines at p0.
// BCLK/ itself isn't filtered: ringing shows in its statistics, and here as positions restarting.

`default_nettype none

module arb (
    input  wire        clk,
    input  wire [1:0]  bclk, busy, cbrq, bprn,  // 1 = asserted, [0] the earlier sample
    output reg  [2:0]  lvl = 3'd0,              // {bprn, cbrq, busy}, filtered
    output reg  [2:0]  moved = 3'd0,            // that line changed level this clock
    output reg  [2:0]  half = 3'd0,             // ... and its new level's first sample was the later of a pair
    output reg  [15:0] p0 = 16'd0,
    output reg  [15:0] p1 = 16'd0,
    output reg  [2:0]  glitch = 3'd0
);
    // Positions of this clock's two samples
    reg  [15:0] bc = 16'hFFFF;  // position of the last sample
    reg         bl = 1'b0;      // BCLK/'s last sample
    wire [15:0] b1 = (bc == 16'hFFFF) ? bc : bc + 16'd1;          // from the register alone, for timing
    wire [15:0] b2 = (bc[15:1] == 15'h7FFF) ? 16'hFFFF : bc + 16'd2;
    wire        fall0 = bclk[0] && !bl, fall1 = bclk[1] && !bclk[0];
    wire [15:0] q0 = fall0 ? 16'd0 : b1;
    wire [15:0] q1 = fall1 ? 16'd0 : fall0 ? 16'd1 : b2;
    reg  [31:0] h1 = 32'd0;  // the last clock's

    // The filter, two samples a clock: n counts the samples in a row that differ from the level
    reg [2:0] f = 3'd0;
    reg [8:0] n = 9'd0;
    wire [5:0] s = {bprn, cbrq, busy};
    reg       fi, acc, hf, g;
    reg [2:0] ni;
    integer i, k;
    always @(posedge clk) begin
        bc <= q1;
        bl <= bclk[1];
        h1 <= {q1, q0};
        {p1, p0} <= h1;  // a run of three that ends this clock began last clock

        for (i = 0; i < 3; i = i + 1) begin
            fi = f[i]; ni = n[3*i +: 3]; acc = 1'b0; hf = 1'b0; g = 1'b0;
            for (k = 0; k < 2; k = k + 1) begin
                if (s[2*i + k] == fi) begin
                    if (ni != 3'd0) g = 1'b1;
                    ni = 3'd0;
                end else if (ni == 3'd2) begin
                    fi = s[2*i + k];
                    ni = 3'd0;
                    acc = 1'b1;
                    hf = k;
                end else
                    ni = ni + 3'd1;
            end
            f[i] <= fi;
            n[3*i +: 3] <= ni;
            lvl[i] <= fi;
            moved[i] <= acc;
            half[i] <= hf;
            glitch[i] <= g;
        end
    end
endmodule

`default_nettype wire
