// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The bench: the card (carrier.v from the schematic, the analyzer's RTL, or with ROLE_215 the 215 role's) in a
// Multibus slot. Python (bench_card.py, bench_215.py) plays the rest of the bus through the *_lo registers, the
// power rails, and the FPGA's configuration.
//
// Bus lines are pulled up, as the backplane's terminations do, and pulled low by setting their *_lo register.
// BCLK/ and CCLK/ come from clock sources here; BPRN/ from the slot above (bprn_oe, bprn_drv), else the card's
// own pull-up. The FPGA's outputs float, with its weak configuration pull-down, until `cfg`; CLK25 runs from then.

`timescale 1ns/1ps
`default_nettype none

module tb_card;
    // rails
    reg vcc3v3 = 1'b0, vcc5 = 1'b0;
    wire GND = 1'b0, VCC3V3 = vcc3v3, VCC5_A = vcc5, VCC5_B = vcc5, VCC5_MOD = 1'b0;

    // Other boards (bench_card.py's agents), 1 = the line low: the bus owner's address, data, command and LOCK/; the
    // slaves' read data and XACK/; each other master's BUSY/ and CBRQ/, and its priority pins (the card's BPRN/ is
    // bprn_drv). A tri-state driver's high is the termination's.
    reg  [19:0] om_a = 20'd0;
    reg         om_a_oe = 1'b0, om_bhen = 1'b0, om_lock = 1'b0;
    reg  [15:0] om_d = 16'd0, om_d_oe = 16'd0, sl_d = 16'd0, sl_d_oe = 16'd0;
    reg  [4:0]  om_cmd = 5'd0;  // MRDC/, MWTC/, IORC/, IOWC/, INTA/
    reg         sl_xack = 1'b0;
    reg         m0_busy = 1'b0, m0_cbrq = 1'b0, m1_busy = 1'b0, m1_cbrq = 1'b0;
    reg         m0_BPRN_n = 1'b1, m0_BPRO_n = 1'b1, m0_BREQ_n = 1'b1;
    reg         m1_BPRN_n = 1'b1, m1_BPRO_n = 1'b1, m1_BREQ_n = 1'b1;

    // P1: open-collector and tri-state lines, terminated
    tri1 ADR0_n; reg ADR0_lo = 1'b0; assign ADR0_n = (ADR0_lo || om_a_oe && om_a[0]) ? 1'b0 : 1'bz;
    tri1 ADR10_n; reg ADR10_lo = 1'b0; assign ADR10_n = (ADR10_lo || om_a_oe && om_a[16]) ? 1'b0 : 1'bz;
    tri1 ADR11_n; reg ADR11_lo = 1'b0; assign ADR11_n = (ADR11_lo || om_a_oe && om_a[17]) ? 1'b0 : 1'bz;
    tri1 ADR12_n; reg ADR12_lo = 1'b0; assign ADR12_n = (ADR12_lo || om_a_oe && om_a[18]) ? 1'b0 : 1'bz;
    tri1 ADR13_n; reg ADR13_lo = 1'b0; assign ADR13_n = (ADR13_lo || om_a_oe && om_a[19]) ? 1'b0 : 1'bz;
    tri1 ADR1_n; reg ADR1_lo = 1'b0; assign ADR1_n = (ADR1_lo || om_a_oe && om_a[1]) ? 1'b0 : 1'bz;
    tri1 ADR2_n; reg ADR2_lo = 1'b0; assign ADR2_n = (ADR2_lo || om_a_oe && om_a[2]) ? 1'b0 : 1'bz;
    tri1 ADR3_n; reg ADR3_lo = 1'b0; assign ADR3_n = (ADR3_lo || om_a_oe && om_a[3]) ? 1'b0 : 1'bz;
    tri1 ADR4_n; reg ADR4_lo = 1'b0; assign ADR4_n = (ADR4_lo || om_a_oe && om_a[4]) ? 1'b0 : 1'bz;
    tri1 ADR5_n; reg ADR5_lo = 1'b0; assign ADR5_n = (ADR5_lo || om_a_oe && om_a[5]) ? 1'b0 : 1'bz;
    tri1 ADR6_n; reg ADR6_lo = 1'b0; assign ADR6_n = (ADR6_lo || om_a_oe && om_a[6]) ? 1'b0 : 1'bz;
    tri1 ADR7_n; reg ADR7_lo = 1'b0; assign ADR7_n = (ADR7_lo || om_a_oe && om_a[7]) ? 1'b0 : 1'bz;
    tri1 ADR8_n; reg ADR8_lo = 1'b0; assign ADR8_n = (ADR8_lo || om_a_oe && om_a[8]) ? 1'b0 : 1'bz;
    tri1 ADR9_n; reg ADR9_lo = 1'b0; assign ADR9_n = (ADR9_lo || om_a_oe && om_a[9]) ? 1'b0 : 1'bz;
    tri1 ADRA_n; reg ADRA_lo = 1'b0; assign ADRA_n = (ADRA_lo || om_a_oe && om_a[10]) ? 1'b0 : 1'bz;
    tri1 ADRB_n; reg ADRB_lo = 1'b0; assign ADRB_n = (ADRB_lo || om_a_oe && om_a[11]) ? 1'b0 : 1'bz;
    tri1 ADRC_n; reg ADRC_lo = 1'b0; assign ADRC_n = (ADRC_lo || om_a_oe && om_a[12]) ? 1'b0 : 1'bz;
    tri1 ADRD_n; reg ADRD_lo = 1'b0; assign ADRD_n = (ADRD_lo || om_a_oe && om_a[13]) ? 1'b0 : 1'bz;
    tri1 ADRE_n; reg ADRE_lo = 1'b0; assign ADRE_n = (ADRE_lo || om_a_oe && om_a[14]) ? 1'b0 : 1'bz;
    tri1 ADRF_n; reg ADRF_lo = 1'b0; assign ADRF_n = (ADRF_lo || om_a_oe && om_a[15]) ? 1'b0 : 1'bz;
    tri1 BHEN_n; reg BHEN_lo = 1'b0; assign BHEN_n = (BHEN_lo || om_a_oe && om_bhen) ? 1'b0 : 1'bz;
    tri1 BUSY_n; reg BUSY_lo = 1'b0; assign BUSY_n = (BUSY_lo || m0_busy || m1_busy) ? 1'b0 : 1'bz;
    tri1 CBRQ_n; reg CBRQ_lo = 1'b0; assign CBRQ_n = (CBRQ_lo || m0_cbrq || m1_cbrq) ? 1'b0 : 1'bz;
    tri1 DAT0_n; reg DAT0_lo = 1'b0; assign DAT0_n = (DAT0_lo || om_d_oe[0] && om_d[0] || sl_d_oe[0] && sl_d[0]) ? 1'b0 : 1'bz;
    tri1 DAT1_n; reg DAT1_lo = 1'b0; assign DAT1_n = (DAT1_lo || om_d_oe[1] && om_d[1] || sl_d_oe[1] && sl_d[1]) ? 1'b0 : 1'bz;
    tri1 DAT2_n; reg DAT2_lo = 1'b0; assign DAT2_n = (DAT2_lo || om_d_oe[2] && om_d[2] || sl_d_oe[2] && sl_d[2]) ? 1'b0 : 1'bz;
    tri1 DAT3_n; reg DAT3_lo = 1'b0; assign DAT3_n = (DAT3_lo || om_d_oe[3] && om_d[3] || sl_d_oe[3] && sl_d[3]) ? 1'b0 : 1'bz;
    tri1 DAT4_n; reg DAT4_lo = 1'b0; assign DAT4_n = (DAT4_lo || om_d_oe[4] && om_d[4] || sl_d_oe[4] && sl_d[4]) ? 1'b0 : 1'bz;
    tri1 DAT5_n; reg DAT5_lo = 1'b0; assign DAT5_n = (DAT5_lo || om_d_oe[5] && om_d[5] || sl_d_oe[5] && sl_d[5]) ? 1'b0 : 1'bz;
    tri1 DAT6_n; reg DAT6_lo = 1'b0; assign DAT6_n = (DAT6_lo || om_d_oe[6] && om_d[6] || sl_d_oe[6] && sl_d[6]) ? 1'b0 : 1'bz;
    tri1 DAT7_n; reg DAT7_lo = 1'b0; assign DAT7_n = (DAT7_lo || om_d_oe[7] && om_d[7] || sl_d_oe[7] && sl_d[7]) ? 1'b0 : 1'bz;
    tri1 DAT8_n; reg DAT8_lo = 1'b0; assign DAT8_n = (DAT8_lo || om_d_oe[8] && om_d[8] || sl_d_oe[8] && sl_d[8]) ? 1'b0 : 1'bz;
    tri1 DAT9_n; reg DAT9_lo = 1'b0; assign DAT9_n = (DAT9_lo || om_d_oe[9] && om_d[9] || sl_d_oe[9] && sl_d[9]) ? 1'b0 : 1'bz;
    tri1 DATA_n; reg DATA_lo = 1'b0; assign DATA_n = (DATA_lo || om_d_oe[10] && om_d[10] || sl_d_oe[10] && sl_d[10]) ? 1'b0 : 1'bz;
    tri1 DATB_n; reg DATB_lo = 1'b0; assign DATB_n = (DATB_lo || om_d_oe[11] && om_d[11] || sl_d_oe[11] && sl_d[11]) ? 1'b0 : 1'bz;
    tri1 DATC_n; reg DATC_lo = 1'b0; assign DATC_n = (DATC_lo || om_d_oe[12] && om_d[12] || sl_d_oe[12] && sl_d[12]) ? 1'b0 : 1'bz;
    tri1 DATD_n; reg DATD_lo = 1'b0; assign DATD_n = (DATD_lo || om_d_oe[13] && om_d[13] || sl_d_oe[13] && sl_d[13]) ? 1'b0 : 1'bz;
    tri1 DATE_n; reg DATE_lo = 1'b0; assign DATE_n = (DATE_lo || om_d_oe[14] && om_d[14] || sl_d_oe[14] && sl_d[14]) ? 1'b0 : 1'bz;
    tri1 DATF_n; reg DATF_lo = 1'b0; assign DATF_n = (DATF_lo || om_d_oe[15] && om_d[15] || sl_d_oe[15] && sl_d[15]) ? 1'b0 : 1'bz;
    tri1 INH1_n; reg INH1_lo = 1'b0; assign INH1_n = INH1_lo ? 1'b0 : 1'bz;
    tri1 INH2_n; reg INH2_lo = 1'b0; assign INH2_n = INH2_lo ? 1'b0 : 1'bz;
    tri1 INIT_n; reg INIT_lo = 1'b0; assign INIT_n = INIT_lo ? 1'b0 : 1'bz;
    tri1 INT0_n; reg INT0_lo = 1'b0; assign INT0_n = INT0_lo ? 1'b0 : 1'bz;
    tri1 INT1_n; reg INT1_lo = 1'b0; assign INT1_n = INT1_lo ? 1'b0 : 1'bz;
    tri1 INT2_n; reg INT2_lo = 1'b0; assign INT2_n = INT2_lo ? 1'b0 : 1'bz;
    tri1 INT3_n; reg INT3_lo = 1'b0; assign INT3_n = INT3_lo ? 1'b0 : 1'bz;
    tri1 INT4_n; reg INT4_lo = 1'b0; assign INT4_n = INT4_lo ? 1'b0 : 1'bz;
    tri1 INT5_n; reg INT5_lo = 1'b0; assign INT5_n = INT5_lo ? 1'b0 : 1'bz;
    tri1 INT6_n; reg INT6_lo = 1'b0; assign INT6_n = INT6_lo ? 1'b0 : 1'bz;
    tri1 INT7_n; reg INT7_lo = 1'b0; assign INT7_n = INT7_lo ? 1'b0 : 1'bz;
    tri1 INTA_n; reg INTA_lo = 1'b0; assign INTA_n = (INTA_lo || om_cmd[4]) ? 1'b0 : 1'bz;
    tri1 IORC_n; reg IORC_lo = 1'b0; assign IORC_n = (IORC_lo || om_cmd[2]) ? 1'b0 : 1'bz;
    tri1 IOWC_n; reg IOWC_lo = 1'b0; assign IOWC_n = (IOWC_lo || om_cmd[3]) ? 1'b0 : 1'bz;
    tri1 LOCK_n; reg LOCK_lo = 1'b0; assign LOCK_n = (LOCK_lo || om_lock) ? 1'b0 : 1'bz;
    tri1 MRDC_n; reg MRDC_lo = 1'b0; assign MRDC_n = (MRDC_lo || om_cmd[0]) ? 1'b0 : 1'bz;
    tri1 MWTC_n; reg MWTC_lo = 1'b0; assign MWTC_n = (MWTC_lo || om_cmd[1]) ? 1'b0 : 1'bz;
    tri1 XACK_n; reg XACK_lo = 1'b0; assign XACK_n = (XACK_lo || sl_xack) ? 1'b0 : 1'bz;

    wire [19:0] ADR_n = {ADR13_n, ADR12_n, ADR11_n, ADR10_n, ADRF_n, ADRE_n, ADRD_n, ADRC_n, ADRB_n, ADRA_n, ADR9_n, ADR8_n, ADR7_n, ADR6_n, ADR5_n, ADR4_n, ADR3_n, ADR2_n, ADR1_n, ADR0_n};
    wire [15:0] DAT_n = {DATF_n, DATE_n, DATD_n, DATC_n, DATB_n, DATA_n, DAT9_n, DAT8_n, DAT7_n, DAT6_n, DAT5_n, DAT4_n, DAT3_n, DAT2_n, DAT1_n, DAT0_n};

    // the clocks: totem-pole sources at one end of the backplane
    reg bclk_on = 1'b0, bclk_src = 1'b1, cclk_on = 1'b0, cclk_src = 1'b1;
    tri1 BCLK_n, CCLK_n;
    assign BCLK_n = bclk_on ? bclk_src : 1'bz;
    assign CCLK_n = cclk_on ? cclk_src : 1'bz;

    // arbitration: BPRN/ from the slot above, BPRO/ and BREQ/ from the card
    reg bprn_oe = 1'b0, bprn_drv = 1'b1;
    wire BPRN_n, BPRO_n, BREQ_n;
    assign BPRN_n = bprn_oe ? bprn_drv : 1'bz;

    // the FPGA's pins
    wire A20, D0, D1, D2, D3, A21, D4, A22, D5, D6, A23, D7, EXP0, D8, EXP1, D9, EXP2, D10, EXP3, D11, EXP4, D12, EXP5, D13, EXP6, D14, EXP7, D15, EXP8, A0, A5, A1, A6, A2, A7, A3, A8, A4, A9, EXP9, A10, EXP10, A11, EXP11, A12, EXP12, A13, EXP13, A14, EXP14, A15, EXP15, A16, EXP16, A17, EXP17, A18, EXP18, EXP21, A19, EXP22, BHEN, XACK_IN, LOCK, BUSY_IN, INTA, BPRN_IN, BCLK_IN, CCLK_IN, MRDC, INIT_IN, MWTC, CBRQ_IN, IORC, INH1_IN, IOWC, EXP19, BUF_OE_N, EXP20, BREQ_N, SR_STB, INH2_IN, SR_DIN, SR_DOUT, SR_CLK, DAT_DIR, XACK_EN, BUSY_EN, CBRQ_EN, EXP26, EXP23, EXP28, EXP24, INH1_EN, INH2_EN, REQ, EXP25, BCLK_OUT, EXP27, CCLK_OUT, EXP29, BCLK_EN, EXP30, CCLK_EN, INIT_EN, MASTER;
    reg cfg = 1'b0;     // the FPGA configured: its outputs driven, CLK25 running
    reg clk25 = 1'b0;
    always #20 if (cfg) clk25 = ~clk25;

    carrier c (
        .ADR0_n(ADR0_n), .ADR10_n(ADR10_n), .ADR11_n(ADR11_n), .ADR12_n(ADR12_n), .ADR13_n(ADR13_n),
        .ADR1_n(ADR1_n), .ADR2_n(ADR2_n), .ADR3_n(ADR3_n), .ADR4_n(ADR4_n), .ADR5_n(ADR5_n), .ADR6_n(ADR6_n),
        .ADR7_n(ADR7_n), .ADR8_n(ADR8_n), .ADR9_n(ADR9_n), .ADRA_n(ADRA_n), .ADRB_n(ADRB_n), .ADRC_n(ADRC_n),
        .ADRD_n(ADRD_n), .ADRE_n(ADRE_n), .ADRF_n(ADRF_n), .BCLK_n(BCLK_n), .BHEN_n(BHEN_n), .BPRN_n(BPRN_n),
        .BPRO_n(BPRO_n), .BREQ_n(BREQ_n), .BUSY_n(BUSY_n), .CBRQ_n(CBRQ_n), .CCLK_n(CCLK_n), .DAT0_n(DAT0_n),
        .DAT1_n(DAT1_n), .DAT2_n(DAT2_n), .DAT3_n(DAT3_n), .DAT4_n(DAT4_n), .DAT5_n(DAT5_n), .DAT6_n(DAT6_n),
        .DAT7_n(DAT7_n), .DAT8_n(DAT8_n), .DAT9_n(DAT9_n), .DATA_n(DATA_n), .DATB_n(DATB_n), .DATC_n(DATC_n),
        .DATD_n(DATD_n), .DATE_n(DATE_n), .DATF_n(DATF_n), .INH1_n(INH1_n), .INH2_n(INH2_n), .INIT_n(INIT_n),
        .INT0_n(INT0_n), .INT1_n(INT1_n), .INT2_n(INT2_n), .INT3_n(INT3_n), .INT4_n(INT4_n), .INT5_n(INT5_n),
        .INT6_n(INT6_n), .INT7_n(INT7_n), .INTA_n(INTA_n), .IORC_n(IORC_n), .IOWC_n(IOWC_n), .LOCK_n(LOCK_n),
        .MRDC_n(MRDC_n), .MWTC_n(MWTC_n), .XACK_n(XACK_n), .A20(A20), .D0(D0), .D1(D1), .D2(D2), .D3(D3), .A21(A21),
        .D4(D4), .A22(A22), .D5(D5), .D6(D6), .A23(A23), .D7(D7), .EXP0(EXP0), .D8(D8), .EXP1(EXP1), .D9(D9),
        .EXP2(EXP2), .D10(D10), .EXP3(EXP3), .D11(D11), .EXP4(EXP4), .D12(D12), .EXP5(EXP5), .D13(D13), .EXP6(EXP6),
        .D14(D14), .EXP7(EXP7), .D15(D15), .EXP8(EXP8), .A0(A0), .A5(A5), .A1(A1), .A6(A6), .A2(A2), .A7(A7),
        .A3(A3), .A8(A8), .A4(A4), .A9(A9), .EXP9(EXP9), .A10(A10), .EXP10(EXP10), .A11(A11), .EXP11(EXP11),
        .A12(A12), .EXP12(EXP12), .A13(A13), .EXP13(EXP13), .A14(A14), .EXP14(EXP14), .A15(A15), .EXP15(EXP15),
        .A16(A16), .EXP16(EXP16), .A17(A17), .EXP17(EXP17), .A18(A18), .EXP18(EXP18), .EXP21(EXP21), .A19(A19),
        .EXP22(EXP22), .BHEN(BHEN), .XACK_IN(XACK_IN), .LOCK(LOCK), .BUSY_IN(BUSY_IN), .INTA(INTA),
        .BPRN_IN(BPRN_IN), .BCLK_IN(BCLK_IN), .CCLK_IN(CCLK_IN), .MRDC(MRDC), .INIT_IN(INIT_IN), .MWTC(MWTC),
        .CBRQ_IN(CBRQ_IN), .IORC(IORC), .INH1_IN(INH1_IN), .IOWC(IOWC), .EXP19(EXP19), .BUF_OE_N(BUF_OE_N),
        .EXP20(EXP20), .BREQ_N(BREQ_N), .SR_STB(SR_STB), .INH2_IN(INH2_IN), .SR_DIN(SR_DIN), .SR_DOUT(SR_DOUT),
        .SR_CLK(SR_CLK), .DAT_DIR(DAT_DIR), .XACK_EN(XACK_EN), .BUSY_EN(BUSY_EN), .CBRQ_EN(CBRQ_EN), .EXP26(EXP26),
        .EXP23(EXP23), .EXP28(EXP28), .EXP24(EXP24), .INH1_EN(INH1_EN), .INH2_EN(INH2_EN), .REQ(REQ), .EXP25(EXP25),
        .BCLK_OUT(BCLK_OUT), .EXP27(EXP27), .CCLK_OUT(CCLK_OUT), .EXP29(EXP29), .BCLK_EN(BCLK_EN), .EXP30(EXP30),
        .CCLK_EN(CCLK_EN), .INIT_EN(INIT_EN), .MASTER(MASTER), .GND(GND), .VCC3V3(VCC3V3), .VCC5_A(VCC5_A),
        .VCC5_B(VCC5_B), .VCC5_MOD(VCC5_MOD)
    );

    // Outputs: driven once configured; before that, the ECP5's weak pull-down (DS Table 3.7)
    wire f_BUF_OE_N; assign BUF_OE_N = cfg ? f_BUF_OE_N : 1'bz; assign (highz1, weak0) BUF_OE_N = cfg ? 1'bz : 1'b0;
    wire f_BREQ_N; assign BREQ_N = cfg ? f_BREQ_N : 1'bz; assign (highz1, weak0) BREQ_N = cfg ? 1'bz : 1'b0;
    wire f_SR_STB; assign SR_STB = cfg ? f_SR_STB : 1'bz; assign (highz1, weak0) SR_STB = cfg ? 1'bz : 1'b0;
    wire f_SR_DOUT; assign SR_DOUT = cfg ? f_SR_DOUT : 1'bz; assign (highz1, weak0) SR_DOUT = cfg ? 1'bz : 1'b0;
    wire f_SR_CLK; assign SR_CLK = cfg ? f_SR_CLK : 1'bz; assign (highz1, weak0) SR_CLK = cfg ? 1'bz : 1'b0;
    wire f_DAT_DIR; assign DAT_DIR = cfg ? f_DAT_DIR : 1'bz; assign (highz1, weak0) DAT_DIR = cfg ? 1'bz : 1'b0;
    wire f_XACK_EN; assign XACK_EN = cfg ? f_XACK_EN : 1'bz; assign (highz1, weak0) XACK_EN = cfg ? 1'bz : 1'b0;
    wire f_BUSY_EN; assign BUSY_EN = cfg ? f_BUSY_EN : 1'bz; assign (highz1, weak0) BUSY_EN = cfg ? 1'bz : 1'b0;
    wire f_CBRQ_EN; assign CBRQ_EN = cfg ? f_CBRQ_EN : 1'bz; assign (highz1, weak0) CBRQ_EN = cfg ? 1'bz : 1'b0;
    wire f_INH1_EN; assign INH1_EN = cfg ? f_INH1_EN : 1'bz; assign (highz1, weak0) INH1_EN = cfg ? 1'bz : 1'b0;
    wire f_INH2_EN; assign INH2_EN = cfg ? f_INH2_EN : 1'bz; assign (highz1, weak0) INH2_EN = cfg ? 1'bz : 1'b0;
    wire f_REQ; assign REQ = cfg ? f_REQ : 1'bz; assign (highz1, weak0) REQ = cfg ? 1'bz : 1'b0;
    wire f_BCLK_OUT; assign BCLK_OUT = cfg ? f_BCLK_OUT : 1'bz; assign (highz1, weak0) BCLK_OUT = cfg ? 1'bz : 1'b0;
    wire f_CCLK_OUT; assign CCLK_OUT = cfg ? f_CCLK_OUT : 1'bz; assign (highz1, weak0) CCLK_OUT = cfg ? 1'bz : 1'b0;
    wire f_BCLK_EN; assign BCLK_EN = cfg ? f_BCLK_EN : 1'bz; assign (highz1, weak0) BCLK_EN = cfg ? 1'bz : 1'b0;
    wire f_CCLK_EN; assign CCLK_EN = cfg ? f_CCLK_EN : 1'bz; assign (highz1, weak0) CCLK_EN = cfg ? 1'bz : 1'b0;
    wire f_INIT_EN; assign INIT_EN = cfg ? f_INIT_EN : 1'bz; assign (highz1, weak0) INIT_EN = cfg ? 1'bz : 1'b0;
    wire f_MASTER; assign MASTER = cfg ? f_MASTER : 1'bz; assign (highz1, weak0) MASTER = cfg ? 1'bz : 1'b0;
    // Expansion pins: the LPF's weak pulls (A20-A23 up, the rest down); no adapter fitted
    assign (weak1, highz0) A20 = 1'b1;
    assign (weak1, highz0) A21 = 1'b1;
    assign (weak1, highz0) A22 = 1'b1;
    assign (weak1, highz0) A23 = 1'b1;
    assign (highz1, weak0) EXP0 = 1'b0;
    assign (highz1, weak0) EXP1 = 1'b0;
    assign (highz1, weak0) EXP2 = 1'b0;
    assign (highz1, weak0) EXP3 = 1'b0;
    assign (highz1, weak0) EXP4 = 1'b0;
    assign (highz1, weak0) EXP5 = 1'b0;
    assign (highz1, weak0) EXP6 = 1'b0;
    assign (highz1, weak0) EXP7 = 1'b0;
    assign (highz1, weak0) EXP8 = 1'b0;
    assign (highz1, weak0) EXP9 = 1'b0;
    assign (highz1, weak0) EXP10 = 1'b0;
    assign (highz1, weak0) EXP11 = 1'b0;
    assign (highz1, weak0) EXP12 = 1'b0;
    assign (highz1, weak0) EXP13 = 1'b0;
    assign (highz1, weak0) EXP14 = 1'b0;
    assign (highz1, weak0) EXP15 = 1'b0;
    assign (highz1, weak0) EXP16 = 1'b0;
    assign (highz1, weak0) EXP17 = 1'b0;
    assign (highz1, weak0) EXP18 = 1'b0;
    assign (highz1, weak0) EXP21 = 1'b0;
    assign (highz1, weak0) EXP22 = 1'b0;
    assign (highz1, weak0) EXP19 = 1'b0;
    assign (highz1, weak0) EXP20 = 1'b0;
    assign (highz1, weak0) EXP26 = 1'b0;
    assign (highz1, weak0) EXP23 = 1'b0;
    assign (highz1, weak0) EXP28 = 1'b0;
    assign (highz1, weak0) EXP24 = 1'b0;
    assign (highz1, weak0) EXP25 = 1'b0;
    assign (highz1, weak0) EXP27 = 1'b0;
    assign (highz1, weak0) EXP29 = 1'b0;
    assign (highz1, weak0) EXP30 = 1'b0;

`ifdef ROLE_215
    // The 215 role (ROLE_215) with the NRM's CSU (CSU 1): the microSD in SPI mode is bench_215.py's (mc_*: its DAT0 on
    // mc_miso while it drives it; the card's pull-ups otherwise); start-up at 25 MHz instead of 400 kHz, the serial
    // port at 25 Mbaud, 20 us of SDRAM power-up instead of 200.
    wire UART_TX, LED_R, LED_G, LED_B, SD_CLK, SD_CMD;
    wire SDRAM_CLK, SDRAM_CKE, SDRAM_CS_N, SDRAM_RAS_N, SDRAM_CAS_N, SDRAM_WE_N;
    wire [12:0] SDRAM_A;
    wire [1:0] SDRAM_BA, SDRAM_DQM;
    wire [15:0] SDRAM_DQ;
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
    always @(fpga.sdr.dq_t or sdram.drv) if (!fpga.sdr.dq_t && sdram.drv) dq_clash = dq_clash + 1;
    tri1 [3:0] SD_D;
    reg mc_miso = 1'b1, mc_miso_oe = 1'b0;
    assign SD_D[0] = mc_miso_oe ? mc_miso : 1'bz;
    wire mc_cs_n = SD_D[3], mc_mosi = SD_CMD;
    i215_top #(.CSU(1), .SD_HALF_SLOW(2), .SD_INIT_LOOPS(20), .SD_RETRY(20000), .UART_DIV(4), .SDRAM_INIT(2010)) fpga (
        .CLK25(clk25), .LED_R(LED_R), .LED_G(LED_G), .LED_B(LED_B), .UART_TX(UART_TX), .UART_RX(1'b1),
        .SD_CLK(SD_CLK), .SD_CMD(SD_CMD), .SD_D(SD_D),
        .SDRAM_CLK(SDRAM_CLK), .SDRAM_CKE(SDRAM_CKE), .SDRAM_CS_N(SDRAM_CS_N), .SDRAM_RAS_N(SDRAM_RAS_N),
        .SDRAM_CAS_N(SDRAM_CAS_N), .SDRAM_WE_N(SDRAM_WE_N), .SDRAM_A(SDRAM_A), .SDRAM_BA(SDRAM_BA),
        .SDRAM_DQM(SDRAM_DQM), .SDRAM_DQ(SDRAM_DQ),
        .A({A23, A22, A21, A20, A19, A18, A17, A16, A15, A14, A13, A12, A11, A10, A9, A8, A7, A6, A5, A4, A3, A2, A1, A0}),
        .D({D15, D14, D13, D12, D11, D10, D9, D8, D7, D6, D5, D4, D3, D2, D1, D0}),
        .BHEN(BHEN), .LOCK(LOCK), .INTA(INTA), .MRDC(MRDC), .MWTC(MWTC), .IORC(IORC), .IOWC(IOWC),
        .XACK_IN(XACK_IN), .BUSY_IN(BUSY_IN), .BPRN_IN(BPRN_IN), .BCLK_IN(BCLK_IN), .CCLK_IN(CCLK_IN),
        .INIT_IN(INIT_IN), .CBRQ_IN(CBRQ_IN), .INH1_IN(INH1_IN), .INH2_IN(INH2_IN), .SR_DIN(SR_DIN),
        .BUF_OE_N(f_BUF_OE_N), .BREQ_N(f_BREQ_N), .SR_STB(f_SR_STB), .SR_DOUT(f_SR_DOUT), .SR_CLK(f_SR_CLK),
        .DAT_DIR(f_DAT_DIR), .XACK_EN(f_XACK_EN), .BUSY_EN(f_BUSY_EN), .CBRQ_EN(f_CBRQ_EN), .INH1_EN(f_INH1_EN),
        .INH2_EN(f_INH2_EN), .REQ(f_REQ), .BCLK_OUT(f_BCLK_OUT), .CCLK_OUT(f_CCLK_OUT), .BCLK_EN(f_BCLK_EN),
        .CCLK_EN(f_CCLK_EN), .INIT_EN(f_INIT_EN), .MASTER(f_MASTER),
        .EXP({EXP30, EXP29, EXP28, EXP27, EXP26, EXP25, EXP24, EXP23, EXP22, EXP21, EXP20, EXP19, EXP18, EXP17, EXP16, EXP15, EXP14, EXP13, EXP12, EXP11, EXP10, EXP9, EXP8, EXP7, EXP6, EXP5, EXP4, EXP3, EXP2, EXP1, EXP0})
    );
`else
    wire UART_TX, SDRAM_CLK, SDRAM_CKE, SDRAM_CS_N, SDRAM_RAS_N, SDRAM_CAS_N, SDRAM_WE_N;
    wire LED_R, LED_G, LED_B;
    wire [12:0] SDRAM_A;
    wire [1:0] SDRAM_BA, SDRAM_DQM;
    wire [15:0] SDRAM_DQ;
    // The module's SDRAM, behind its traces: 0.2 ns each way (the model adds the DQ's return)
    wire sd_clk, sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n;
    wire [12:0] sd_a;
    wire [1:0] sd_ba, sd_dqm;
    assign #0.2 {sd_clk, sd_cke, sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n, sd_a, sd_ba, sd_dqm} =
        {SDRAM_CLK, SDRAM_CKE, SDRAM_CS_N, SDRAM_RAS_N, SDRAM_CAS_N, SDRAM_WE_N, SDRAM_A, SDRAM_BA, SDRAM_DQM};
    is42s16 #(.COLS(512), .T_INIT(20000.0)) sdram (
        .CLK(sd_clk), .CKE(sd_cke), .CS_N(sd_cs_n), .RAS_N(sd_ras_n), .CAS_N(sd_cas_n), .WE_N(sd_we_n),
        .A(sd_a), .BA(sd_ba), .DQM(sd_dqm), .DQ(SDRAM_DQ)
    );
    // Both driving DQ at once
    integer dq_clash = 0;
    always @(fpga.sd.dq_t or sdram.drv) if (!fpga.sd.dq_t && sdram.drv) dq_clash = dq_clash + 1;

    // 20 µs of SDRAM power-up instead of 200, the test over 300 blocks (rows in all four banks) instead of all,
    // BCLK/ and CCLK/ measured over 1024 periods instead of 2^20, and the serial port at 25 Mbaud instead of 1
    // (tb_uart.v has it at 1). The host (bench_card.py, with analyzer.py's protocol) sends on host_tx.
    reg host_tx = 1'b1;
    analyzer_top #(.SDRAM_COLS(512), .SDRAM_INIT(2010), .MEMTEST_BLOCKS(300), .CLK_WINDOW(10), .UART_DIV(4),
                   .STUCK_CLOCKS(20000)) fpga (
        .CLK25(clk25), .LED_R(LED_R), .LED_G(LED_G), .LED_B(LED_B), .UART_TX(UART_TX), .UART_RX(host_tx),
        .SDRAM_CLK(SDRAM_CLK), .SDRAM_CKE(SDRAM_CKE), .SDRAM_CS_N(SDRAM_CS_N), .SDRAM_RAS_N(SDRAM_RAS_N),
        .SDRAM_CAS_N(SDRAM_CAS_N), .SDRAM_WE_N(SDRAM_WE_N), .SDRAM_A(SDRAM_A), .SDRAM_BA(SDRAM_BA),
        .SDRAM_DQM(SDRAM_DQM), .SDRAM_DQ(SDRAM_DQ),
        .A({A23, A22, A21, A20, A19, A18, A17, A16, A15, A14, A13, A12, A11, A10, A9, A8, A7, A6, A5, A4, A3, A2, A1, A0}),
        .D({D15, D14, D13, D12, D11, D10, D9, D8, D7, D6, D5, D4, D3, D2, D1, D0}),
        .BHEN(BHEN), .LOCK(LOCK), .INTA(INTA), .MRDC(MRDC), .MWTC(MWTC), .IORC(IORC), .IOWC(IOWC),
        .XACK_IN(XACK_IN), .BUSY_IN(BUSY_IN), .BPRN_IN(BPRN_IN), .BCLK_IN(BCLK_IN), .CCLK_IN(CCLK_IN),
        .INIT_IN(INIT_IN), .CBRQ_IN(CBRQ_IN), .INH1_IN(INH1_IN), .INH2_IN(INH2_IN), .SR_DIN(SR_DIN),
        .BUF_OE_N(f_BUF_OE_N), .BREQ_N(f_BREQ_N), .SR_STB(f_SR_STB), .SR_DOUT(f_SR_DOUT), .SR_CLK(f_SR_CLK),
        .DAT_DIR(f_DAT_DIR), .XACK_EN(f_XACK_EN), .BUSY_EN(f_BUSY_EN), .CBRQ_EN(f_CBRQ_EN), .INH1_EN(f_INH1_EN),
        .INH2_EN(f_INH2_EN), .REQ(f_REQ), .BCLK_OUT(f_BCLK_OUT), .CCLK_OUT(f_CCLK_OUT), .BCLK_EN(f_BCLK_EN),
        .CCLK_EN(f_CCLK_EN), .INIT_EN(f_INIT_EN), .MASTER(f_MASTER),
        .EXP({EXP30, EXP29, EXP28, EXP27, EXP26, EXP25, EXP24, EXP23, EXP22, EXP21, EXP20, EXP19, EXP18, EXP17, EXP16, EXP15, EXP14, EXP13, EXP12, EXP11, EXP10, EXP9, EXP8, EXP7, EXP6, EXP5, EXP4, EXP3, EXP2, EXP1, EXP0})
    );

    // The trace as it goes to the SDRAM, for bench_card.py; and how many went anywhere but the next block. The bench
    // sets both back to 0 when it arms the trace again.
    reg [127:0] trace [0:8191];
    integer ntrace = 0, trace_misplaced = 0;
    always @(posedge fpga.clk)
        if (fpga.cap_req_valid && fpga.sd_req_ready && !fpga.mt_port) begin
            if (fpga.cap_req_addr != ntrace[20:0]) trace_misplaced = trace_misplaced + 1;
            if (ntrace < 8192) trace[ntrace] = fpga.cap_req_wdata;
            ntrace = ntrace + 1;
        end
`endif
endmodule

`default_nettype wire
