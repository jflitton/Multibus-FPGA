// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The host link (docs/gateware.md, Host link): commands from the iCELink's serial port, a reply to each.
//
// A command is a byte, its arguments (a fixed number of bytes for each, little-endian), then the CRC-32 of both
// (zlib's, little-endian). A reply is the command byte, a status byte, the payload's length in bytes (2,
// little-endian), the payload, then the CRC-32 of all of those. Every reply is gathered in a block RAM first (1024
// words, 4 KB) and then sent, so it's a snapshot: a statistics readout's words are read on consecutive clocks.
//
// A command that stops for 64 byte times is dropped without a reply. One with an unknown first byte is answered
// once the line has been quiet that long, so the bytes after it aren't taken for commands. Bytes arriving while a
// command runs or its reply goes out are dropped: the host waits for each reply before sending again.
//
// Commands (analyzer.py has the same table):
//   's' status                     NS words (analyzer_top.v has them)
//   't' stats    addr 2, count 2   count words of stats.v from addr; up to 1024
//   'c' clear                      the statistics
//   'r' read     block 4, count 2  count trace records from that block, round the ring; up to 256
//   'a' arm      48 bytes          stops the trace if it's running, waits for it to drain, takes the filter and
//                                  trigger (filter.v has the bytes) and arms
//   'x' stop                       the trace
//   'm' memtest  blocks 4          resets the trace, re-initialises the SDRAM and runs memtest.v over that many
//                                  blocks (0: all); the status shows when it's done
//   'p' phase                      the SDRAM's clock one step (7.5°) later (pll.v)
// Status: 0 done, 1 CRC wrong, 2 unknown command, 3 the memory test has the SDRAM, 4 count too large.

`default_nettype none

module link #(
    parameter integer DIV  = 100,         // clocks a bit
    parameter integer AW   = 21,
    parameter integer NS   = 22,          // status words
    parameter [383:0] CFG0 = 384'd0       // the filter and trigger until the first ARM
) (
    input  wire             clk,
    input  wire             rst,
    input  wire             rx,
    output wire             tx,

    input  wire [32*NS-1:0] status,
    output reg  [383:0]     cfg = CFG0,

    input  wire [1:0]       cap_state,
    input  wire             cap_drained,
    output reg              cap_arm = 1'b0,
    output reg              cap_stop = 1'b0,

    output reg  [10:0]      st_raddr = 11'd0,
    input  wire [31:0]      st_rdata,      // three clocks after st_raddr
    output reg              st_clear = 1'b0,

    input  wire             sd_free,       // the SDRAM is the trace's and the link's
    output reg              req_valid = 1'b0,
    input  wire             req_ready,
    output reg  [AW-1:0]    req_addr = 0,
    input  wire             rd_valid,
    input  wire [127:0]     rd_data,

    output reg              mt_go = 1'b0,
    output reg  [31:0]      mt_blocks = 32'd0,
    output reg              phase_step = 1'b0,
    output reg  [5:0]       phase = 6'd0   // steps taken, 0-47
);
    localparam integer IDLE = 640 * DIV;  // 64 byte times
    localparam [3:0] S_CMD = 4'd0, S_ARG = 4'd1, S_SKIP = 4'd2, S_EXEC = 4'd3, S_STATUS = 4'd4, S_STATS = 4'd5,
                     S_READ = 4'd6, S_ARM = 4'd7, S_ARM2 = 4'd8, S_PHASE = 4'd9, S_HDR = 4'd10, S_PAY = 4'd11,
                     S_CRC = 4'd12, S_CHECK = 4'd13;
    localparam [7:0] R_OK = 8'd0, R_CRC = 8'd1, R_UNKNOWN = 8'd2, R_BUSY = 8'd3, R_COUNT = 8'd4;

    function [5:0] arglen(input [7:0] c);
        case (c)
            "s", "c", "x", "p": arglen = 6'd0;
            "t", "m":           arglen = 6'd4;
            "r":                arglen = 6'd6;
            "a":                arglen = 6'd48;
            default:            arglen = 6'd63;
        endcase
    endfunction

    function [31:0] crc8(input [31:0] c, input [7:0] d);  // CRC-32, reflected, one byte
        integer i;
        begin
            crc8 = c;
            for (i = 0; i < 8; i = i + 1)
                crc8 = (crc8 >> 1) ^ ((crc8[0] ^ d[i]) ? 32'hEDB88320 : 32'd0);
        end
    endfunction

    // Serial port
    wire       rx_v;
    wire [7:0] rx_d;
    reg        go = 1'b0;
    reg  [7:0] tb = 8'd0;
    wire       tx_ready;
    uart_rx #(.DIV(DIV)) ur (.clk(clk), .rx(rx), .valid(rx_v), .data(rx_d), .ferr());
    uart_tx #(.DIV(DIV)) ut (.clk(clk), .go(go), .data(tb), .ready(tx_ready), .tx(tx));

    // The reply's block RAM
    reg  [31:0] mem [0:1023];
    reg         bw = 1'b0;
    reg  [9:0]  bwa = 10'd0, bra = 10'd0;
    reg  [31:0] bwd = 32'd0, brd = 32'd0, brd2 = 32'd0;  // a register after the RAM's: its output is slow
    always @(posedge clk) begin
        if (bw) mem[bwa] <= bwd;
        brd <= mem[bra];
        brd2 <= brd;
    end

    reg  [3:0]   st = S_CMD;
    reg  [7:0]   cmd = 8'd0, rstat = 8'd0;
    reg  [5:0]   n = 6'd0, alen = 6'd0;
    reg  [383:0] args = 384'd0;
    reg  [31:0]  crc = 32'd0, rcrc = 32'd0;
    reg  [19:0]  quiet = 20'd0;
    reg  [15:0]  rlen = 16'd0;
    reg  [10:0]  fi = 11'd0, fw = 11'd0;   // status words written; words written
    reg  [10:0]  ask = 11'd0, left = 11'd0;  // stats words or blocks still to ask for; words still to write
    reg          crc_bad = 1'b0, too_big = 1'b0;
    reg  [2:0]   sp = 3'd0;                // stats words on their way
    reg  [127:0] rb = 128'd0;              // a block back from the SDRAM
    reg  [2:0]   rq = 3'd0;                // its words still to write
    reg  [1:0]   wc = 2'd0, hi = 2'd0;
    reg  [7:0]   nb = 8'd0;                // the next byte out, registered
    reg  [2:0]   wt = 3'd0;                // clocks until nb is the next byte's
    reg  [12:0]  j = 13'd0;
    wire         idle = quiet == IDLE;
    wire         recording = cap_state == 2'd1 || cap_state == 2'd2;
    wire [12:0]  j1 = j + 13'd1;
    wire         send = tx_ready && !go && wt == 3'd0;

    task reply(input [7:0] status_byte, input [15:0] len);
        begin
            rstat <= status_byte;
            rlen <= len;
            hi <= 2'd0;
            j <= 13'd0;
            bra <= 10'd0;
            crc <= 32'hFFFF_FFFF;
            wt <= 3'd4;
            st <= S_HDR;
        end
    endtask

    always @(posedge clk) begin
        bw <= 1'b0;
        go <= 1'b0;
        cap_arm <= 1'b0;
        cap_stop <= 1'b0;
        st_clear <= 1'b0;
        mt_go <= 1'b0;
        if (rx_v) quiet <= 20'd0;
        else if (!idle) quiet <= quiet + 20'd1;
        if (wt != 3'd0) wt <= wt - 3'd1;
        nb <= st == S_HDR ? (hi == 2'd0 ? cmd : hi == 2'd1 ? rstat : hi == 2'd2 ? rlen[7:0] : rlen[15:8]) :
              st == S_PAY ? brd2[8*j[1:0] +: 8] : ~crc[7:0];

        case (st)
            // ---- the command ----
            S_CMD:
                if (rx_v) begin
                    cmd <= rx_d;
                    crc <= crc8(32'hFFFF_FFFF, rx_d);
                    n <= 6'd0;
                    alen <= arglen(rx_d);
                    st <= (arglen(rx_d) == 6'd63) ? S_SKIP : S_ARG;
                end
            S_ARG:
                if (rx_v) begin
                    if (n < alen) begin
                        args[8*n +: 8] <= rx_d;
                        crc <= crc8(crc, rx_d);
                    end else
                        rcrc <= {rx_d, rcrc[31:8]};
                    n <= n + 6'd1;
                    if (n == alen + 6'd3) st <= S_CHECK;
                end else if (idle)
                    st <= S_CMD;
            S_SKIP:
                if (idle) reply(R_UNKNOWN, 16'd0);
            S_CHECK: begin  // a clock to compare, for timing
                crc_bad <= ~crc != rcrc;
                too_big <= (cmd == "t") ? args[31:16] > 16'd1024 : args[47:32] > 16'd256;
                st <= S_EXEC;
            end
            S_EXEC:
                if (crc_bad)
                    reply(R_CRC, 16'd0);
                else case (cmd)
                    "s": begin fi <= 11'd0; st <= S_STATUS; end
                    "t": if (too_big) reply(R_COUNT, 16'd0);
                         else begin
                             st_raddr <= args[10:0]; ask <= args[26:16]; left <= args[26:16]; fw <= 11'd0;
                             sp <= 3'd0; st <= S_STATS;
                         end
                    "c": begin st_clear <= 1'b1; reply(R_OK, 16'd0); end
                    "r": if (!sd_free) reply(R_BUSY, 16'd0);
                         else if (too_big) reply(R_COUNT, 16'd0);
                         else begin
                             req_addr <= args[AW-1:0]; ask <= args[42:32]; left <= {args[40:32], 2'b00};
                             req_valid <= args[42:32] != 11'd0; fw <= 11'd0; rq <= 3'd0;
                             st <= S_READ;
                         end
                    "a": if (!sd_free) reply(R_BUSY, 16'd0);
                         else begin cap_stop <= recording; st <= S_ARM; end
                    "x": begin cap_stop <= 1'b1; reply(R_OK, 16'd0); end
                    "m": if (!sd_free) reply(R_BUSY, 16'd0);
                         else begin mt_go <= 1'b1; mt_blocks <= args[31:0]; reply(R_OK, 16'd0); end
                    default: begin phase_step <= 1'b1; wc <= 2'd2; st <= S_PHASE; end  // "p"
                endcase

            // ---- what the reply holds ----
            S_STATUS: begin
                bw <= 1'b1;
                bwa <= fi[9:0];
                bwd <= status[32*fi +: 32];
                fi <= fi + 11'd1;
                if (fi == NS - 1) reply(R_OK, 4 * NS);
            end
            S_STATS: begin  // st_raddr's word is read from each clock that ask isn't 0; st_rdata has it 3 later
                if (ask != 11'd0) begin
                    st_raddr <= st_raddr + 11'd1;
                    ask <= ask - 11'd1;
                end
                sp <= {sp[1:0], ask != 11'd0};
                if (sp[2]) begin
                    bw <= 1'b1;
                    bwa <= fw[9:0];
                    bwd <= st_rdata;
                    fw <= fw + 11'd1;
                    left <= left - 11'd1;
                end
                if (left == 11'd0) reply(R_OK, {args[29:16], 2'b00});
            end
            S_READ: begin
                if (req_valid && req_ready) begin  // a register, so the SDRAM port's mux starts from one
                    req_addr <= req_addr + 1'b1;
                    ask <= ask - 11'd1;
                    if (ask == 11'd1) req_valid <= 1'b0;
                end
                if (rd_valid) begin
                    rb <= rd_data;
                    rq <= 3'd4;
                end else if (rq != 3'd0) begin
                    bw <= 1'b1;
                    bwa <= fw[9:0];
                    bwd <= rb[31:0];
                    rb <= {32'd0, rb[127:32]};
                    rq <= rq - 3'd1;
                    fw <= fw + 11'd1;
                    left <= left - 11'd1;
                end
                if (left == 11'd0) reply(R_OK, {args[43:32], 4'b0000});
            end
            S_ARM:  // stopped and drained: the new filter and trigger, three clocks for them to reach the trace, arm
                if (!recording && cap_drained) begin
                    cfg <= args;
                    wc <= 2'd3;
                    st <= S_ARM2;
                end
            S_ARM2:
                if (wc != 2'd0) wc <= wc - 2'd1;
                else begin
                    cap_arm <= 1'b1;
                    reply(R_OK, 16'd0);
                end
            S_PHASE:  // PHASESTEP high three clocks, low three, then the reply
                if (wc != 2'd0) wc <= wc - 2'd1;
                else if (phase_step) begin
                    phase_step <= 1'b0;
                    phase <= (phase == 6'd47) ? 6'd0 : phase + 6'd1;
                    wc <= 2'd2;
                end else
                    reply(R_OK, 16'd0);

            // ---- the reply ----
            S_HDR:
                if (send) begin
                    go <= 1'b1;
                    tb <= nb;
                    crc <= crc8(crc, nb);
                    wt <= 3'd4;
                    hi <= hi + 2'd1;
                    if (hi == 2'd3) st <= (rlen == 16'd0) ? S_CRC : S_PAY;
                end
            S_PAY:
                if (send) begin
                    go <= 1'b1;
                    tb <= nb;
                    crc <= crc8(crc, nb);
                    wt <= 3'd4;
                    j <= j1;
                    bra <= j1[11:2];
                    if (j1 == rlen[12:0]) st <= S_CRC;
                end
            S_CRC:
                if (send) begin
                    go <= 1'b1;
                    tb <= nb;
                    crc <= {8'h00, crc[31:8]};
                    wt <= 3'd4;
                    hi <= hi + 2'd1;
                    if (hi == 2'd3) st <= S_CMD;
                end
            default: st <= S_CMD;
        endcase

        if (rst) begin
            st <= S_CMD;
            req_valid <= 1'b0;
            cfg <= CFG0;
            phase_step <= 1'b0;
        end
    end
endmodule

`default_nettype wire
