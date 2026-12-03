// The iSBC 215 role (R2; docs/gateware.md, 215 role): a solid-state 215 for the NRM. Its disks are images on the
// module's microSD, HD0*.img to HD3*.img on a FAT32 card (fat_scan.v); the host sees the 215B's wake-up port,
// control blocks and functions (i215_ctl.v).
//   wake-up port: a slave write answered at once (XACK/ drops when IOWC/ rises, B8), from the CPIO's 8088 (the byte
//     on DAT0-7) or the SPU's 8086 (an odd byte on DAT8-F); any write clears the INT line
//   bus master: mb_master.v through arbiter.v, release on any request (W18) with CBRQ/ (W23)
//   INT_LINE (W19) held low from an operation's end (modifier bit 0 clear) to the next wake-up write
//   serial: a line per operation and per image found (oplog.v)
//   LEDs: red until the card is ready, then red while the microSD isn't; green idle, blue while bus master
// Everything lets go on INIT/ or before the card is ready (card_io.v).

`default_nettype none

module i215_top #(
    parameter [15:0] WUA       = 16'h2063,  // the NRM's: port 2063h, wake-up block 20630h
    parameter integer INT_LINE = 2,         // W19: the NRM's, presumably INT2
    parameter integer BUS16    = 1,         // S2-1: 16-bit data bus
    parameter integer ANY_REQ  = 1,         // W18
    parameter integer CBRQ_OUT = 1,         // W23
    // the bench shortens these
    parameter integer SD_HOLD = 200_000_000,
    parameter integer SD_HALF_SLOW = 125,
    parameter integer SD_INIT_LOOPS = 3000,
    parameter integer SD_RETRY = 50_000_000,
    parameter integer UART_DIV = 100
) (
    input  wire        CLK25,
    output wire        LED_R, LED_G, LED_B,
    output wire        UART_TX,
    input  wire        UART_RX,
    inout  wire [23:0] A,
    inout  wire [15:0] D,
    inout  wire        BHEN, LOCK, INTA, MRDC, MWTC, IORC, IOWC,
    input  wire        XACK_IN, BUSY_IN, BPRN_IN, BCLK_IN, CCLK_IN, INIT_IN, CBRQ_IN, INH1_IN, INH2_IN,
    output wire        BUF_OE_N, BREQ_N, DAT_DIR, REQ, BCLK_OUT, CCLK_OUT, BCLK_EN, CCLK_EN, MASTER,
    output wire        XACK_EN, BUSY_EN, CBRQ_EN, INH1_EN, INH2_EN, INIT_EN,
    output wire        SR_STB, SR_CLK, SR_DOUT,
    input  wire        SR_DIN,
    input  wire [30:0] EXP,
    output wire        SD_CLK,
    output wire        SD_CMD,
    inout  wire [3:0]  SD_D
);
    wire clk, clk_sdram, locked, rst;
    pll_100 pll (.clk25(CLK25), .clk(clk), .clk_sdram(clk_sdram), .locked(locked), .step(1'b0));
    reset_sync rs (.clk(clk), .locked(locked), .rst(rst));

    // ---- the bus pins: what they receive, and what the FPGA drives while master (oe) or writing (d_oe). Bus levels
    // are active low through non-inverting transceivers, so the FPGA drives the inverse of the logical value.
    wire        oe, d_oe, d_dir, master, bhen_out, mrdc_out, mwtc_out;
    wire [19:0] a_out;
    wire [15:0] d_out;
    wire [23:0] a_pin;
    wire [15:0] d_pin;
    wire bhen_pin, lock_pin, inta_pin, mrdc_pin, mwtc_pin, iorc_pin, iowc_pin;
    genvar i;
    generate
        for (i = 0; i < 20; i = i + 1) begin : a_io
            BB b (.I(!a_out[i]), .T(!oe), .O(a_pin[i]), .B(A[i]));
        end
        for (i = 20; i < 24; i = i + 1) begin : a_exp   // A20-A23 aren't P1 lines: never driven
            BB b (.I(1'b1), .T(1'b1), .O(a_pin[i]), .B(A[i]));
        end
        for (i = 0; i < 16; i = i + 1) begin : d_io
            BB b (.I(!d_out[i]), .T(!d_oe), .O(d_pin[i]), .B(D[i]));
        end
    endgenerate
    BB bhen_io (.I(!bhen_out), .T(!oe), .O(bhen_pin), .B(BHEN));
    BB lock_io (.I(1'b1),      .T(!oe), .O(lock_pin), .B(LOCK));
    BB inta_io (.I(1'b1),      .T(!oe), .O(inta_pin), .B(INTA));
    BB mrdc_io (.I(!mrdc_out), .T(!oe), .O(mrdc_pin), .B(MRDC));
    BB mwtc_io (.I(!mwtc_out), .T(!oe), .O(mwtc_pin), .B(MWTC));
    BB iorc_io (.I(1'b1),      .T(!oe), .O(iorc_pin), .B(IORC));
    BB iowc_io (.I(1'b1),      .T(!oe), .O(iowc_pin), .B(IOWC));

    wire [23:0] adr;
    wire [15:0] dat;
    wire bhen, lock, inta, mrdc, mwtc, iorc, iowc, xack, init, inh1, inh2, cclk;
    wire [9:0] glitch;
    wire [1:0] bclk, busy, cbrq, bprn;
    wire [7:0] int_in;
    wire ready, init_held;
    reg  int_on = 1'b0;
    card_io #(.ARB_DDR(0)) io (
        .clk(clk), .rst(rst),
        .A(a_pin), .D(d_pin), .BHEN(bhen_pin), .LOCK(lock_pin), .INTA(inta_pin), .MRDC(mrdc_pin), .MWTC(mwtc_pin),
        .IORC(iorc_pin), .IOWC(iowc_pin),
        .XACK_IN(XACK_IN), .BUSY_IN(BUSY_IN), .BPRN_IN(BPRN_IN), .BCLK_IN(BCLK_IN), .CCLK_IN(CCLK_IN),
        .INIT_IN(INIT_IN), .CBRQ_IN(CBRQ_IN), .INH1_IN(INH1_IN), .INH2_IN(INH2_IN),
        .BUF_OE_N(BUF_OE_N), .INIT_EN(INIT_EN), .SR_STB(SR_STB), .SR_CLK(SR_CLK), .SR_DOUT(SR_DOUT), .SR_DIN(SR_DIN),
        .int_en({7'd0, int_on} << INT_LINE),
        .adr(adr), .dat(dat), .bhen(bhen), .lock(lock), .inta(inta), .mrdc(mrdc), .mwtc(mwtc), .iorc(iorc),
        .iowc(iowc), .xack(xack), .init(init), .inh1(inh1), .inh2(inh2), .cclk(cclk), .glitch(glitch),
        .bclk(bclk), .busy(busy), .cbrq(cbrq), .bprn(bprn), .int_in(int_in),
        .ready(ready), .init_held(init_held)
    );
    wire stop = rst || !ready || init;

    // ---- arbitration and master cycles
    wire want, have;
    arbiter #(.ANY_REQ(ANY_REQ), .CBRQ_OUT(CBRQ_OUT)) arb (
        .clk(clk), .want(want), .have(have), .BCLK_IN(BCLK_IN), .BPRN_IN(BPRN_IN), .BUSY_IN(BUSY_IN),
        .CBRQ_IN(CBRQ_IN), .BREQ_N(BREQ_N), .REQ(REQ), .BUSY_EN(BUSY_EN), .CBRQ_EN(CBRQ_EN)
    );
    wire        bm_req, bm_wr, bm_wide, bm_hold, bm_ack, bm_timeout, bm_cycling;
    wire [19:0] bm_addr;
    wire [15:0] bm_wdata, bm_rdata;
    mb_master #(.BUS16(BUS16)) bm (
        .clk(clk), .stop(stop), .req(bm_req), .wr(bm_wr), .wide(bm_wide), .addr(bm_addr), .wdata(bm_wdata),
        .hold(bm_hold), .ack(bm_ack), .rdata(bm_rdata), .timeout(bm_timeout), .cycling(bm_cycling),
        .want(want), .have(have), .asked(cbrq[0] || cbrq[1]),
        .master(master), .oe(oe), .d_dir(d_dir), .d_oe(d_oe), .a_out(a_out), .d_out(d_out), .bhen_out(bhen_out),
        .mrdc_out(mrdc_out), .mwtc_out(mwtc_out), .xack(xack), .dat(dat)
    );
    assign MASTER = master;
    assign DAT_DIR = d_dir;

    // ---- the wake-up port, a slave write
    reg  w_act = 1'b0, w_ack = 1'b0, w_hit = 1'b0, wake = 1'b0;
    reg  [1:0] wake_val = 2'd0;
    wire [7:0] w_byte = adr[0] && bhen ? dat[15:8] : dat[7:0];  // an odd byte on DAT8-F from a 16-bit master
    always @(posedge clk) begin
        w_hit <= adr[15:0] == WUA && !master;  // a clock early: the address leads the command by 50 ns (tAS)
        wake <= 1'b0;
        if (stop) begin
            w_act <= 1'b0; w_ack <= 1'b0;
        end else if (!w_act) begin
            if (iowc && w_hit) begin w_act <= 1'b1; wake <= 1'b1; wake_val <= w_byte[1:0]; end
        end else if (!iowc) begin
            w_act <= 1'b0; w_ack <= 1'b0;
        end else
            w_ack <= 1'b1;
    end
    assign XACK_EN = w_ack && !iowc_pin;

    // ---- the microSD: fat_scan.v's while it scans, then the 215's
    wire       sd_start, sd_wr, sd_busy, sd_done, sd_err, sd_ready, sd_rd_stb, sd_cs_n, sd_miso;
    wire [31:0] sd_lba;
    wire       c_start, c_wr, f_start, scanning, scan_hold, img_stb;
    wire [31:0] c_lba, f_lba;
    wire [3:0]  present;
    wire [127:0] img_base, img_blocks;
    wire [143:0] img_rec;
    assign sd_start = scanning ? f_start : c_start;
    assign sd_wr = !scanning && c_wr;
    assign sd_lba = scanning ? f_lba : c_lba;
    wire [8:0] sd_idx;
    wire [7:0] sd_rd_byte, sd_wr_byte;
    BB sd_d0 (.I(1'b0),    .T(1'b1), .O(sd_miso), .B(SD_D[0]));
    BB sd_d1 (.I(1'b0),    .T(1'b1), .O(),        .B(SD_D[1]));
    BB sd_d2 (.I(1'b0),    .T(1'b1), .O(),        .B(SD_D[2]));
    BB sd_d3 (.I(sd_cs_n), .T(1'b0), .O(),        .B(SD_D[3]));
    sd_spi #(.HALF_SLOW(SD_HALF_SLOW), .INIT_LOOPS(SD_INIT_LOOPS), .RETRY(SD_RETRY)) sd (
        .clk(clk), .rst(rst), .start(sd_start), .wr(sd_wr), .lba(sd_lba), .busy(sd_busy), .done(sd_done),
        .err(sd_err), .ready(sd_ready), .idx(sd_idx), .rd_byte(sd_rd_byte), .rd_stb(sd_rd_stb), .wr_byte(sd_wr_byte),
        .sclk(SD_CLK), .mosi(SD_CMD), .miso(sd_miso), .cs_n(sd_cs_n)
    );

    fat_scan #(.HOLD(SD_HOLD)) scan (
        .clk(clk), .rst(rst), .sd_ready(sd_ready), .start(f_start), .lba(f_lba), .sd_busy(sd_busy), .sd_done(sd_done),
        .sd_err(sd_err), .idx(sd_idx), .rd_byte(sd_rd_byte), .rd_stb(sd_rd_stb), .busy(scan_hold),
        .scanning(scanning), .present(present), .base(img_base), .blocks(img_blocks), .log_stb(img_stb),
        .log_rec(img_rec)
    );

    // ---- the 215
    wire        irq, op_done;
    wire [1:0]  mode;
    wire [127:0] op_rec;
    i215_ctl #(.WUA(WUA)) ctl (
        .clk(clk), .stop(stop), .wake(wake), .wake_val(wake_val), .irq(irq), .mode(mode),
        .hold(scan_hold), .present(present), .img_base(img_base), .img_blocks(img_blocks),
        .bm_req(bm_req), .bm_wr(bm_wr), .bm_wide(bm_wide), .bm_addr(bm_addr), .bm_wdata(bm_wdata), .bm_hold(bm_hold),
        .bm_ack(bm_ack), .bm_cycling(bm_cycling), .bm_rdata(bm_rdata),
        .sd_start(c_start), .sd_wr(c_wr), .sd_lba(c_lba), .sd_busy(sd_busy), .sd_done(sd_done), .sd_err(sd_err),
        .sd_ready(sd_ready), .sd_idx(sd_idx), .sd_rd_byte(sd_rd_byte), .sd_rd_stb(sd_rd_stb), .sd_wr_byte(sd_wr_byte),
        .op_done(op_done), .op_rec(op_rec)
    );
    always @(posedge clk)
        if (stop || wake) int_on <= 1'b0;
        else if (irq) int_on <= 1'b1;

    oplog #(.DIV(UART_DIV)) log (.clk(clk), .op_stb(op_done), .op_rec(op_rec), .img_stb(img_stb), .img_rec(img_rec),
        .tx(UART_TX));

    assign {INH1_EN, INH2_EN} = 2'b00;
    assign {BCLK_OUT, CCLK_OUT, BCLK_EN, CCLK_EN} = 4'b0000;
    assign LED_R = !ready || !sd_ready;
    assign LED_G = ready && sd_ready && !master;
    assign LED_B = master;
endmodule

`default_nettype wire
