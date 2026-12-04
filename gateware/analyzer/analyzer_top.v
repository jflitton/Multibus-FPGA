// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The bus analyzer (docs/gateware.md, Analyzer; requirements R1). Pins as in hardware/fpga-pins.csv and
// gateware/module-pins.csv.
//
// Clocks, the card's bring-up, the SDRAM and its test at power-up, the trace through the filter and trigger into
// the SDRAM ring, the statistics, the host link and the status LED. Once the memory test at power-up passes, the
// trace arms "at once" with the whole ring; from then on the host arms it.

module analyzer_top #(
    parameter integer SDRAM_COLS     = 512,    // the module's part: 512 (IS42S16160B) or 1024 (IS42S16320D)
    parameter integer SDRAM_INIT     = 20100,  // the bench shortens these five
    parameter integer MEMTEST_BLOCKS = 0,      // at power-up; 0 = all
    parameter integer CLK_WINDOW     = 20,     // BCLK/ and CCLK/ measured over 2^20 periods
    parameter integer UART_DIV       = 100,    // clocks a bit: 1 Mbaud
    parameter integer STUCK_CLOCKS   = 100000, // a command low this long is stuck (cycles.v): 1 ms
    parameter integer SDRAM_PHASE    = 35      // the SDRAM's clock after the system clock, 7.5° steps: 262.5°
) (
    // the module
    input  wire        CLK25,
    output wire        LED_R, LED_G, LED_B,   // lit when high (the schematic: anodes on the FPGA pins)
    output wire        UART_TX,
    input  wire        UART_RX,
    output wire        SDRAM_CLK, SDRAM_CKE, SDRAM_CS_N, SDRAM_RAS_N, SDRAM_CAS_N, SDRAM_WE_N,
    output wire [12:0] SDRAM_A,
    output wire [1:0]  SDRAM_BA, SDRAM_DQM,
    inout  wire [15:0] SDRAM_DQ,
    // the carrier
    input  wire [23:0] A,
    input  wire [15:0] D,
    input  wire        BHEN, LOCK, INTA, MRDC, MWTC, IORC, IOWC,
    input  wire        XACK_IN, BUSY_IN, BPRN_IN, BCLK_IN, CCLK_IN, INIT_IN, CBRQ_IN, INH1_IN, INH2_IN,
    output wire        BUF_OE_N, BREQ_N, DAT_DIR, REQ, BCLK_OUT, CCLK_OUT, BCLK_EN, CCLK_EN, MASTER,
    output wire        XACK_EN, BUSY_EN, CBRQ_EN, INH1_EN, INH2_EN, INIT_EN,
    output wire        SR_STB, SR_CLK, SR_DOUT,
    input  wire        SR_DIN,
    input  wire [30:0] EXP
);
    wire clk, clk_sdram, locked, rst, lk_phase_step;
    pll_100 #(.PHASE(SDRAM_PHASE)) pll (
        .clk25(CLK25), .clk(clk), .clk_sdram(clk_sdram), .locked(locked), .step(lk_phase_step)
    );
    reset_sync rs (.clk(clk), .locked(locked), .rst(rst));

    wire [23:0] adr;
    wire [15:0] dat;
    wire bhen, lock, inta, mrdc, mwtc, iorc, iowc, xack, init, inh1, inh2, cclk;
    wire [9:0] glitch;
    wire [1:0] bclk, busy, cbrq, bprn;
    wire [7:0] int_in;
    wire ready, init_held;
    card_io io (
        .clk(clk), .rst(rst),
        .A(A), .D(D), .BHEN(BHEN), .LOCK(LOCK), .INTA(INTA), .MRDC(MRDC), .MWTC(MWTC), .IORC(IORC), .IOWC(IOWC),
        .XACK_IN(XACK_IN), .BUSY_IN(BUSY_IN), .BPRN_IN(BPRN_IN), .BCLK_IN(BCLK_IN), .CCLK_IN(CCLK_IN),
        .INIT_IN(INIT_IN), .CBRQ_IN(CBRQ_IN), .INH1_IN(INH1_IN), .INH2_IN(INH2_IN),
        .BUF_OE_N(BUF_OE_N), .INIT_EN(INIT_EN), .SR_STB(SR_STB), .SR_CLK(SR_CLK), .SR_DOUT(SR_DOUT), .SR_DIN(SR_DIN),
        .int_en(8'h00),
        .adr(adr), .dat(dat), .bhen(bhen), .lock(lock), .inta(inta), .mrdc(mrdc), .mwtc(mwtc), .iorc(iorc),
        .iowc(iowc), .xack(xack), .init(init), .inh1(inh1), .inh2(inh2), .cclk(cclk), .glitch(glitch),
        .bclk(bclk), .busy(busy), .cbrq(cbrq), .bprn(bprn), .int_in(int_in),
        .ready(ready), .init_held(init_held)
    );

    // The analyzer drives nothing on the bus (R1.2): transceivers in, every enable off, not requesting
    assign {BREQ_N, REQ, MASTER, DAT_DIR} = 4'b1000;
    assign {XACK_EN, BUSY_EN, CBRQ_EN, INH1_EN, INH2_EN} = 5'b00000;
    assign {BCLK_OUT, CCLK_OUT, BCLK_EN, CCLK_EN} = 4'b0000;

    // The trace: BUSY/, CBRQ/, BPRN/ at 5 ns, cycles, events, into the ring
    wire [2:0] arb_lvl, arb_edge, arb_half, arb_glitch;
    wire [15:0] arb_p0, arb_p1;
    arb ab (
        .clk(clk), .bclk(bclk), .busy(busy), .cbrq(cbrq), .bprn(bprn), .lvl(arb_lvl), .moved(arb_edge),
        .half(arb_half), .p0(arb_p0), .p1(arb_p1), .glitch(arb_glitch)
    );

    wire [31:0] now;
    wire [15:0] epoch;
    wire cy_valid, ev_valid;
    wire [127:0] cy_rec, ev_rec;
    wire [4:0] cy_stuck;
    cycles #(.STUCK(STUCK_CLOCKS)) cy (
        .clk(clk), .rst(rst), .now(now), .mrdc(mrdc), .mwtc(mwtc), .iorc(iorc), .iowc(iowc), .inta(inta),
        .xack(xack), .lock(lock), .inh1(inh1), .inh2(inh2), .bhen(bhen), .adr(adr), .dat(dat),
        .stuck(cy_stuck), .valid(cy_valid), .rec(cy_rec)
    );
    events ev (
        .clk(clk), .rst(rst || !ready), .now(now), .lvl({int_in, inh2, inh1, lock, init, arb_lvl}),
        .init_held(init_held), .half(arb_half), .p0(arb_p0), .p1(arb_p1), .valid(ev_valid), .rec(ev_rec)
    );

    // The filter and trigger, as the host last set them; at power-up, everything and at once, with the whole ring
    localparam SD_AW = (SDRAM_COLS == 1024) ? 22 : 21;
    localparam [383:0] POST0 = (1 << SD_AW) - 2;  // the ring, less the start and trigger markers
    localparam [383:0] CFG0 = 384'h3F | (384'hFFFFFF << 32) | (384'd1 << 224) | (POST0 << 328);
    wire [383:0] cfg;
    wire fcy_valid, fev_valid, trig;
    wire [127:0] fcy_rec, fev_rec;
    filter flt (
        .clk(clk), .cfg(cfg), .init(init), .cy_valid(cy_valid), .cy_rec(cy_rec), .ev_valid(ev_valid),
        .ev_rec(ev_rec), .cy_out_valid(fcy_valid), .cy_out(fcy_rec), .ev_out_valid(fev_valid), .ev_out(fev_rec),
        .trig(trig)
    );

    // SDRAM: the memory test has it while it runs, then the trace, and the link when the trace has nothing to write
    wire sd_ready, sd_req_valid, sd_req_ready, sd_req_we, sd_rd_valid, lk_mt_go;
    wire [SD_AW-1:0] sd_req_addr;
    wire [127:0] sd_req_wdata, sd_rd_data;
    sdram #(.COLS(SDRAM_COLS), .INIT_CLOCKS(SDRAM_INIT)) sd (
        .clk(clk), .clk_sdram(clk_sdram), .rst(rst), .reinit(lk_mt_go), .ready(sd_ready),
        .req_valid(sd_req_valid), .req_ready(sd_req_ready), .req_we(sd_req_we), .req_addr(sd_req_addr),
        .req_wdata(sd_req_wdata), .req_be(16'hFFFF), .rd_valid(sd_rd_valid), .rd_data(sd_rd_data),
        .SDRAM_CLK(SDRAM_CLK), .SDRAM_CKE(SDRAM_CKE), .SDRAM_CS_N(SDRAM_CS_N), .SDRAM_RAS_N(SDRAM_RAS_N),
        .SDRAM_CAS_N(SDRAM_CAS_N), .SDRAM_WE_N(SDRAM_WE_N), .SDRAM_A(SDRAM_A), .SDRAM_BA(SDRAM_BA),
        .SDRAM_DQM(SDRAM_DQM), .SDRAM_DQ(SDRAM_DQ)
    );

    // The memory test runs each time the SDRAM becomes ready: at power-up, and after the reinit the host asks for
    reg sd_ready_d = 1'b0;
    wire mt_busy, mt_done, mt_req_valid, mt_req_we;
    wire [15:0] mt_bad, mt_bad_bits;
    wire [SD_AW-1:0] mt_first_bad, mt_req_addr;
    wire [127:0] mt_req_wdata;
    wire [31:0] lk_mt_blocks;
    reg  [31:0] mt_blocks = MEMTEST_BLOCKS;
    reg  mt_pend = 1'b0;  // asked for by the host, not yet running
    always @(posedge clk) begin
        sd_ready_d <= sd_ready;
        if (lk_mt_go) mt_blocks <= lk_mt_blocks;
        if (lk_mt_go) mt_pend <= 1'b1;
        else if (mt_busy || rst) mt_pend <= 1'b0;
    end
    memtest #(.AW(SD_AW)) mt (
        .clk(clk), .rst(rst), .start(sd_ready && !sd_ready_d), .blocks(mt_blocks), .busy(mt_busy), .done(mt_done),
        .bad(mt_bad), .bad_bits(mt_bad_bits), .first_bad(mt_first_bad),
        .req_valid(mt_req_valid), .req_ready(sd_req_ready), .req_we(mt_req_we), .req_addr(mt_req_addr),
        .req_wdata(mt_req_wdata), .rd_valid(sd_rd_valid), .rd_data(sd_rd_data)
    );
    wire mt_failed = mt_done && mt_bad != 16'd0;
    wire mt_run = mt_pend || mt_busy;
    reg mt_passed = 1'b0, mt_passed_d = 1'b0, first = 1'b1;  // first: the test at power-up hasn't ended
    always @(posedge clk) begin
        mt_passed <= mt_done && mt_bad == 16'd0 && !mt_busy;
        mt_passed_d <= mt_passed;
        if (mt_passed_d || mt_failed || lk_mt_go) first <= 1'b0;
    end
    wire mt_port = !mt_done || mt_busy;

    wire [1:0] cap_state;
    wire cap_drained, cap_wrapped, cap_req_valid, lk_arm, lk_stop;
    wire [SD_AW-1:0] cap_wp, cap_req_addr;
    wire [31:0] cap_lost;
    wire [127:0] cap_req_wdata;
    capture #(.AW(SD_AW)) cap (
        .clk(clk), .rst(rst || lk_mt_go), .now(now), .epoch(epoch),
        .arm(lk_arm || first && mt_passed && !mt_passed_d), .trig(trig), .stop(lk_stop), .post(cfg[328 +: SD_AW + 1]),
        .state(cap_state), .drained(cap_drained), .wp(cap_wp), .wrapped(cap_wrapped), .lost(cap_lost),
        .cy_valid(fcy_valid), .cy_rec(fcy_rec), .ev_valid(fev_valid), .ev_rec(fev_rec),
        .req_valid(cap_req_valid), .req_ready(sd_req_ready && !mt_port), .req_addr(cap_req_addr),
        .req_wdata(cap_req_wdata)
    );

    // Statistics, of every cycle (the filter is only the trace's)
    wire [10:0] st_raddr;
    wire [31:0] st_rdata;
    wire st_clear;
    stats #(.WIN(CLK_WINDOW)) st (
        .clk(clk), .rst(rst || !ready), .clear(st_clear), .bclk(bclk), .cclk(cclk), .lvl(arb_lvl), .moved(arb_edge),
        .half(arb_half), .p0(arb_p0), .p1(arb_p1), .init(init), .init_held(init_held), .glitch({arb_glitch, glitch}),
        .cy_valid(cy_valid), .cy_rec(cy_rec), .lost(cap_lost), .raddr(st_raddr), .rdata(st_rdata)
    );

    // The host link. Status words (analyzer.py decodes them):
    //   0 "MBA" and version 1        1 flags, below         2 the next block the trace writes   3 records lost
    //   4 the time (10 ns)           5 its wraps (epoch), and above them the commands low now [20:16] and the stuck
    //                                  ones [25:21] (cycles.v), MRDC/ first ... INTA/
    //   6 memtest: data lines wrong, blocks wrong
    //   7 memtest: the first wrong block   8 the UART's clocks a bit, SDRAM_PHASE, CLK_WINDOW
    //   9 memtest's blocks (0: all)
    //   10-21 the filter and trigger (filter.v)
    // Flags: [1:0] the trace's state (idle, armed, triggered, stopped), 2 drained, 3 the ring wrapped, 4 the card is
    // ready, 5 the SDRAM is ready, 6 memtest running, 7 it has run, 8 it failed, 9 the card holds INIT/,
    // [21:16] the SDRAM clock's phase steps since power-up, [28:24] the ring's address bits.
    localparam integer NS = 22;
    localparam [4:0] AW5 = SD_AW;
    localparam [7:0] WIN8 = CLK_WINDOW;
    localparam [7:0] PHASE8 = SDRAM_PHASE;
    localparam [15:0] DIV16 = UART_DIV;
    wire [5:0] phase;
    wire [31:0] flags = {3'd0, AW5, 2'd0, phase, 6'd0, init_held, mt_failed, mt_done, mt_run, sd_ready, ready,
                         cap_wrapped, cap_drained, cap_state};
    wire [32*NS-1:0] status = {cfg, mt_blocks, DIV16, PHASE8, WIN8, {{(32-SD_AW){1'b0}}, mt_first_bad},
                               mt_bad_bits, mt_bad, 6'd0, cy_stuck, inta, iowc, iorc, mwtc, mrdc, epoch, now,
                               cap_lost, {{(32-SD_AW){1'b0}}, cap_wp}, flags,
                               32'h01_41_42_4D};
    wire lk_req_valid;
    wire [SD_AW-1:0] lk_req_addr;
    link #(.DIV(UART_DIV), .AW(SD_AW), .NS(NS), .CFG0(CFG0)) lk (
        .clk(clk), .rst(rst), .rx(UART_RX), .tx(UART_TX), .status(status), .cfg(cfg),
        .cap_state(cap_state), .cap_drained(cap_drained), .cap_arm(lk_arm), .cap_stop(lk_stop),
        .st_raddr(st_raddr), .st_rdata(st_rdata), .st_clear(st_clear),
        .sd_free(sd_ready && !mt_port && !mt_pend), .req_valid(lk_req_valid),
        .req_ready(sd_req_ready && !mt_port && !cap_req_valid), .req_addr(lk_req_addr), .rd_valid(sd_rd_valid),
        .rd_data(sd_rd_data), .mt_go(lk_mt_go), .mt_blocks(lk_mt_blocks), .phase_step(lk_phase_step), .phase(phase)
    );

    assign sd_req_valid = mt_port ? mt_req_valid : cap_req_valid || lk_req_valid;
    assign sd_req_we    = mt_port ? mt_req_we : cap_req_valid;  // the trace writes, the link reads
    assign sd_req_addr  = mt_port ? mt_req_addr : cap_req_valid ? cap_req_addr : lk_req_addr;
    assign sd_req_wdata = mt_port ? mt_req_wdata : cap_req_wdata;

    // Status: red until the card is ready or if the SDRAM failed its last test, blue while testing; then yellow
    // armed, green recording after the trigger, cyan stopped; dark when idle (after a test the host asked for).
    wire armed = cap_state == 2'd1, running = cap_state == 2'd2, stopped = cap_state == 2'd3;
    assign LED_R = !ready || mt_failed || armed;
    assign LED_G = ready && mt_passed && (armed || running || stopped);
    assign LED_B = mt_run || (mt_passed && stopped);
endmodule
