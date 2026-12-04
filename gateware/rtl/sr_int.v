// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The INT lines through the carrier's shift registers (docs/carrier.md, SR). Each frame, 8 clocks at 10 MHz shift
// the enables into the '595 and the levels loaded last frame out of the '165; then a low pulse on SR_STB reloads the
// '165, and its rising edge latches the '595's outputs. 90 system clocks, 0.9 µs, a frame.
//
// Bit order, as the carrier wires them:
//   '595 QA-QH = INT0, 1, 2, 3, 5, 7, 6, 4 enables. The first bit shifted ends in QH, so the order out is
//     INT4, 6, 7, 5, 3, 2, 1, 0.
//   '165 D0-D7 = INT7, 4, 2, 0, 1, 3, 5, 6, and D7 comes out first, so the order in is INT6, 5, 3, 1, 0, 2, 4, 7.
// int_in changes only when two frames in a row agree (B19).

module sr_int (
    input  wire       clk,
    input  wire       rst,
    input  wire [7:0] int_en,     // 1 = pull INTn/ low, by INT number
    output reg  [7:0] int_in = 8'h00,  // 1 = INTn/ seen low for two frames, by INT number
    output reg        frame = 1'b0,    // one clock as each frame's enables reach the '595's outputs
    output reg        SR_CLK = 1'b0,
    output reg        SR_STB = 1'b1,
    output reg        SR_DOUT = 1'b0,
    input  wire       SR_DIN
);
    localparam HALF = 5;  // system clocks per half SR_CLK period

    reg [1:0] din_s = 2'b11;
    always @(posedge clk) din_s <= {din_s[0], SR_DIN};

    reg [3:0] bitn = 4'd0;   // 0-7: shifting bit n, SR_CLK low then high; 8: SR_STB low, then high
    reg [2:0] t = 3'd0;      // clocks into this half
    reg       hi = 1'b0;     // second half of the bit or strobe
    reg [7:0] out = 8'h00;   // enables in shift order
    reg [7:0] got = 8'h00;   // '165 levels in shift order (bus level, active low)
    reg [7:0] prev = 8'h00;  // last frame's levels, by INT number, active high

    wire [7:0] by_int = ~{got[0], got[7], got[6], got[1], got[5], got[2], got[4], got[3]};
    // by_int[k] = INTk: got[0..7] arrived as INT6, 5, 3, 1, 0, 2, 4, 7

    always @(posedge clk) begin
        frame <= 1'b0;
        if (rst) begin
            bitn <= 4'd0; t <= 3'd0; hi <= 1'b0;
            SR_CLK <= 1'b0; SR_STB <= 1'b1; SR_DOUT <= 1'b0;
            out <= {int_en[4], int_en[6], int_en[7], int_en[5], int_en[3], int_en[2], int_en[1], int_en[0]};
        end else if (t != HALF - 1) begin
            t <= t + 3'd1;
            if (bitn < 8 && !hi && t == 3'd0) SR_DOUT <= out[7];
        end else begin
            t <= 3'd0;
            hi <= !hi;
            if (bitn < 8) begin
                if (!hi) begin                // end of the low half: take the '165's bit, then clock both
                    got <= {got[6:0], din_s[1]};
                    SR_CLK <= 1'b1;
                    out <= {out[6:0], 1'b0};
                end else begin
                    SR_CLK <= 1'b0;
                    bitn <= bitn + 4'd1;
                    if (bitn == 4'd7) SR_STB <= 1'b0;  // all 8 shifted: reload the '165
                end
            end else if (!hi) begin
                SR_STB <= 1'b1;               // rising edge: the '595 shows this frame's enables
                frame <= 1'b1;
                prev <= by_int;
                if (by_int == prev) int_in <= by_int;
            end else begin                    // the '165 has held its new levels for a half: next frame
                bitn <= 4'd0;
                out <= {int_en[4], int_en[6], int_en[7], int_en[5], int_en[3], int_en[2], int_en[1], int_en[0]};
            end
        end
    end
endmodule
