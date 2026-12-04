// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// Bus cycles (docs/gateware.md, Bus cycles): one record per command, from bus_in.v's filtered lines.
//
// A cycle runs from the clock any command is first seen to the clock none is. The address, BHEN/ and write data are
// the last samples with the command still active. Read data is the sample after the first with XACK/ low, or the last
// if the command ends first: the spec lets it appear as late as XACK/ and go as soon as the command ends, at least
// 20 ns later (tDXL, tCMPH, tDHR), and that sample is the furthest from both ends that can be known when it's taken.
// LOCK/, INH1/ and INH2/ count if seen at any clock of the cycle. Times are in
// clocks: XACK/ delay from the first clock to the first with XACK/ (0 if it was already low), width from the first
// clock to the end, and release from the end to the first clock with XACK/ high again, which the record waits for, up
// to 255 clocks or the next command. A cycle with no XACK/ has neither.
//
// A command line held low for STUCK clocks (1 ms; no cycle comes close) is stuck: no board drives it and nothing pulls
// it up, so the receiver's bus-hold keeps it low (INTA/ on a bus with no bus-vectored interrupts). It leaves cycle
// detection until it goes high again, and the cycle it held open is dropped, not recorded. Without this, one stuck
// line keeps a single cycle open for ever and no cycle is ever recorded.
//
// The record (16 bytes, docs/gateware.md has the table):
//   [1:0] 0  [33:2] time  [36:34] command  [60:37] address  [61] BHEN/  [62] LOCK/  [63] INH1/  [64] INH2/
//   [80:65] data  [96:81] XACK/ delay  [112:97] width  [120:113] release
//   [121] no XACK/  [122] address changed  [123] write data changed

`default_nettype none

module cycles #(
    parameter integer STUCK = 100000  // clocks a command may stay low before it counts as stuck; the bench shortens it
) (
    input  wire         clk,
    input  wire         rst,
    input  wire [31:0]  now,
    input  wire         mrdc, mwtc, iorc, iowc, inta, xack, lock, inh1, inh2, bhen,
    input  wire [23:0]  adr,
    input  wire [15:0]  dat,
    output wire [4:0]   stuck,        // MRDC/ = bit 0 ... INTA/ = bit 4
    output reg          valid = 1'b0,
    output reg  [127:0] rec = 128'd0
);
    localparam [2:0] C_MANY = 3'd5;  // more than one command in the same cycle
    localparam integer SW = $clog2(STUCK + 1);
    wire [4:0] low = {inta, iowc, iorc, mwtc, mrdc};

    genvar g;
    generate for (g = 0; g < 5; g = g + 1) begin : held
        reg [SW-1:0] n = {SW{1'b0}};
        reg          s = 1'b0;
        always @(posedge clk) begin
            if (rst || !low[g]) begin
                n <= {SW{1'b0}};
                s <= 1'b0;
            end else if (n != STUCK)
                n <= n + 1'b1;
            else
                s <= 1'b1;
        end
        assign stuck[g] = s;
    end endgenerate
    reg  [4:0] stuck_d = 5'd0;
    always @(posedge clk) stuck_d <= stuck;
    wire       newly = |(stuck & ~stuck_d);  // a line has just been found stuck: drop the cycle it held open

    wire [4:0] cmd = low & ~stuck;
    wire       any = |cmd;

    reg        act = 1'b0, wait_rel = 1'b0;
    reg [4:0]  seen = 5'd0;
    reg [31:0] t0 = 32'd0;
    reg [15:0] w = 16'd0, xd = 16'd0;
    reg        xs = 1'b0;   // XACK/ seen
    reg [1:0]  xn = 2'd0;   // samples with XACK/ low, up to 2
    reg        wr = 1'b0;   // a write
    reg [23:0] a = 24'd0;
    reg [15:0] d = 16'd0;
    reg        bh = 1'b0, lk = 1'b0, i1 = 1'b0, i2 = 1'b0, achg = 1'b0, dchg = 1'b0;
    reg [7:0]  rel = 8'd0;

    // Whether the address and data changed between the last two samples, both in the command: a clock late, for
    // timing, so the last pair is taken in at the end
    reg [23:0] adr_p = 24'd0;
    reg [15:0] dat_p = 16'd0;
    reg        ane = 1'b0, dne = 1'b0, pair = 1'b0;
    always @(posedge clk) begin
        adr_p <= adr;
        dat_p <= dat;
        ane <= adr != adr_p;
        dne <= dat != dat_p;
        pair <= any && act;
    end
    wire achg_now = achg || pair && ane, dchg_now = dchg || pair && dne && wr;

    function [2:0] code(input [4:0] c);
        case (c)
            5'b00001: code = 3'd0;  // MRDC/
            5'b00010: code = 3'd1;  // MWTC/
            5'b00100: code = 3'd2;  // IORC/
            5'b01000: code = 3'd3;  // IOWC/
            5'b10000: code = 3'd4;  // INTA/
            default:  code = C_MANY;
        endcase
    endfunction

    always @(posedge clk) begin
        valid <= 1'b0;
        if (rst) begin
            act <= 1'b0;
            wait_rel <= 1'b0;
        end else begin
            if (wait_rel) begin
                if (!xack || rel == 8'hFF || (any && !act)) begin
                    wait_rel <= 1'b0;
                    valid <= 1'b1;
                    rec[120:113] <= rel;
                end else
                    rel <= rel + 8'd1;
            end

            if (newly)
                act <= 1'b0;
            else if (any) begin
                a <= adr;
                bh <= bhen;
                if (!act || mwtc || iowc || xn != 2'd2) d <= dat;
                if (!act) xn <= {1'b0, xack};
                else if (xack && xn != 2'd2) xn <= xn + 2'd1;
                if (!act) begin
                    act <= 1'b1;
                    seen <= cmd;
                    t0 <= now;
                    w <= 16'd1;
                    xs <= xack;
                    xd <= 16'd0;
                    wr <= mwtc || iowc;
                    lk <= lock; i1 <= inh1; i2 <= inh2;
                    achg <= 1'b0; dchg <= 1'b0;
                end else begin
                    seen <= seen | cmd;
                    if (w != 16'hFFFF) w <= w + 16'd1;
                    if (!xs && xack) begin
                        xs <= 1'b1;
                        xd <= w;
                    end
                    lk <= lk || lock; i1 <= i1 || inh1; i2 <= i2 || inh2;
                    achg <= achg_now;
                    dchg <= dchg_now;
                end
            end else if (act) begin
                act <= 1'b0;
                rec <= {4'd0, dchg_now, achg_now, !xs, 8'd0, w, xs ? xd : 16'd0, d, i2, i1, lk, bh, a, code(seen), t0, 2'd0};
                if (xs && xack) begin
                    wait_rel <= 1'b1;
                    rel <= 8'd1;
                end else
                    valid <= 1'b1;
            end
        end
    end
endmodule

`default_nettype wire
