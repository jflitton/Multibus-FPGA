// The bus analyzer (docs/gateware.md, Analyzer; requirements R1). Pins as in hardware/fpga-pins.csv and
// gateware/module-pins.csv.
//
// So far: clocks, the card's bring-up, the SDRAM and its test at power-up, and the status LED; the serial port is
// quiet. Capture, statistics, the SDRAM ring and the host link come next.

module analyzer_top #(
    parameter integer SDRAM_COLS     = 512,    // the module's part: 512 (IS42S16160B) or 1024 (IS42S16320D)
    parameter integer SDRAM_INIT     = 20100,  // the bench shortens these two
    parameter integer MEMTEST_BLOCKS = 0       // all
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
    wire clk, clk_sdram, locked, rst;
    pll_100 pll (.clk25(CLK25), .clk(clk), .clk_sdram(clk_sdram), .locked(locked));
    reset_sync rs (.clk(clk), .locked(locked), .rst(rst));

    wire [23:0] adr;
    wire [15:0] dat;
    wire bhen, lock, inta, mrdc, mwtc, iorc, iowc, xack, init, inh1, inh2, cclk;
    wire [1:0] bclk, busy, cbrq, bprn;
    wire [7:0] int_in;
    wire ready, init_held;
    card_io io (
        .clk(clk), .rst(rst),
        .A(A), .D(D), .BHEN(BHEN), .LOCK(LOCK), .INTA(INTA), .MRDC(MRDC), .MWTC(MWTC), .IORC(IORC), .IOWC(IOWC),
        .XACK_IN(XACK_IN), .BUSY_IN(BUSY_IN), .BPRN_IN(BPRN_IN), .BCLK_IN(BCLK_IN), .CCLK_IN(CCLK_IN),
        .INIT_IN(INIT_IN), .CBRQ_IN(CBRQ_IN), .INH1_IN(INH1_IN), .INH2_IN(INH2_IN),
        .BUF_OE_N(BUF_OE_N), .INIT_EN(INIT_EN), .BREQ_N(BREQ_N), .REQ(REQ), .MASTER(MASTER), .DAT_DIR(DAT_DIR),
        .XACK_EN(XACK_EN), .BUSY_EN(BUSY_EN), .CBRQ_EN(CBRQ_EN), .INH1_EN(INH1_EN), .INH2_EN(INH2_EN),
        .BCLK_OUT(BCLK_OUT), .CCLK_OUT(CCLK_OUT), .BCLK_EN(BCLK_EN), .CCLK_EN(CCLK_EN),
        .SR_STB(SR_STB), .SR_CLK(SR_CLK), .SR_DOUT(SR_DOUT), .SR_DIN(SR_DIN),
        .adr(adr), .dat(dat), .bhen(bhen), .lock(lock), .inta(inta), .mrdc(mrdc), .mwtc(mwtc), .iorc(iorc),
        .iowc(iowc), .xack(xack), .init(init), .inh1(inh1), .inh2(inh2), .cclk(cclk),
        .bclk(bclk), .busy(busy), .cbrq(cbrq), .bprn(bprn), .int_in(int_in),
        .ready(ready), .init_held(init_held)
    );

    // SDRAM, tested once it's up
    localparam SD_AW = (SDRAM_COLS == 1024) ? 22 : 21;
    wire sd_ready, sd_req_valid, sd_req_ready, sd_req_we, sd_rd_valid;
    wire [SD_AW-1:0] sd_req_addr;
    wire [127:0] sd_req_wdata, sd_rd_data;
    sdram #(.COLS(SDRAM_COLS), .INIT_CLOCKS(SDRAM_INIT)) sd (
        .clk(clk), .clk_sdram(clk_sdram), .rst(rst), .ready(sd_ready),
        .req_valid(sd_req_valid), .req_ready(sd_req_ready), .req_we(sd_req_we), .req_addr(sd_req_addr),
        .req_wdata(sd_req_wdata), .rd_valid(sd_rd_valid), .rd_data(sd_rd_data),
        .SDRAM_CLK(SDRAM_CLK), .SDRAM_CKE(SDRAM_CKE), .SDRAM_CS_N(SDRAM_CS_N), .SDRAM_RAS_N(SDRAM_RAS_N),
        .SDRAM_CAS_N(SDRAM_CAS_N), .SDRAM_WE_N(SDRAM_WE_N), .SDRAM_A(SDRAM_A), .SDRAM_BA(SDRAM_BA),
        .SDRAM_DQM(SDRAM_DQM), .SDRAM_DQ(SDRAM_DQ)
    );

    reg sd_ready_d = 1'b0;
    always @(posedge clk) sd_ready_d <= sd_ready;
    wire mt_busy, mt_done;
    wire [15:0] mt_bad, mt_bad_bits;
    wire [SD_AW-1:0] mt_first_bad;
    memtest #(.AW(SD_AW), .BLOCKS(MEMTEST_BLOCKS)) mt (
        .clk(clk), .rst(rst), .start(sd_ready && !sd_ready_d), .busy(mt_busy), .done(mt_done), .bad(mt_bad),
        .bad_bits(mt_bad_bits), .first_bad(mt_first_bad),
        .req_valid(sd_req_valid), .req_ready(sd_req_ready), .req_we(sd_req_we), .req_addr(sd_req_addr),
        .req_wdata(sd_req_wdata), .rd_valid(sd_rd_valid), .rd_data(sd_rd_data)
    );
    wire mt_failed = mt_done && mt_bad != 16'd0;

    // Status: red until the card is ready or if the SDRAM failed its test, blue while testing, then green.
    assign LED_R = !ready || mt_failed;
    assign LED_G = ready && mt_done && !mt_failed && !mt_busy;
    assign LED_B = mt_busy;

    assign UART_TX = 1'b1;
endmodule
