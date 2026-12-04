// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// A build check, not the 215: its pin use, placed and timed (docs/gateware.md, Role stubs). It does what the 215
// does on the bus, in miniature: answers a write to its wake-up port (R2.1, R2.2), takes the bus (arbiter.v), reads
// the word at the wake-up block, passes it out and back over the module's microSD pins, writes what comes back to the
// next word, and pulls its INT line. Not for a working system: it writes into the system's memory.
//
// Wake-up port: 01h starts, 00h and 02h clear the INT line. As master, one bus cycle at a time (B6), each:
//   address (and write data) out, 6 clocks (tAS, tDS ≥ 50 ns); the command until XACK/ and at least 10 clocks (tCMD);
//   6 clocks after it (tAH, tDHW); XACK/ seen high, and 10 clocks, before the next (tCSEP); 1 ms with no XACK/ ends
//   the cycle (B7).
// Taking the transceivers: MASTER first, then the FPGA drives their A sides a clock later; letting go, the other
// way round; DAT_DIR and the data likewise. So the FPGA and a transceiver never drive the same pin, and in the clock
// between, the transceiver's bus-hold keeps the line.

module stub_215_top #(
    parameter [15:0] WUA      = 16'h2063,  // the wake-up address, the NRM's: port 2063h, wake-up block 20630h
    parameter integer INT_LINE = 2         // W19: the NRM's, presumably INT2
) (
    input  wire        CLK25,
    output wire        LED_R, LED_G, LED_B,
    inout  wire [23:0] A,
    inout  wire [15:0] D,
    inout  wire        BHEN, LOCK, INTA, MRDC, MWTC, IORC, IOWC,
    input  wire        XACK_IN, BUSY_IN, BPRN_IN, BCLK_IN, CCLK_IN, INIT_IN, CBRQ_IN, INH1_IN, INH2_IN,
    output wire        BUF_OE_N, BREQ_N, DAT_DIR, REQ, BCLK_OUT, CCLK_OUT, BCLK_EN, CCLK_EN, MASTER,
    output wire        XACK_EN, BUSY_EN, CBRQ_EN, INH1_EN, INH2_EN, INIT_EN,
    output wire        SR_STB, SR_CLK, SR_DOUT,
    input  wire        SR_DIN,
    input  wire [30:0] EXP,
    output reg         SD_CLK = 1'b0,
    inout  wire        SD_CMD,
    inout  wire [3:0]  SD_D
);
    wire clk, clk_sdram, locked, rst;
    pll_100 pll (.clk25(CLK25), .clk(clk), .clk_sdram(clk_sdram), .locked(locked), .step(1'b0));
    reset_sync rs (.clk(clk), .locked(locked), .rst(rst));

    // XA, XB, XD: what the pins receive, and what the FPGA drives on them while it's master (oe) or writing (d_oe).
    // Bus levels: active low, so the FPGA drives the inverse.
    reg  oe = 1'b0, d_oe = 1'b0;
    reg  [23:0] a_out = 24'd0;
    reg  [15:0] d_out = 16'd0;
    reg  mrdc_out = 1'b0, mwtc_out = 1'b0;
    wire [23:0] a_pin;
    wire [15:0] d_pin;
    wire bhen_pin, lock_pin, inta_pin, mrdc_pin, mwtc_pin, iorc_pin, iowc_pin;
    genvar i;
    generate
        for (i = 0; i < 24; i = i + 1) begin : a_io
            BB b (.I(!a_out[i]), .T(!oe), .O(a_pin[i]), .B(A[i]));
        end
        for (i = 0; i < 16; i = i + 1) begin : d_io
            BB b (.I(!d_out[i]), .T(!d_oe), .O(d_pin[i]), .B(D[i]));
        end
    endgenerate
    BB bhen_io (.I(1'b0),      .T(!oe), .O(bhen_pin), .B(BHEN));  // word transfers only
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
    reg  irq = 1'b0;
    card_io #(.ARB_DDR(0)) io (
        .clk(clk), .rst(rst),
        .A(a_pin), .D(d_pin), .BHEN(bhen_pin), .LOCK(lock_pin), .INTA(inta_pin), .MRDC(mrdc_pin), .MWTC(mwtc_pin),
        .IORC(iorc_pin), .IOWC(iowc_pin),
        .XACK_IN(XACK_IN), .BUSY_IN(BUSY_IN), .BPRN_IN(BPRN_IN), .BCLK_IN(BCLK_IN), .CCLK_IN(CCLK_IN),
        .INIT_IN(INIT_IN), .CBRQ_IN(CBRQ_IN), .INH1_IN(INH1_IN), .INH2_IN(INH2_IN),
        .BUF_OE_N(BUF_OE_N), .INIT_EN(INIT_EN), .SR_STB(SR_STB), .SR_CLK(SR_CLK), .SR_DOUT(SR_DOUT), .SR_DIN(SR_DIN),
        .int_en({7'd0, irq} << INT_LINE),
        .adr(adr), .dat(dat), .bhen(bhen), .lock(lock), .inta(inta), .mrdc(mrdc), .mwtc(mwtc), .iorc(iorc),
        .iowc(iowc), .xack(xack), .init(init), .inh1(inh1), .inh2(inh2), .cclk(cclk), .glitch(glitch),
        .bclk(bclk), .busy(busy), .cbrq(cbrq), .bprn(bprn), .int_in(int_in),
        .ready(ready), .init_held(init_held)
    );
    wire stop = rst || !ready || init;

    reg want = 1'b0;
    wire have;
    arbiter arb (
        .clk(clk), .want(want), .have(have), .BCLK_IN(BCLK_IN), .BPRN_IN(BPRN_IN), .BUSY_IN(BUSY_IN),
        .CBRQ_IN(CBRQ_IN), .BREQ_N(BREQ_N), .REQ(REQ), .BUSY_EN(BUSY_EN), .CBRQ_EN(CBRQ_EN)
    );

    // The wake-up port, a slave write. XACK/ drops straight from the IOWC/ pin when the write ends (B8).
    reg master = 1'b0, done = 1'b0;
    reg w_act = 1'b0, w_ack = 1'b0, go = 1'b0, w_hit = 1'b0;
    wire [7:0] w_byte = adr[0] && bhen ? dat[15:8] : dat[7:0];  // an odd byte on DAT8-F from a 16-bit master
    always @(posedge clk) begin
        w_hit <= adr[15:0] == WUA && !master;  // a clock early: the address leads the command by 50 ns (tAS)
        go <= 1'b0;
        if (stop) begin
            w_act <= 1'b0; w_ack <= 1'b0; irq <= 1'b0;
        end else if (!w_act) begin
            if (iowc && w_hit) begin
                w_act <= 1'b1;
                go <= w_byte == 8'h01;
                if (w_byte == 8'h00 || w_byte == 8'h02) irq <= 1'b0;
            end
        end else if (!iowc) begin
            w_act <= 1'b0; w_ack <= 1'b0;
        end else
            w_ack <= 1'b1;
        if (done) irq <= 1'b1;
    end
    assign XACK_EN = w_ack && !iowc_pin;

    // The master's sequence
    localparam [23:0] WUB = {4'h0, WUA, 4'h0};
    localparam [4:0] IDLE = 0, ASK = 1, TDB = 2, TURN = 3, SETUP = 4, CMD = 5, HOLD = 6, SEP = 7, SD = 8,
                     WDIR = 9, OFF = 10, LETGO = 11, REL = 12;
    reg [4:0]  st = IDLE;
    reg [16:0] n = 17'd0;          // clocks in this step: up to 1 ms
    reg        wr = 1'b0;          // this cycle writes
    reg [15:0] word = 16'd0;
    reg        sd_go = 1'b0, d_dir = 1'b0;
    wire       sd_done;
    wire [15:0] sd_word;
    always @(posedge clk) begin
        n <= n + 17'd1;
        sd_go <= 1'b0;
        done <= 1'b0;
        if (stop) begin
            st <= IDLE; want <= 1'b0; master <= 1'b0; oe <= 1'b0; d_oe <= 1'b0; d_dir <= 1'b0;
            mrdc_out <= 1'b0; mwtc_out <= 1'b0;
        end else case (st)
            IDLE: if (go) begin want <= 1'b1; st <= ASK; end
            ASK:  if (have) begin n <= 17'd0; st <= TDB; end
            TDB:  if (n == 17'd8) begin master <= 1'b1; st <= TURN; end  // ≥ 50 ns after BUSY/ (R2.8)
            TURN: begin                                                     // the read's address
                oe <= 1'b1; a_out <= WUB; wr <= 1'b0; n <= 17'd0; st <= SETUP;
            end
            SETUP: if (n == 17'd5) begin
                if (wr) mwtc_out <= 1'b1; else mrdc_out <= 1'b1;
                n <= 17'd0; st <= CMD;
            end
            CMD: if (xack && n >= 17'd10 || n == 17'd99_999) begin       // tCMD ≥ 100 ns; 1 ms (B7)
                if (!wr && xack) word <= dat;
                mrdc_out <= 1'b0; mwtc_out <= 1'b0; n <= 17'd0; st <= HOLD;
            end
            HOLD: if (n == 17'd5) begin
                if (wr) d_oe <= 1'b0;
                n <= 17'd0; st <= SEP;
            end
            SEP: if (xack) n <= 17'd0;                                        // XACK/ high, then tCSEP
                 else if (n == 17'd10) begin
                     if (wr) begin d_dir <= 1'b0; oe <= 1'b0; st <= OFF; end
                     else begin sd_go <= 1'b1; st <= SD; end
                 end
            SD:   if (sd_done) begin word <= sd_word; a_out <= WUB + 24'd2; d_dir <= 1'b1; st <= WDIR; end
            WDIR: begin d_oe <= 1'b1; d_out <= word; wr <= 1'b1; n <= 17'd0; st <= SETUP; end
            OFF:  begin master <= 1'b0; st <= LETGO; end
            LETGO: begin want <= 1'b0; done <= 1'b1; st <= REL; end
            REL:  if (!have) st <= IDLE;
            default: st <= IDLE;
        endcase
    end
    assign MASTER = master;
    assign DAT_DIR = d_dir;

    // The microSD's six pins at 25 MHz, both ways, as the 4-bit SD bus uses them: 16 clocks driving the word on CMD
    // and DAT0-3, then 16 reading them. A stand-in for the SD protocol (S4 decides it), so the pins place and time.
    reg  [15:0] sd_sh = 16'd0;
    reg  [5:0]  sd_n = 6'd0;
    reg  [1:0]  sd_ph = 2'd0;
    reg         sd_run = 1'b0, sd_t = 1'b1, sd_fin = 1'b0;
    wire        sd_cmd_i;
    wire [3:0]  sd_d_i;
    BB sd_cmd_io (.I(sd_sh[15]), .T(sd_t), .O(sd_cmd_i), .B(SD_CMD));
    generate
        for (i = 0; i < 4; i = i + 1) begin : sd_io
            BB b (.I(sd_sh[12 + i]), .T(sd_t), .O(sd_d_i[i]), .B(SD_D[i]));
        end
    endgenerate
    always @(posedge clk) begin
        sd_fin <= 1'b0;
        if (!sd_run) begin
            SD_CLK <= 1'b0;
            if (sd_go) begin sd_run <= 1'b1; sd_sh <= word; sd_n <= 6'd0; sd_ph <= 2'd0; sd_t <= 1'b0; end
        end else begin
            sd_ph <= sd_ph + 2'd1;
            if (sd_ph == 2'd1) SD_CLK <= 1'b1;                         // the card samples on the rising edge
            if (sd_ph == 2'd3) begin
                SD_CLK <= 1'b0;
                sd_sh <= sd_t ? {sd_sh[14:0], sd_cmd_i ^ ^sd_d_i} : {sd_sh[14:0], 1'b0};
                sd_n <= sd_n + 6'd1;
                if (sd_n == 6'd15) sd_t <= 1'b1;
                if (sd_n == 6'd31) begin sd_run <= 1'b0; sd_fin <= 1'b1; end
            end
        end
    end
    assign sd_done = sd_fin;
    assign sd_word = sd_sh;

    assign {INH1_EN, INH2_EN} = 2'b00;
    assign {BCLK_OUT, CCLK_OUT, BCLK_EN, CCLK_EN} = 4'b0000;
    assign LED_R = !ready;
    assign LED_G = ready && !irq;
    assign LED_B = master;
endmodule
