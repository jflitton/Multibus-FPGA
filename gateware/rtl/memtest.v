// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The SDRAM test (docs/gateware.md, SDRAM), through sdram.v's block port.
//
//  1. The address lines one at a time: block 0 and each block 2^k, each with its own data, written and then read
//     back. A line stuck, open or shorted to another makes two of them the same block, and one reads back wrong.
//     So does a COLS setting the part doesn't have: its top column line is one of them.
//  2. The first `blocks` blocks (0, or more than there are: all of them), taken at `start`, written from a
//     pseudo-random sequence and read back; then again with the data inverted, so every bit of every word holds a
//     0 and a 1.
//
// `bad` counts the blocks that read back wrong, `bad_bits` the data lines wrong in any of them, `first_bad` the first
// one's address. At 100 MHz the whole of a 32 MB part takes about 0.7 s.

`default_nettype none

module memtest #(
    parameter integer AW = 21
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          start,
    input  wire [31:0]   blocks,
    output reg           busy = 1'b0,
    output reg           done = 1'b0,      // finished once since reset
    output reg  [15:0]   bad = 16'd0,      // stops at 65535
    output reg  [15:0]   bad_bits = 16'd0,
    output reg  [AW-1:0] first_bad = 0,

    output wire          req_valid,
    input  wire          req_ready,
    output wire          req_we,
    output wire [AW-1:0] req_addr,
    output wire [127:0]  req_wdata,
    input  wire          rd_valid,
    input  wire [127:0]  rd_data
);
    localparam [AW:0] ALL = {1'b1, {AW{1'b0}}};
    localparam [AW:0] NWALK = AW + 1;
    localparam [31:0] SEED = 32'h0000_0001, TAPS = 32'h8020_0003;  // x^32 + x^22 + x^2 + x + 1

    localparam P_WALK_W = 2'd0, P_WALK_R = 2'd1, P_FILL_W = 2'd2, P_FILL_R = 2'd3;
    reg [1:0]  ph = P_WALK_W;
    reg        inv = 1'b0;      // step 2's second pass
    reg [AW:0] ia = 0, ra = 0;  // blocks asked for, blocks read back
    reg [AW-1:0] wa = 0, wra = 0;  // step 1's address, asking and reading back
    reg [31:0] ls = SEED, le = SEED;  // step 2's sequence, asking and checking
    reg [AW:0] nfill = ALL;
    reg [AW:0] ask = 0, back = 0;  // this step's blocks still to ask for, still to come back

    function [31:0] step(input [31:0] s);
        step = {1'b0, s[31:1]} ^ (s[0] ? TAPS : 32'd0);
    endfunction

    function [127:0] walk_data(input [AW:0] j);
        integer w;
        for (w = 0; w < 8; w = w + 1) walk_data[16*w +: 16] = {2'b11, 5'd0, j[5:0], w[2:0]};
    endfunction

    function [127:0] fill_data(input [31:0] s, input n);
        fill_data = {s[23:16], s[31:24], s[7:0], s[15:8], s[31:16] ^ 16'hAAAA, s[15:0] ^ 16'h5555,
                     ~s[31:16], ~s[15:0], s[31:16], s[15:0]} ^ {128{n}};
    endfunction

    wire walk = ph == P_WALK_W || ph == P_WALK_R;
    assign req_valid = busy && ask != 0;
    assign req_we    = ph == P_WALK_W || ph == P_FILL_W;
    assign req_addr  = walk ? wa : ia[AW-1:0];
    assign req_wdata = walk ? walk_data(ia) : fill_data(ls, inv);

    // Checking a block back takes three clocks: its difference, the data lines in it, the count
    wire [127:0] want = walk ? walk_data(ra) : fill_data(le, inv);
    reg          c1 = 1'b0, c2 = 1'b0;
    reg [127:0]  diff = 128'd0;
    reg [15:0]   diff_bits = 16'd0;
    reg [AW-1:0] c1_addr = 0, c2_addr = 0;
    reg          fin = 1'b0;    // the step ended last clock
    integer      k;

    always @(posedge clk) begin
        if (start && !busy) begin
            busy <= 1'b1;
            c1 <= 1'b0; c2 <= 1'b0; fin <= 1'b0;
            bad <= 16'd0; bad_bits <= 16'd0; first_bad <= 0;
            ph <= P_WALK_W; inv <= 1'b0;
            ia <= 0; ra <= 0; wa <= 0; wra <= 0; ls <= SEED; le <= SEED;
            ask <= NWALK; back <= NWALK;
            nfill <= (blocks == 32'd0 || blocks > ALL) ? ALL : blocks[AW:0];
        end else if (busy) begin
            if (req_valid && req_ready) begin
                ask <= ask - 1'b1;
                ia <= ia + 1'b1;
                wa <= (ia == 0) ? 1 : wa << 1;
                ls <= step(ls);
            end
            c1 <= rd_valid;
            c2 <= c1;
            diff <= rd_data ^ want;
            c1_addr <= walk ? wra : ra[AW-1:0];
            c2_addr <= c1_addr;
            diff_bits <= diff[15:0] | diff[31:16] | diff[47:32] | diff[63:48] | diff[79:64] | diff[95:80] |
                         diff[111:96] | diff[127:112];
            if (c2) begin
                if (diff_bits == 16'd0) begin
                    // right (written this way round so that in simulation a block with X in it counts as wrong)
                end else begin
                    if (bad == 16'd0) first_bad <= c2_addr;
                    if (bad != 16'hFFFF) bad <= bad + 16'd1;
                    for (k = 0; k < 16; k = k + 1)
                        if (!diff_bits[k]) begin
                            // likewise: a line read as X is wrong, and bad_bits stays 0s and 1s for the host
                        end else
                            bad_bits[k] <= 1'b1;
                end
            end
            if (rd_valid) begin
                back <= back - 1'b1;
                ra <= ra + 1'b1;
                wra <= (ra == 0) ? 1 : wra << 1;
                le <= step(le);
            end
            // A write step ends once all are asked for (the controller keeps order); a read step once all are back.
            // Seen a clock late, for timing.
            fin <= !fin && ((req_we && ask == 0) || (!req_we && back == 0 && !c1 && !c2));
            if (fin) begin
                ia <= 0; ra <= 0; wa <= 0; wra <= 0; ls <= SEED; le <= SEED;
                ask <= (ph == P_WALK_W) ? NWALK : nfill;
                back <= (ph == P_WALK_W) ? NWALK : nfill;
                case (ph)
                    P_WALK_W: ph <= P_WALK_R;
                    P_WALK_R: ph <= P_FILL_W;
                    P_FILL_W: ph <= P_FILL_R;
                    P_FILL_R: if (!inv) begin
                                  inv <= 1'b1;
                                  ph <= P_FILL_W;
                              end else begin
                                  busy <= 1'b0;
                                  done <= 1'b1;
                              end
                endcase
            end
        end
        if (rst) begin  // only these, so the reset's wide net isn't in front of every register's enable
            busy <= 1'b0;
            done <= 1'b0;
        end
    end
endmodule

`default_nettype wire
