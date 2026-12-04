// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// Statistics (docs/gateware.md, Statistics): always running, cleared only by `clear`. Read by word address: `rdata`
// holds the word from the third clock edge after `raddr` changes, one a clock. Addresses 0x000-0x0FF are counts,
// times and extremes (the map is at the read port, below; analyzer.py decodes it); from 0x400, a histogram count is
// two words, the low 32 bits and the high 4.
//
// Counts, times and extremes are registers. The histograms are 36-bit counts in block RAM, one RAM each (histo,
// below): XACK/ delays, and BUSY/'s, CBRQ/'s and BPRN/'s edges. Each takes a count every three clocks with one more
// waiting, enough for a line changing every 30 ns, which the spec's timing doesn't come near; one more than that is
// counted in `missed`. A clear sweeps them, 256 clocks, dropping counts meanwhile.
//
// BCLK/ and CCLK/: periods from falling edge to falling edge in 5 ns samples (CCLK/'s are 10 ns apart, so its count in
// twos), the low ones among them, totalled over 2^WIN periods; each total is kept until the next, and `windows`
// counts them. The shortest and longest single period are since the clear.

`default_nettype none

module stats #(
    parameter integer WIN = 20  // BCLK/ and CCLK/ totals over 2^WIN periods
) (
    input  wire         clk,
    input  wire         rst,        // and while the card isn't ready
    input  wire         clear,

    input  wire [1:0]   bclk,       // bus_in.v's 5 ns samples, 1 = low
    input  wire         cclk,
    input  wire [2:0]   lvl,        // arb.v: {bprn, cbrq, busy}, filtered
    input  wire [2:0]   moved, half,
    input  wire [15:0]  p0, p1,
    input  wire         init,       // filtered
    input  wire         init_held,  // the card holds INIT/
    input  wire [12:0]  glitch,     // bus_in.v's 10, then arb.v's 3
    input  wire         cy_valid,
    input  wire [127:0] cy_rec,
    input  wire [31:0]  lost,

    input  wire [10:0]  raddr,
    output reg  [31:0]  rdata = 32'd0
);
    function [4:0] bin(input [15:0] pos);  // 5 ns bins, the last for 155 ns and on
        bin = (pos > 16'd31) ? 5'd31 : pos[4:0];
    endfunction

    function [4:0] log2bin(input [15:0] v);  // 0, 1, 2-3, 4-7, ... 32768-65535: bins 0-16
        integer b;
        begin
            log2bin = 5'd0;
            for (b = 0; b < 16; b = b + 1)
                if (v[b]) log2bin = b + 1;
        end
    endfunction

    // ---- cycles, from their records -------------------------------------------------------------------------------
    reg         cv = 1'b0;
    reg  [2:0]  cc = 3'd0;
    reg  [5:0]  c1 = 6'd0;          // the command, one-hot
    reg  [15:0] cxd = 16'd0, cw = 16'd0;
    reg  [7:0]  crel = 8'd0;
    reg         cnox = 1'b0, cflag = 1'b0, clock_ = 1'b0, cinh1 = 1'b0, cinh2 = 1'b0;
    reg  [287:0] n_cmd = 288'd0;    // six 48-bit counts
    reg  [31:0] n_xack [0:4];
    reg  [15:0] xmin [0:4], xmax [0:4];
    reg  [47:0] xsum [0:4];
    reg  [31:0] n_nox = 32'd0, n_flag = 32'd0, n_lock = 32'd0, n_inh1 = 32'd0, n_inh2 = 32'd0;
    reg  [7:0]  rel_min = 8'hFF, rel_max = 8'd0;
    reg  [15:0] cmph_min = 16'hFFFF, cmph_max = 16'd0;
    wire [15:0] cmph = cw - cxd;    // XACK/ to the command's end

    // ---- histograms: XACK/ delays at {command, bin}; each line's edges at {released, bin} ----------------------
    wire        xnew = cv && cc < 3'd5 && !cnox;
    wire [2:0]  eb = {moved[2] && half[2], moved[1] && half[1], moved[0] && half[0]};
    wire [3:0]  hmiss;
    wire [35:0] hr_x, hr_0, hr_1, hr_2;
    histo #(.AW(8)) hx (.clk(clk), .clear(rst || clear), .add(xnew), .idx({cc, log2bin(cxd)}), .missed(hmiss[3]),
                        .raddr(raddr[8:1]), .rdata(hr_x));
    histo #(.AW(6)) h0 (.clk(clk), .clear(rst || clear), .add(moved[0]), .idx({!lvl[0], bin(eb[0] ? p1 : p0)}),
                        .missed(hmiss[0]), .raddr(raddr[6:1]), .rdata(hr_0));
    histo #(.AW(6)) h1 (.clk(clk), .clear(rst || clear), .add(moved[1]), .idx({!lvl[1], bin(eb[1] ? p1 : p0)}),
                        .missed(hmiss[1]), .raddr(raddr[6:1]), .rdata(hr_1));
    histo #(.AW(6)) h2 (.clk(clk), .clear(rst || clear), .add(moved[2]), .idx({!lvl[2], bin(eb[2] ? p1 : p0)}),
                        .missed(hmiss[2]), .raddr(raddr[6:1]), .rdata(hr_2));
    reg  [31:0] missed = 32'd0;

    // ---- lines --------------------------------------------------------------------------------------------------
    reg  [47:0] t_all = 48'd0, t_busy = 48'd0, t_cbrq = 48'd0, t_bprn = 48'd0;
    reg  [31:0] n_glitch [0:12];
    reg         in_init = 1'b0, init_h = 1'b0, init_seen = 1'b0;  // INIT/ seen high since the clear
    reg  [31:0] init_w = 32'd0, init_n = 32'd0, init_nh = 32'd0, init_last = 32'd0;
    reg  [31:0] init_min = 32'hFFFF_FFFF, init_max = 32'd0;
    reg         init_last_h = 1'b0;

    wire [31:0] bclk_sum, bclk_low, bclk_win, cclk_sum, cclk_low, cclk_win;
    wire [15:0] bclk_min, bclk_max, cclk_min, cclk_max;
    clkmeter #(.WIN(WIN)) bm (.clk(clk), .rst(rst || clear), .s(bclk), .sum(bclk_sum), .low(bclk_low), .windows(bclk_win),
                 .pmin(bclk_min), .pmax(bclk_max));
    clkmeter #(.WIN(WIN)) cm (.clk(clk), .rst(rst || clear), .s({cclk, cclk}), .sum(cclk_sum), .low(cclk_low),
                 .windows(cclk_win), .pmin(cclk_min), .pmax(cclk_max));

    integer i;
    always @(posedge clk) begin
        if (hmiss != 4'd0) missed <= missed + hmiss[0] + hmiss[1] + hmiss[2] + hmiss[3];

        // Cycles
        cv <= cy_valid;
        cc <= cy_rec[36:34];
        for (i = 0; i < 6; i = i + 1) c1[i] <= cy_rec[36:34] == i;
        cxd <= cy_rec[96:81];
        cw <= cy_rec[112:97];
        crel <= cy_rec[120:113];
        cnox <= cy_rec[121];
        cflag <= cy_rec[122] || cy_rec[123];
        clock_ <= cy_rec[62];
        cinh1 <= cy_rec[63];
        cinh2 <= cy_rec[64];
        for (i = 0; i < 6; i = i + 1)
            if (cv && c1[i]) n_cmd[48*i +: 48] <= n_cmd[48*i +: 48] + 48'd1;
        for (i = 0; i < 5; i = i + 1)
            if (cv && c1[i] && !cnox) begin
                n_xack[i] <= n_xack[i] + 32'd1;
                xsum[i] <= xsum[i] + cxd;
                if (cxd < xmin[i]) xmin[i] <= cxd;
                if (cxd > xmax[i]) xmax[i] <= cxd;
            end
        if (cv) begin
            if (cnox) n_nox <= n_nox + 32'd1;
            if (cflag) n_flag <= n_flag + 32'd1;
            if (clock_) n_lock <= n_lock + 32'd1;
            if (cinh1) n_inh1 <= n_inh1 + 32'd1;
            if (cinh2) n_inh2 <= n_inh2 + 32'd1;
            if (cc < 3'd5 && !cnox) begin
                if (crel < rel_min) rel_min <= crel;
                if (crel > rel_max) rel_max <= crel;
                if (cmph < cmph_min) cmph_min <= cmph;
                if (cmph > cmph_max) cmph_max <= cmph;
            end
        end

        // Lines
        t_all <= t_all + 48'd1;
        if (lvl[0]) t_busy <= t_busy + 48'd1;
        if (lvl[1]) t_cbrq <= t_cbrq + 48'd1;
        if (lvl[2]) t_bprn <= t_bprn + 48'd1;
        for (i = 0; i < 13; i = i + 1)
            if (glitch[i] && n_glitch[i] != 32'hFFFF_FFFF) n_glitch[i] <= n_glitch[i] + 32'd1;
        if (!init) init_seen <= 1'b1;
        if (init && (in_init || init_seen)) begin
            if (!in_init) begin
                in_init <= 1'b1;
                init_w <= 32'd1;
                init_h <= init_held;
            end else begin
                if (init_w != 32'hFFFF_FFFF) init_w <= init_w + 32'd1;
                if (init_held) init_h <= 1'b1;
            end
        end else if (in_init) begin
            in_init <= 1'b0;
            init_n <= init_n + 32'd1;
            if (init_h) init_nh <= init_nh + 32'd1;
            init_last <= init_w;
            init_last_h <= init_h;
            if (init_w < init_min) init_min <= init_w;
            if (init_w > init_max) init_max <= init_w;
        end

        if (rst || clear) begin
            missed <= 32'd0;
            n_cmd <= 288'd0;
            for (i = 0; i < 5; i = i + 1) begin
                n_xack[i] <= 32'd0; xsum[i] <= 48'd0; xmin[i] <= 16'hFFFF; xmax[i] <= 16'd0;
            end
            n_nox <= 32'd0; n_flag <= 32'd0; n_lock <= 32'd0; n_inh1 <= 32'd0; n_inh2 <= 32'd0;
            rel_min <= 8'hFF; rel_max <= 8'd0; cmph_min <= 16'hFFFF; cmph_max <= 16'd0;
            t_all <= 48'd0; t_busy <= 48'd0; t_cbrq <= 48'd0; t_bprn <= 48'd0;
            for (i = 0; i < 13; i = i + 1) n_glitch[i] <= 32'd0;
            in_init <= 1'b0; init_seen <= 1'b0; init_n <= 32'd0; init_nh <= 32'd0; init_last <= 32'd0; init_last_h <= 1'b0;
            init_min <= 32'hFFFF_FFFF; init_max <= 32'd0;
        end
    end

    // ---- the read port: a register after each choice, rdata the word from the third clock edge after raddr ----
    reg  [31:0]  sva = 32'd0, svb = 32'd0, sv2 = 32'd0, gv = 32'd0;  // 0x00-0x0F, 0x10-0x1F, then one of them
    reg  [159:0] cg = 160'd0;   // one command's: count, with XACK/, longest and shortest, sum
    reg  [10:0]  ra1 = 11'd0, ra2 = 11'd0;
    reg  [31:0]  gv2 = 32'd0;
    reg  [159:0] cg2 = 160'd0;
    wire [35:0]  hr = !ra2[9] ? hr_x : ra2[8:7] == 2'd0 ? hr_0 : ra2[8:7] == 2'd1 ? hr_1 : hr_2;
    wire [4:0]   rk = raddr[7:3] - 5'd4;  // per command, 0x20 + 8 * command
    always @(posedge clk) begin
        ra1 <= raddr;
        ra2 <= ra1;
        sv2 <= ra1[4] ? svb : sva; gv2 <= gv; cg2 <= cg;
        case (rk[2:0])
            3'd0: cg <= {n_cmd[47:0], n_xack[0], xmax[0], xmin[0], xsum[0]};
            3'd1: cg <= {n_cmd[95:48], n_xack[1], xmax[1], xmin[1], xsum[1]};
            3'd2: cg <= {n_cmd[143:96], n_xack[2], xmax[2], xmin[2], xsum[2]};
            3'd3: cg <= {n_cmd[191:144], n_xack[3], xmax[3], xmin[3], xsum[3]};
            default: cg <= {n_cmd[239:192], n_xack[4], xmax[4], xmin[4], xsum[4]};
        endcase
        gv <= (raddr[3:0] < 4'd13) ? n_glitch[raddr[3:0]] : 32'd0;
        case (raddr[3:0])
            4'h0: sva <= t_all[31:0];       4'h1: sva <= {16'd0, t_all[47:32]};
            4'h2: sva <= t_busy[31:0];      4'h3: sva <= {16'd0, t_busy[47:32]};
            4'h4: sva <= t_cbrq[31:0];      4'h5: sva <= {16'd0, t_cbrq[47:32]};
            4'h6: sva <= t_bprn[31:0];      4'h7: sva <= {16'd0, t_bprn[47:32]};
            4'h8: sva <= bclk_sum;          4'h9: sva <= bclk_low;
            4'hA: sva <= {bclk_max, bclk_min}; 4'hB: sva <= bclk_win;
            4'hC: sva <= cclk_sum;          4'hD: sva <= cclk_low;
            4'hE: sva <= {cclk_max, cclk_min}; default: sva <= cclk_win;
        endcase
        case (raddr[3:0])
            4'h0: svb <= init_n;            4'h1: svb <= init_nh;
            4'h2: svb <= init_last;         4'h3: svb <= {31'd0, init_last_h};
            4'h4: svb <= init_min;          4'h5: svb <= init_max;
            4'h6: svb <= missed;            4'h7: svb <= lost;
            4'h8: svb <= {16'd0, rel_max, rel_min};
            4'h9: svb <= {cmph_max, cmph_min};
            4'hA: svb <= n_nox;             4'hB: svb <= n_flag;
            4'hC: svb <= n_lock;            4'hD: svb <= n_inh1;
            4'hE: svb <= n_inh2;            default: svb <= n_cmd[271:240];  // 0x1F: two commands at once
        endcase

        if (ra2[10])
            rdata <= ra2[0] ? {28'd0, hr[35:32]} : hr[31:0];
        else if (ra2[7:5] == 3'd0)
            rdata <= sv2;
        else if (ra2[7:4] == 4'h5)
            rdata <= gv2;
        else if (ra2[7:3] >= 5'd4 && ra2[7:3] < 5'd9)
            case (ra2[2:0])
                3'd0: rdata <= cg2[143:112];
                3'd1: rdata <= {16'd0, cg2[159:144]};
                3'd2: rdata <= cg2[111:80];
                3'd3: rdata <= cg2[79:48];
                3'd4: rdata <= cg2[31:0];
                3'd5: rdata <= {16'd0, cg2[47:32]};
                default: rdata <= 32'd0;
            endcase
        else
            rdata <= 32'd0;
    end
endmodule

// A clock's periods (stats.v): two samples a clock, 1 = low; a period starts at each falling edge.
module clkmeter #(
    parameter integer WIN = 20
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [1:0]  s,
    output reg  [31:0] sum = 32'd0,
    output reg  [31:0] low = 32'd0,
    output reg  [31:0] windows = 32'd0,
    output reg  [15:0] pmin = 16'hFFFF,
    output reg  [15:0] pmax = 16'd0
);
    reg        last = 1'b0, started = 1'b0;
    reg [15:0] n = 16'd0, nl = 16'd0;   // this period's samples, low ones
    reg [WIN-1:0] k = 0;
    reg [31:0] as = 32'd0, al = 32'd0;
    reg        done = 1'b0;             // a period ended last clock: d, dl
    reg [15:0] d = 16'd0, dl = 16'd0;
    wire       f0 = s[0] && !last, f1 = s[1] && !s[0];
    always @(posedge clk) begin
        last <= s[1];
        // The period that ends at a falling edge in this clock: the samples before it
        done <= (f0 || f1) && started;
        d <= f0 ? n : (n == 16'hFFFF ? n : n + 16'd1);
        dl <= nl;  // at a falling edge in the later sample, the earlier was high
        if (f0 || f1) begin
            n <= f0 ? 16'd2 : 16'd1;
            nl <= f0 ? {15'd0, 1'b1} + s[1] : 16'd1;
            started <= 1'b1;
        end else begin
            if (n < 16'hFFFE) n <= n + 16'd2;
            nl <= nl + s[0] + s[1];
        end
        // ... and into the totals
        if (done) begin
            if (d < pmin) pmin <= d;
            if (d > pmax) pmax <= d;
            as <= as + d;
            al <= al + dl;
            k <= k + 1'b1;
            if (&k) begin
                sum <= as + d;
                low <= al + dl;
                windows <= windows + 32'd1;
                as <= 32'd0;
                al <= 32'd0;
            end
        end
        if (rst) begin
            started <= 1'b0; done <= 1'b0; k <= 0; as <= 32'd0; al <= 32'd0;
            sum <= 32'd0; low <= 32'd0; windows <= 32'd0; pmin <= 16'hFFFF; pmax <= 16'd0;
        end
    end
endmodule

// One histogram: 36-bit counts in block RAM, a count added every three clocks (read, a register after the RAM,
// write back), with one more waiting; another arriving meanwhile replaces it, and `missed` pulses. A count saturates.
// `clear` sweeps it to zero, dropping counts meanwhile. The host's read port is separate, two clocks after `raddr`.
module histo #(
    parameter integer AW = 6
) (
    input  wire          clk,
    input  wire          clear,
    input  wire          add,
    input  wire [AW-1:0] idx,
    output reg           missed = 1'b0,
    input  wire [AW-1:0] raddr,
    output reg  [35:0]   rdata = 36'd0
);
    reg  [35:0]   mem [0:(1 << AW) - 1];
    reg           pend = 1'b0, sweep = 1'b1;
    reg  [AW-1:0] pi = 0, wi = 0, sw = 0;
    reg  [1:0]    st = 2'd0;    // 0 free, 1 read out, 2 write back
    reg  [35:0]   q = 36'd0, q1 = 36'd0, rq = 36'd0;
    wire          go = !sweep && st == 2'd0 && pend;

    always @(posedge clk) begin
        q <= mem[pi];
        q1 <= q;
        rq <= mem[raddr];
        rdata <= rq;
        if (sweep)
            mem[sw] <= 36'd0;
        else if (st == 2'd2 && q1 != {36{1'b1}})
            mem[wi] <= q1 + 36'd1;
    end

    always @(posedge clk) begin
        missed <= 1'b0;
        st <= go ? 2'd1 : (st == 2'd1) ? 2'd2 : 2'd0;
        if (go) begin
            wi <= pi;
            pend <= 1'b0;
        end
        if (add) begin
            if (pend && !go) missed <= 1'b1;
            pend <= !sweep;
            pi <= idx;
        end
        if (sweep) begin
            sw <= sw + 1'b1;
            if (&sw) sweep <= 1'b0;
        end
        if (clear) begin
            sweep <= 1'b1; sw <= 0; pend <= 1'b0; st <= 2'd0;
        end
    end
endmodule

`default_nettype wire
