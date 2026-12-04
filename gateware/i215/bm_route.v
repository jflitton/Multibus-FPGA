// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The 215's transfers (i215_ctl.v's bm_ port), each to the bus (mb_master.v) or, on a page the CSU role maps
// (csu.v), to the CSU straight, with no bus cycle. A word at an odd address goes as two bytes, low byte first, each
// routed by its own page, so a buffer running from the CSU's 30000-3FFFF into the SPU's 40000 splits right.
// The same handshake on every side: `req` a level held with the fields until a one-clock `ack`. A transfer's address
// is registered a clock before it's routed, so the CSU's map lookup starts from a register (timing).

`default_nettype none

module bm_route (
    input  wire        clk,
    input  wire        stop,
    // i215_ctl.v
    input  wire        req,
    input  wire        wr,
    input  wire        wide,
    input  wire [19:0] addr,
    input  wire [15:0] wdata,
    input  wire        hold,
    output reg         ack = 1'b0,
    output reg  [15:0] rdata = 16'd0,
    output reg         cycling = 1'b0,  // a clock late (timing): i215_ctl.v reads it only when idle, to start
    // mb_master.v
    output wire        b_req,
    output wire        b_wr,
    output wire        b_wide,
    output wire [19:0] b_addr,
    output wire [15:0] b_wdata,
    output wire        b_hold,
    input  wire        b_ack,
    input  wire [15:0] b_rdata,
    input  wire        b_cycling,
    // csu.v
    output wire [19:0] c_addr,
    input  wire        c_hit,
    output wire        c_req,
    output wire        c_wr,
    output wire        c_wide,
    output wire [15:0] c_wdata,
    input  wire        c_ack,
    input  wire [15:0] c_rdata
);
    wire        split = wide && addr[0];
    reg         ph = 1'b0;     // a split word's second byte
    reg         dec = 1'b0;    // pa set: route it
    reg         run = 1'b0;    // a transfer out
    reg         to_csu = 1'b0;
    reg  [7:0]  lo = 8'd0;     // a split read's first byte
    reg  [19:0] pa = 20'd0;    // the transfer's (or byte's) address
    wire [15:0] pd = split ? {8'd0, ph ? wdata[15:8] : wdata[7:0]} : wdata;
    wire        done = to_csu ? c_ack : b_ack;
    wire [15:0] got = to_csu ? c_rdata : b_rdata;

    assign c_addr = pa;
    assign {c_wr, c_wide, c_wdata} = {wr, wide && !split, pd};
    assign {b_wr, b_wide, b_addr, b_wdata} = {wr, wide && !split, pa, pd};
    assign c_req = run && to_csu;
    assign b_req = run && !to_csu;
    assign b_hold = hold;

    always @(posedge clk) begin
        ack <= 1'b0;
        cycling <= b_cycling || run || ph || dec;
        if (stop) begin
            run <= 1'b0; ph <= 1'b0; dec <= 1'b0;
        end else if (dec) begin
            dec <= 1'b0; run <= 1'b1; to_csu <= c_hit;
        end else if (!run) begin
            if (req && !ack) begin pa <= addr + {19'd0, ph}; dec <= 1'b1; end
        end else if (done) begin
            run <= 1'b0;
            if (split && !ph) begin
                ph <= 1'b1; lo <= got[7:0];
            end else begin
                ph <= 1'b0; ack <= 1'b1; rdata <= split ? {got[7:0], lo} : got;
            end
        end
    end
endmodule

`default_nettype wire
