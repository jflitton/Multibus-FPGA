// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// A build check, not the CSU: its pin use, placed and timed (docs/gateware.md, Role stubs). It answers memory reads
// and writes in an 8 KB window of block RAM at BASE, and reads of the 8741's two ports, as the CSU (R3) will: MRDC/
// and MWTC/ in, XACK/ out, data out through XD, byte steering for 8- and 16-bit masters (B9, R3.2), INH1/ and INH2/
// honoured (R3.3). The real role keeps 512 KB in the SDRAM; here the SDRAM's pins aren't used.
//
// A cycle, in clocks from the one where bus_in.v first shows its command:
//   0  decoded; a write goes into the RAM; a read's RAM address is in
//   1  DAT_DIR high, for a read: XD turns towards the bus
//   2  the FPGA drives the read data, now that XD no longer drives its A side
//   3  XACK/: the data a clock ahead (tDXL; carrier.md, Timing paths)
// XACK/, DAT_DIR and the data drive drop straight from the command and INH pins, not through the synchroniser, so
// they are released within B8's 65 ns of the command's end and R3.3's 100 ns of an inhibit; the registers follow
// when bus_in.v sees the end.

module stub_mem_top #(
    parameter [23:0] BASE = 24'h060000,  // the CSU's first address on the NRM
    parameter [15:0] PORT = 16'h0060     // the 8741: status at PORT, data at PORT + 1
) (
    input  wire        CLK25,
    output wire        LED_R, LED_G, LED_B,
    input  wire [23:0] A,
    inout  wire [15:0] D,
    input  wire        BHEN, LOCK, INTA, MRDC, MWTC, IORC, IOWC,
    input  wire        XACK_IN, BUSY_IN, BPRN_IN, BCLK_IN, CCLK_IN, INIT_IN, CBRQ_IN, INH1_IN, INH2_IN,
    output wire        BUF_OE_N, BREQ_N, DAT_DIR, REQ, BCLK_OUT, CCLK_OUT, BCLK_EN, CCLK_EN, MASTER,
    output wire        XACK_EN, BUSY_EN, CBRQ_EN, INH1_EN, INH2_EN, INIT_EN,
    output wire        SR_STB, SR_CLK, SR_DOUT,
    input  wire        SR_DIN,
    input  wire [30:0] EXP
);
    wire clk, clk_sdram, locked, rst;
    pll_100 pll (.clk25(CLK25), .clk(clk), .clk_sdram(clk_sdram), .locked(locked), .step(1'b0));
    reset_sync rs (.clk(clk), .locked(locked), .rst(rst));

    // XD: what the pins receive, and the read data the FPGA drives (bus levels, active low)
    reg  [15:0] d_out = 16'd0;
    wire [15:0] d_pin;
    wire d_drive;
    genvar i;
    generate
        for (i = 0; i < 16; i = i + 1) begin : d_io
            BB b (.I(!d_out[i]), .T(!d_drive), .O(d_pin[i]), .B(D[i]));
        end
    endgenerate

    wire [23:0] adr;
    wire [15:0] dat;
    wire bhen, lock, inta, mrdc, mwtc, iorc, iowc, xack, init, inh1, inh2, cclk;
    wire [9:0] glitch;
    wire [1:0] bclk, busy, cbrq, bprn;
    wire [7:0] int_in;
    wire ready, init_held;
    card_io io (
        .clk(clk), .rst(rst),
        .A(A), .D(d_pin), .BHEN(BHEN), .LOCK(LOCK), .INTA(INTA), .MRDC(MRDC), .MWTC(MWTC), .IORC(IORC), .IOWC(IOWC),
        .XACK_IN(XACK_IN), .BUSY_IN(BUSY_IN), .BPRN_IN(BPRN_IN), .BCLK_IN(BCLK_IN), .CCLK_IN(CCLK_IN),
        .INIT_IN(INIT_IN), .CBRQ_IN(CBRQ_IN), .INH1_IN(INH1_IN), .INH2_IN(INH2_IN),
        .BUF_OE_N(BUF_OE_N), .INIT_EN(INIT_EN), .SR_STB(SR_STB), .SR_CLK(SR_CLK), .SR_DOUT(SR_DOUT), .SR_DIN(SR_DIN),
        .int_en(8'h00),
        .adr(adr), .dat(dat), .bhen(bhen), .lock(lock), .inta(inta), .mrdc(mrdc), .mwtc(mwtc), .iorc(iorc),
        .iowc(iowc), .xack(xack), .init(init), .inh1(inh1), .inh2(inh2), .cclk(cclk), .glitch(glitch),
        .bclk(bclk), .busy(busy), .cbrq(cbrq), .bprn(bprn), .int_in(int_in),
        .ready(ready), .init_held(init_held)
    );

    // The RAM, a byte array per lane. Byte steering (B9): BHEN/ and A0 pick the lanes, and an 8-bit master's odd
    // byte (A0 high, BHEN/ high) comes and goes on DAT0-7.
    localparam AW = 12;  // 4K words: 8 KB
    reg [7:0] ram_lo [0:(1 << AW) - 1];
    reg [7:0] ram_hi [0:(1 << AW) - 1];
    reg [7:0] lo_q = 8'd0, hi_q = 8'd0;
    wire [AW-1:0] wa = adr[AW:1];
    wire odd8 = adr[0] && !bhen;
    wire mcyc = (mrdc || mwtc) && adr[23:AW+1] == BASE[23:AW+1] && !inh1 && !inh2;
    wire icyc = (iorc || iowc) && adr[15:1] == PORT[15:1];

    reg act = 1'b0, mem = 1'b0, read = 1'b0, a0 = 1'b0, steer = 1'b0;
    reg rd = 1'b0, drive = 1'b0, ack = 1'b0;
    reg [1:0] step = 2'd0;
    always @(posedge clk) begin
        lo_q <= ram_lo[wa];
        hi_q <= ram_hi[wa];
        if (!act && mcyc && mwtc) begin
            if (!adr[0]) ram_lo[wa] <= dat[7:0];
            if (adr[0] || bhen) ram_hi[wa] <= odd8 ? dat[7:0] : dat[15:8];
        end
        if (rst || !ready || init) begin
            act <= 1'b0; rd <= 1'b0; drive <= 1'b0; ack <= 1'b0;
        end else if (!act) begin
            if (mcyc || icyc) begin
                act <= 1'b1; mem <= mcyc; read <= mcyc ? mrdc : iorc; a0 <= adr[0]; steer <= odd8; step <= 2'd0;
            end
        end else if (mem ? !(mrdc || mwtc) : !(iorc || iowc)) begin
            act <= 1'b0; rd <= 1'b0; drive <= 1'b0; ack <= 1'b0;
        end else begin
            if (step != 2'd3) step <= step + 2'd1;
            case (step)
                2'd0: begin
                    rd <= read;
                    d_out <= mem ? {hi_q, steer ? hi_q : lo_q} : {8'h08, a0 ? 8'h08 : 8'hFF};  // 8741: idle; passed
                end
                2'd1: drive <= read;
                2'd2: ack <= 1'b1;
                default: ;
            endcase
        end
    end

    // Straight from the pins (low = asserted): the command still on, and no inhibit
    wire live    = mem ? (!MRDC || !MWTC) && INH1_IN && INH2_IN : !IORC || !IOWC;
    wire live_rd = mem ? !MRDC && INH1_IN && INH2_IN : !IORC;
    assign XACK_EN = ack && live;
    assign DAT_DIR = rd && live_rd;
    assign d_drive = drive && live_rd;

    assign {BREQ_N, REQ, MASTER} = 3'b100;  // a slave: never asks for the bus
    assign {BUSY_EN, CBRQ_EN, INH1_EN, INH2_EN} = 4'b0000;
    assign {BCLK_OUT, CCLK_OUT, BCLK_EN, CCLK_EN} = 4'b0000;
    assign LED_R = !ready;
    assign LED_G = ready;
    assign LED_B = act;
endmodule
