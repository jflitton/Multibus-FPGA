// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The trace (docs/gateware.md, Trigger, filter, buffer): cycle and event records and markers, through a FIFO of 1024
// records in block RAM, into the SDRAM ring.
//
// Armed, it takes records; at the trigger it keeps `post` more, then stops. Each source has one record waiting; a
// record that finds its source's still waiting is lost, which happens only once the FIFO is full. Markers are never
// lost: they wait for room. The ring starts at block 0 at each arm and wraps. `rst` forgets the ring too (the memory
// test from the host writes over it).
//
// Markers: [1:0] 2  [33:2] time  [35:34] type  [51:36] epoch (wraps of the time so far)  [83:52] count
//   type 0, the start (armed); 1, the time wrapped to 0; 2, the trigger; 3, records lost (count) since the last such
//   marker, the first at `time`.
//
// For timing, the choice of what goes in the FIFO is registered on its way in, the FIFO counts as full a few
// records early, and a register follows the block RAM's output.

`default_nettype none

module capture #(
    parameter integer AW = 21  // ring blocks, 2^AW
) (
    input  wire          clk,
    input  wire          rst,
    output reg  [31:0]   now = 32'd0,
    output reg  [15:0]   epoch = 16'd0,

    input  wire          arm,      // from idle or stopped, once the FIFO is empty
    input  wire          trig,     // while armed
    input  wire          stop,
    input  wire [AW:0]   post,     // records kept after the trigger
    output reg  [1:0]    state = 2'd0,
    output reg           drained = 1'b1,  // everything taken has gone to the SDRAM port
    output reg  [AW-1:0] wp = 0,   // the next block written
    output reg           wrapped = 1'b0,
    output reg  [31:0]   lost = 32'd0,

    input  wire          cy_valid,
    input  wire [127:0]  cy_rec,
    input  wire          ev_valid,
    input  wire [127:0]  ev_rec,

    output wire          req_valid,
    input  wire          req_ready,
    output wire [AW-1:0] req_addr,
    output wire [127:0]  req_wdata
);
    localparam [1:0] S_IDLE = 2'd0, S_ARMED = 2'd1, S_TRIG = 2'd2, S_STOP = 2'd3;
    localparam [1:0] M_START = 2'd0, M_WRAP = 2'd1, M_TRIG = 2'd2, M_LOST = 2'd3;

    // FIFO
    reg  [127:0] mem [0:1023];
    reg  [10:0]  fw = 11'd0, fr = 11'd0;
    reg          room = 1'b0;   // it can take another record this clock
    reg          we = 1'b0;
    reg  [127:0] wd = 128'd0;
    wire         empty = fw == fr;
    reg          v1 = 1'b0, v2 = 1'b0;   // the block RAM's output holds a record; the register after it does
    reg  [127:0] od = 128'd0, ob = 128'd0;
    wire         pop = req_valid && req_ready;
    wire         move = v1 && (!v2 || pop);
    wire         rd = !empty && (!v1 || move);
    assign req_valid = v2;
    assign req_addr = wp;
    assign req_wdata = ob;

    always @(posedge clk) begin
        if (we) mem[fw[9:0]] <= wd;
        if (rd) od <= mem[fr[9:0]];
        if (move) ob <= od;
    end

    // What waits
    reg          cy_h = 1'b0, ev_h = 1'b0;
    reg  [127:0] cy_r = 128'd0, ev_r = 128'd0;
    reg          mk_start = 1'b0, mk_wrap = 1'b0, mk_trig = 1'b0, mk_lost = 1'b0;
    reg  [31:0]  t_start = 32'd0, t_trig = 32'd0, lost_n = 32'd0, t_lost = 32'd0;
    reg  [AW:0]  cnt = 0;
    reg          more = 1'b0;   // cnt != 0
    reg  [1:0]   drops = 2'd0;  // records lost last clock

    function [127:0] marker(input [1:0] kind, input [31:0] t, input [15:0] ep, input [31:0] n);
        marker = {44'd0, n, ep, kind, t, 2'd2};
    endfunction

    wire recording = state == S_ARMED || state == S_TRIG;
    wire can = recording && room && (state == S_ARMED || mk_trig || more);
    // The next marker is made a clock ahead, so the FIFO's input is a choice of three registers; markers go at most
    // every other clock.
    reg          mw_v = 1'b0;
    reg  [1:0]   mw_k = 2'd0;
    reg  [127:0] mw = 128'd0;
    reg  [31:0]  mw_n = 32'd0;  // a lost marker's count
    wire w_mk = can && mw_v;
    wire w_ev = can && !mw_v && ev_h;
    wire w_cy = can && !mw_v && !ev_h && cy_h;
    wire w_start = w_mk && mw_k == M_START, w_trig = w_mk && mw_k == M_TRIG;
    wire w_wrap  = w_mk && mw_k == M_WRAP,  w_lost = w_mk && mw_k == M_LOST;
    wire ev_drop = recording && ev_valid && ev_h && !w_ev;
    wire cy_drop = recording && cy_valid && cy_h && !w_cy;

    always @(posedge clk) begin
        now <= now + 32'd1;
        if (now == 32'hFFFF_FFFF) begin
            epoch <= epoch + 16'd1;
            if (recording) mk_wrap <= 1'b1;
        end

        // In
        we <= w_mk || w_ev || w_cy;
        wd <= w_mk ? mw : w_ev ? ev_r : cy_r;
        mw_v <= !w_mk && (mk_start || mk_trig || mk_wrap || mk_lost);
        mw_n <= lost_n;
        if (mk_start) begin
            mw <= marker(M_START, t_start, epoch, 32'd0); mw_k <= M_START;
        end else if (mk_trig) begin
            mw <= marker(M_TRIG, t_trig, epoch, 32'd0); mw_k <= M_TRIG;
        end else if (mk_wrap) begin
            mw <= marker(M_WRAP, 32'd0, epoch, 32'd0); mw_k <= M_WRAP;
        end else begin
            mw <= marker(M_LOST, t_lost, epoch, lost_n); mw_k <= M_LOST;
        end
        if (we) fw <= fw + 11'd1;
        drained <= empty && !v1 && !v2 && !we && !w_mk && !w_ev && !w_cy;
        room <= (fw - fr) < 11'd1020;

        // Out to the SDRAM
        if (rd) fr <= fr + 11'd1;
        if (rd) v1 <= 1'b1;
        else if (move) v1 <= 1'b0;
        if (move) v2 <= 1'b1;
        else if (pop) v2 <= 1'b0;
        if (pop) begin
            wp <= wp + 1'b1;
            if (&wp) wrapped <= 1'b1;
        end

        if (w_start) mk_start <= 1'b0;
        if (w_trig) mk_trig <= 1'b0;
        if (w_wrap) mk_wrap <= 1'b0;
        if (state == S_TRIG && (w_wrap || w_lost || w_ev || w_cy)) begin
            cnt <= cnt - 1'b1;
            more <= cnt != 1;
        end

        if (ev_valid && recording && !ev_drop) begin
            ev_h <= 1'b1;
            ev_r <= ev_rec;
        end else if (w_ev)
            ev_h <= 1'b0;
        if (cy_valid && recording && !cy_drop) begin
            cy_h <= 1'b1;
            cy_r <= cy_rec;
        end else if (w_cy)
            cy_h <= 1'b0;

        // Lost records count a clock late
        drops <= {1'b0, ev_drop} + {1'b0, cy_drop};
        if (drops != 2'd0) lost <= lost + drops;
        if (w_lost) begin  // what was lost since the marker was made stays for the next
            lost_n <= lost_n - mw_n + drops;
            mk_lost <= lost_n != mw_n || drops != 2'd0;
            t_lost <= now;
        end else if (drops != 2'd0) begin
            lost_n <= lost_n + drops;
            mk_lost <= 1'b1;
            if (!mk_lost) t_lost <= now;
        end

        case (state)
            S_IDLE, S_STOP:
                if (arm && drained) begin
                    state <= S_ARMED;
                    mk_start <= 1'b1; mk_trig <= 1'b0; mk_wrap <= 1'b0; mk_lost <= 1'b0; mw_v <= 1'b0;
                    t_start <= now;
                    lost_n <= 32'd0; lost <= 32'd0;
                    cy_h <= 1'b0; ev_h <= 1'b0;
                    wp <= 0; wrapped <= 1'b0;
                end
            S_ARMED:
                if (stop)
                    state <= S_STOP;
                else if (trig) begin
                    state <= S_TRIG;
                    mk_trig <= 1'b1;
                    t_trig <= now;
                    cnt <= post;
                    more <= post != 0;
                end
            S_TRIG:
                if (stop || (!mk_trig && !more))
                    state <= S_STOP;
        endcase

        if (rst) begin
            state <= S_IDLE;
            fw <= 11'd0; fr <= 11'd0; v1 <= 1'b0; v2 <= 1'b0; we <= 1'b0;
            mk_start <= 1'b0; mk_trig <= 1'b0; mk_wrap <= 1'b0; mk_lost <= 1'b0; mw_v <= 1'b0;
            cy_h <= 1'b0; ev_h <= 1'b0; lost_n <= 32'd0;
            wp <= 0; wrapped <= 1'b0; lost <= 32'd0;
        end
    end
endmodule

`default_nettype wire
