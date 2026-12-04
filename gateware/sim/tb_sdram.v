// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// sdram.v on its own with the SDRAM model, its block port driven by bench_sdram.py. Clocks, I/O cells and traces as
// on the card (tb_card.v).

`timescale 1ns/1ps
`default_nettype none

module tb_sdram;
    reg clk25 = 1'b0;
    always #20 clk25 = ~clk25;
    wire clk, clk_sdram, locked, rst;
    pll_100 pll (.clk25(clk25), .clk(clk), .clk_sdram(clk_sdram), .locked(locked), .step(1'b0));
    reset_sync rs (.clk(clk), .locked(locked), .rst(rst));

    reg          req_valid = 1'b0, req_we = 1'b0, reinit = 1'b0;
    reg  [20:0]  req_addr = 21'd0;
    reg  [127:0] req_wdata = 128'd0;
    wire         ready, req_ready, rd_valid;
    wire [127:0] rd_data;

    wire SDRAM_CLK, SDRAM_CKE, SDRAM_CS_N, SDRAM_RAS_N, SDRAM_CAS_N, SDRAM_WE_N;
    wire [12:0] SDRAM_A;
    wire [1:0] SDRAM_BA, SDRAM_DQM;
    wire [15:0] SDRAM_DQ;
    sdram #(.COLS(512), .INIT_CLOCKS(2010)) sd (
        .clk(clk), .clk_sdram(clk_sdram), .rst(rst), .reinit(reinit), .ready(ready),
        .req_valid(req_valid), .req_ready(req_ready), .req_we(req_we), .req_addr(req_addr),
        .req_wdata(req_wdata), .req_be(16'hFFFF), .rd_valid(rd_valid), .rd_data(rd_data),
        .SDRAM_CLK(SDRAM_CLK), .SDRAM_CKE(SDRAM_CKE), .SDRAM_CS_N(SDRAM_CS_N), .SDRAM_RAS_N(SDRAM_RAS_N),
        .SDRAM_CAS_N(SDRAM_CAS_N), .SDRAM_WE_N(SDRAM_WE_N), .SDRAM_A(SDRAM_A), .SDRAM_BA(SDRAM_BA),
        .SDRAM_DQM(SDRAM_DQM), .SDRAM_DQ(SDRAM_DQ)
    );

    wire sd_clk, sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n;
    wire [12:0] sd_a;
    wire [1:0] sd_ba, sd_dqm;
    assign #0.2 {sd_clk, sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n, sd_a, sd_ba, sd_dqm} =
        {SDRAM_CLK, SDRAM_CKE, SDRAM_CS_N, SDRAM_RAS_N, SDRAM_CAS_N, SDRAM_WE_N, SDRAM_A, SDRAM_BA, SDRAM_DQM};
    is42s16 #(.COLS(512), .T_INIT(20000.0)) sdram (
        .CLK(sd_clk), .CKE(sd_cke), .CS_N(sd_cs_n), .RAS_N(sd_ras_n), .CAS_N(sd_cas_n), .WE_N(sd_we_n),
        .A(sd_a), .BA(sd_ba), .DQM(sd_dqm), .DQ(SDRAM_DQ)
    );
    integer dq_clash = 0;
    always @(sd.dq_t or sdram.drv) if (!sd.dq_t && sdram.drv) dq_clash = dq_clash + 1;
endmodule

`default_nettype wire
