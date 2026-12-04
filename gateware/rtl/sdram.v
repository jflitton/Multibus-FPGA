// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The module's SDRAM at 100 MHz (docs/gateware.md, SDRAM): IS42S16160B (COLS 512, 32 MB) or IS42S16320D (COLS 1024,
// 64 MB), CAS latency 3, burst length 1, one row open at a time.
//
// Clients ask for 16-byte blocks, one trace record: 8 words, word 0 in bits 15:0, at block address
// {row, bank, column / 8}. A block is 8 READs or WRITEs on consecutive clocks, and a block in the same row and
// direction as the one before follows it without a gap. Reads come back in order, as rd_valid with the whole block.
// A refresh every 7.6 µs closes the row; the next block opens it again. The port holds one block waiting
// (req_ready is a register: the client's logic and the row compare don't add up into one clock).
//
// Every command, address and data bit leaves from a register in its pin's I/O cell, and the read data enters one
// (explicit primitives: nextpnr packs them, and the bench's models give them the data sheets' timing). The commands
// are one clock behind the state machine's registers. The SDRAM's clock leaves through an output DDR register from
// the PLL's second output (262.5° later, SDRAM_PHASE). A READ's data is in the input registers RD_LAT clocks after the READ left its register.
// The data enable is a single register in the fabric, so it turns on a clock before the first WRITE and off two
// clocks after the last, which leaves its timing slack.
//
// BYTE_EN 1 (the CSU, R3) adds req_be, a write enable per byte of a write block (bit 2k word k's low byte): each
// WRITE's DQM is the inverse of its word's two bits, and DQM leaves from I/O registers with the command, so it lines
// up with its WRITE. Reads keep DQM low. BYTE_EN 0 (the analyzer) ignores req_be: DQM from the fabric, as before.
//
// `reinit` runs the power-up sequence again without its 200 µs wait: precharge all, eight refreshes, the mode
// register. memtest.v's run from the host starts with it, so an SDRAM that took a bad command while its clock's
// phase was being swept (docs/gateware.md, Clock phase) starts clean. It waits for the block being issued, the
// reads still coming back, the row's tRAS and write recovery, and the data enable off; no block is taken meanwhile.

`default_nettype none

module sdram #(
    parameter integer COLS        = 512,                       // the part fitted: 512 or 1024 columns
    parameter integer AW          = (COLS == 1024) ? 22 : 21,  // block address bits, from COLS
    parameter integer INIT_CLOCKS = 20100,                     // NOPs at power-up: 201 µs
    parameter integer RD_LAT      = 4,                         // CAS latency 3, + 1 for the input register
    parameter integer BYTE_EN     = 0                          // 1: req_be masks a write block's bytes
) (
    input  wire          clk,
    input  wire          clk_sdram,  // clk, 262.5° later (pll.v)
    input  wire          rst,
    input  wire          reinit,
    output reg           ready = 1'b0,

    input  wire          req_valid,
    output wire          req_ready,
    input  wire          req_we,
    input  wire [AW-1:0] req_addr,
    input  wire [127:0]  req_wdata,
    input  wire [15:0]   req_be,     // BYTE_EN: 1 = write the byte
    output reg           rd_valid = 1'b0,
    output reg  [127:0]  rd_data = 128'd0,

    output wire          SDRAM_CLK, SDRAM_CKE, SDRAM_CS_N, SDRAM_RAS_N, SDRAM_CAS_N, SDRAM_WE_N,
    output wire [12:0]   SDRAM_A,
    output wire [1:0]    SDRAM_BA, SDRAM_DQM,
    inout  wire [15:0]   SDRAM_DQ
);
    localparam CB = (COLS == 1024) ? 10 : 9;  // column bits

    // ISSI's timings at 100 MHz, in clocks, the slower of the two parts and every speed grade
    localparam T_RCD = 2, T_RP = 2, T_RC = 7, T_RAS = 5, T_WR = 2, T_MRD = 2;
    localparam T_RTW = 7;          // last READ to the clock before a WRITE: the SDRAM's data off the bus first
    localparam REFI = 760;         // clocks between refreshes: 7.6 µs, + at most a block and a precharge < 7.8 µs
    localparam N_INIT_REF = 8;
    localparam [12:0] MODE = 13'b000_0_00_011_0_000;  // burst length 1, sequential, CAS latency 3, burst writes

    // {CS/, RAS/, CAS/, WE/}
    localparam [3:0] C_NOP = 4'b0111, C_ACT = 4'b0011, C_RD = 4'b0101, C_WR = 4'b0100, C_PRE = 4'b0010,
                     C_REF = 4'b0001, C_MRS = 4'b0000;

    // What goes to the I/O registers
    reg [3:0]  cmd = C_NOP;
    reg [12:0] a = 13'd0;
    reg [1:0]  ba = 2'd0;
    reg [15:0] dq_o = 16'd0;
    reg        dq_t = 1'b1;    // 1 = DQ not driven
    reg        dqm = 1'b1;     // high until the mode register is set, as ISSI's power-up asks
    reg [1:0]  dqm_w = 2'b00;  // BYTE_EN: a WRITE's masked bytes, with its command
    wire [15:0] dq_iq;         // the input registers

    // Pins
    ODDRX1F clk_o (.SCLK(clk_sdram), .RST(1'b0), .D0(1'b1), .D1(1'b0), .Q(SDRAM_CLK));
    OFS1P3BX cs_o  (.SCLK(clk), .SP(1'b1), .PD(1'b0), .D(cmd[3]), .Q(SDRAM_CS_N));
    OFS1P3BX ras_o (.SCLK(clk), .SP(1'b1), .PD(1'b0), .D(cmd[2]), .Q(SDRAM_RAS_N));
    OFS1P3BX cas_o (.SCLK(clk), .SP(1'b1), .PD(1'b0), .D(cmd[1]), .Q(SDRAM_CAS_N));
    OFS1P3BX we_o  (.SCLK(clk), .SP(1'b1), .PD(1'b0), .D(cmd[0]), .Q(SDRAM_WE_N));
    genvar i;
    generate
        for (i = 0; i < 13; i = i + 1) begin : g_a
            OFS1P3DX r (.SCLK(clk), .SP(1'b1), .CD(1'b0), .D(a[i]), .Q(SDRAM_A[i]));
        end
        for (i = 0; i < 2; i = i + 1) begin : g_ba
            OFS1P3DX r (.SCLK(clk), .SP(1'b1), .CD(1'b0), .D(ba[i]), .Q(SDRAM_BA[i]));
        end
        for (i = 0; i < 16; i = i + 1) begin : g_dq
            wire o, pin;
            OFS1P3DX r_o (.SCLK(clk), .SP(1'b1), .CD(1'b0), .D(dq_o[i]), .Q(o));
            BB       b   (.I(o), .T(dq_t), .O(pin), .B(SDRAM_DQ[i]));
            IFS1P3DX r_i (.SCLK(clk), .SP(1'b1), .CD(1'b0), .D(pin), .Q(dq_iq[i]));
        end
    endgenerate
    assign SDRAM_CKE = 1'b1;
    generate
        if (BYTE_EN) begin : g_dqm
            for (i = 0; i < 2; i = i + 1) begin : g_b
                OFS1P3BX r (.SCLK(clk), .SP(1'b1), .PD(1'b0), .D(dqm || dqm_w[i]), .Q(SDRAM_DQM[i]));
            end
        end else begin : g_dqm
            assign SDRAM_DQM = {2{dqm}};
        end
    endgenerate

    // The block waiting, split
    reg           n_valid = 1'b0;
    reg           n_we = 1'b0;
    reg [AW-1:0]  n_addr = 0;
    reg [127:0]   n_wdata = 128'd0;
    reg [15:0]    n_be = 16'hFFFF;
    wire [12:0]   q_row  = n_addr[AW-1 -: 13];
    wire [1:0]    q_bank = n_addr[CB-3 +: 2];
    wire [CB-4:0] q_col  = n_addr[CB-4:0];
    assign req_ready = !n_valid;

    reg [15:0]    init_n = 16'd0;
    reg [3:0]     init_refs = 4'd0;
    reg [1:0]     ist = 2'd0;          // power-up: 0 wait, 1 refreshes, 2 mode register, 3 done
    reg [2:0]     wait_n = 3'd0;       // clocks before the next command that isn't a READ or WRITE
    reg [2:0]     tras = 3'd0;         // clocks before the open row may be precharged
    reg [1:0]     pre_gap = 2'd0;      // the same, after the last WRITE (write recovery)
    reg [2:0]     rtw = 3'd0;          // clocks before a write block may start
    reg [1:0]     oe_hold = 2'd0;      // clocks the data stays driven after the last WRITE
    reg [9:0]     ref_t = 10'd0;
    reg           ref_pend = 1'b0;
    reg           re_pend = 1'b0;
    reg           open = 1'b0;
    reg [12:0]    open_row = 13'd0;
    reg [1:0]     open_bank = 2'd0;
    reg           busy = 1'b0;         // issuing a block
    reg [2:0]     wi = 3'd0;           // its word
    reg           bwe = 1'b0;
    reg [CB-4:0]  bcol = 0;
    reg [127:0]   wbuf = 128'd0;
    reg [15:0]    wbe = 16'hFFFF;
    reg [RD_LAT+1:0] rv = 0, rl = 0;   // a READ's word, and its block's last, on its way back
    reg [127:0]   rbuf = 128'd0;

    // The waiting block is in the open row: the compare is made as the block comes in (or the row opens for it),
    // so `take` and its fanout don't wait on it
    reg  match = 1'b0;
    wire hit = open && match;
    wire take = n_valid && ready && !ref_pend && !re_pend && hit && (!n_we || rtw == 3'd0) &&
                (busy ? wi == 3'd7 : wait_n == 3'd0);

    always @(posedge clk) begin
        cmd <= C_NOP;
        dqm_w <= 2'b00;
        rd_valid <= 1'b0;
        rv <= {rv[RD_LAT:0], 1'b0};
        rl <= {rl[RD_LAT:0], 1'b0};
        if (tras != 3'd0) tras <= tras - 3'd1;
        if (pre_gap != 2'd0) pre_gap <= pre_gap - 2'd1;
        if (rtw != 3'd0) rtw <= rtw - 3'd1;
        if (rv[RD_LAT+1]) begin
            rbuf <= {dq_iq, rbuf[127:16]};
            if (rl[RD_LAT+1]) begin
                rd_data <= {dq_iq, rbuf[127:16]};
                rd_valid <= 1'b1;
            end
        end

        if (req_valid && req_ready) begin
            match <= req_addr[AW-1 -: 13] == open_row && req_addr[CB-3 +: 2] == open_bank;
            n_valid <= 1'b1;
            n_we <= req_we;
            n_addr <= req_addr;
            n_wdata <= req_wdata;
            n_be <= BYTE_EN ? req_be : 16'hFFFF;
        end

        if (reinit) re_pend <= 1'b1;

        if (rst) begin
            ready <= 1'b0; dqm <= 1'b1; dq_t <= 1'b1; oe_hold <= 2'd0; n_valid <= 1'b0; re_pend <= 1'b0;
            init_n <= INIT_CLOCKS; init_refs <= 4'd0; ist <= 2'd0; wait_n <= 3'd0;
            open <= 1'b0; busy <= 1'b0; ref_pend <= 1'b0; rv <= 0; rl <= 0;
        end else if (!ready) begin
            // Power-up: NOPs for 200 µs, precharge all, eight refreshes, the mode register
            if (wait_n != 3'd0) wait_n <= wait_n - 3'd1;
            else case (ist)
                2'd0: if (init_n != 16'd0) init_n <= init_n - 16'd1;
                      else begin cmd <= C_PRE; a <= 13'h0400; open <= 1'b0; wait_n <= T_RP - 1; ist <= 2'd1; end
                2'd1: begin
                    cmd <= C_REF; wait_n <= T_RC - 1; init_refs <= init_refs + 4'd1;
                    if (init_refs == N_INIT_REF - 1) ist <= 2'd2;
                end
                2'd2: begin cmd <= C_MRS; a <= MODE; ba <= 2'd0; wait_n <= T_MRD - 1; ist <= 2'd3; end
                2'd3: begin ready <= 1'b1; dqm <= 1'b0; ref_t <= REFI - 1; ref_pend <= 1'b0; end
            endcase
        end else begin
            if (ref_t == 10'd0) begin
                ref_t <= REFI - 1;
                ref_pend <= 1'b1;
            end else
                ref_t <= ref_t - 10'd1;

            if (busy) begin
                // One word of the block; the next block, if taken, carries straight on
                cmd <= bwe ? C_WR : C_RD;
                a <= {bcol, wi};  // A10 low: no auto-precharge
                ba <= open_bank;
                dq_o <= wbuf[15:0];
                wbuf <= {16'd0, wbuf[127:16]};
                if (bwe) dqm_w <= ~wbe[1:0];
                wbe <= {2'b11, wbe[15:2]};
                wi <= wi + 3'd1;
                if (bwe)
                    pre_gap <= T_WR - 1;
                else begin
                    rtw <= T_RTW - 1;
                    rv[0] <= 1'b1;
                    rl[0] <= wi == 3'd7;
                end
                if (wi == 3'd7 && !take) busy <= 1'b0;
            end else if (wait_n != 3'd0)
                wait_n <= wait_n - 3'd1;
            else if (re_pend) begin
                if (tras == 3'd0 && pre_gap == 2'd0 && dq_t && rv == 0) begin
                    ready <= 1'b0; re_pend <= 1'b0; ist <= 2'd0; init_n <= 16'd0; init_refs <= 4'd0;
                end
            end else if (ref_pend || (n_valid && !hit)) begin
                if (open) begin
                    if (tras == 3'd0 && pre_gap == 2'd0) begin
                        cmd <= C_PRE; a <= 13'h0400; open <= 1'b0; wait_n <= T_RP - 1;
                    end
                end else if (ref_pend) begin
                    cmd <= C_REF; ref_pend <= 1'b0; wait_n <= T_RC - 1;
                end else begin
                    cmd <= C_ACT; a <= q_row; ba <= q_bank;
                    open <= 1'b1; open_row <= q_row; open_bank <= q_bank; match <= 1'b1;
                    wait_n <= T_RCD - 1; tras <= T_RAS - 1;
                end
            end

            if (take) begin
                n_valid <= 1'b0;
                busy <= 1'b1;
                bwe <= n_we;
                bcol <= q_col;
                if (n_we) begin wbuf <= n_wdata; wbe <= n_be; end
            end

            // The data enable: on from the clock a write block is taken, off two clocks after its last WRITE
            if (busy && bwe) begin
                dq_t <= 1'b0;
                oe_hold <= 2'd2;
            end else if (take && n_we)
                dq_t <= 1'b0;
            else if (oe_hold != 2'd0)
                oe_hold <= oe_hold - 2'd1;
            else
                dq_t <= 1'b1;
        end
    end
endmodule

`default_nettype wire
