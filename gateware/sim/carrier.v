// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The carrier, from the schematic's netlist. Written by gen_carrier.py; don't edit.

module carrier (
    // P1
    inout wire ADR0_n,
    inout wire ADR10_n,
    inout wire ADR11_n,
    inout wire ADR12_n,
    inout wire ADR13_n,
    inout wire ADR1_n,
    inout wire ADR2_n,
    inout wire ADR3_n,
    inout wire ADR4_n,
    inout wire ADR5_n,
    inout wire ADR6_n,
    inout wire ADR7_n,
    inout wire ADR8_n,
    inout wire ADR9_n,
    inout wire ADRA_n,
    inout wire ADRB_n,
    inout wire ADRC_n,
    inout wire ADRD_n,
    inout wire ADRE_n,
    inout wire ADRF_n,
    inout wire BCLK_n,
    inout wire BHEN_n,
    inout wire BPRN_n,
    inout wire BPRO_n,
    inout wire BREQ_n,
    inout wire BUSY_n,
    inout wire CBRQ_n,
    inout wire CCLK_n,
    inout wire DAT0_n,
    inout wire DAT1_n,
    inout wire DAT2_n,
    inout wire DAT3_n,
    inout wire DAT4_n,
    inout wire DAT5_n,
    inout wire DAT6_n,
    inout wire DAT7_n,
    inout wire DAT8_n,
    inout wire DAT9_n,
    inout wire DATA_n,
    inout wire DATB_n,
    inout wire DATC_n,
    inout wire DATD_n,
    inout wire DATE_n,
    inout wire DATF_n,
    inout wire INH1_n,
    inout wire INH2_n,
    inout wire INIT_n,
    inout wire INT0_n,
    inout wire INT1_n,
    inout wire INT2_n,
    inout wire INT3_n,
    inout wire INT4_n,
    inout wire INT5_n,
    inout wire INT6_n,
    inout wire INT7_n,
    inout wire INTA_n,
    inout wire IORC_n,
    inout wire IOWC_n,
    inout wire LOCK_n,
    inout wire MRDC_n,
    inout wire MWTC_n,
    inout wire XACK_n,
    // the FPGA's pins (hardware/fpga-pins.csv)
    inout wire A20,
    inout wire D0,
    inout wire D1,
    inout wire D2,
    inout wire D3,
    inout wire A21,
    inout wire D4,
    inout wire A22,
    inout wire D5,
    inout wire D6,
    inout wire A23,
    inout wire D7,
    inout wire EXP0,
    inout wire D8,
    inout wire EXP1,
    inout wire D9,
    inout wire EXP2,
    inout wire D10,
    inout wire EXP3,
    inout wire D11,
    inout wire EXP4,
    inout wire D12,
    inout wire EXP5,
    inout wire D13,
    inout wire EXP6,
    inout wire D14,
    inout wire EXP7,
    inout wire D15,
    inout wire EXP8,
    inout wire A0,
    inout wire A5,
    inout wire A1,
    inout wire A6,
    inout wire A2,
    inout wire A7,
    inout wire A3,
    inout wire A8,
    inout wire A4,
    inout wire A9,
    inout wire EXP9,
    inout wire A10,
    inout wire EXP10,
    inout wire A11,
    inout wire EXP11,
    inout wire A12,
    inout wire EXP12,
    inout wire A13,
    inout wire EXP13,
    inout wire A14,
    inout wire EXP14,
    inout wire A15,
    inout wire EXP15,
    inout wire A16,
    inout wire EXP16,
    inout wire A17,
    inout wire EXP17,
    inout wire A18,
    inout wire EXP18,
    inout wire EXP21,
    inout wire A19,
    inout wire EXP22,
    inout wire BHEN,
    inout wire XACK_IN,
    inout wire LOCK,
    inout wire BUSY_IN,
    inout wire INTA,
    inout wire BPRN_IN,
    inout wire BCLK_IN,
    inout wire CCLK_IN,
    inout wire MRDC,
    inout wire INIT_IN,
    inout wire MWTC,
    inout wire CBRQ_IN,
    inout wire IORC,
    inout wire INH1_IN,
    inout wire IOWC,
    inout wire EXP19,
    inout wire BUF_OE_N,
    inout wire EXP20,
    inout wire BREQ_N,
    inout wire SR_STB,
    inout wire INH2_IN,
    inout wire SR_DIN,
    inout wire SR_DOUT,
    inout wire SR_CLK,
    inout wire DAT_DIR,
    inout wire XACK_EN,
    inout wire BUSY_EN,
    inout wire CBRQ_EN,
    inout wire EXP26,
    inout wire EXP23,
    inout wire EXP28,
    inout wire EXP24,
    inout wire INH1_EN,
    inout wire INH2_EN,
    inout wire REQ,
    inout wire EXP25,
    inout wire BCLK_OUT,
    inout wire EXP27,
    inout wire CCLK_OUT,
    inout wire EXP29,
    inout wire BCLK_EN,
    inout wire EXP30,
    inout wire CCLK_EN,
    inout wire INIT_EN,
    inout wire MASTER,
    // rails
    inout wire GND,
    inout wire VCC3V3,
    inout wire VCC5_A,
    inout wire VCC5_B,
    inout wire VCC5_MOD
);
    wire INT0_EN, INT1_EN, INT2_EN, INT3_EN, INT4_EN, INT5_EN, INT6_EN, INT7_EN;

    pull_down R1 (.net(REQ));  // 10k
    pull_down R2 (.net(XACK_EN));  // 10k
    pull_down R3 (.net(BUSY_EN));  // 10k
    pull_down R4 (.net(CBRQ_EN));  // 10k
    pull_down R5 (.net(INT0_EN));  // 10k
    pull_down R6 (.net(INT2_EN));  // 10k
    pull_down R7 (.net(INT1_EN));  // 10k
    pull_down R8 (.net(INT3_EN));  // 10k
    pull_down R9 (.net(INT5_EN));  // 10k
    pull_down R10 (.net(INT7_EN));  // 10k
    pull_down R11 (.net(INT6_EN));  // 10k
    pull_down R12 (.net(INT4_EN));  // 10k
    pull_down R13 (.net(INH1_EN));  // 10k
    pull_down R14 (.net(INH2_EN));  // 10k
    pull_down R15 (.net(BCLK_EN));  // 10k
    pull_down R16 (.net(CCLK_EN));  // 10k
    pull_up R17 (.rail(VCC3V3), .net(BUF_OE_N));  // 1k to +3V3
    pull_up R18 (.rail(VCC3V3), .net(INIT_EN));  // 1k to +3V3
    pull_up R19 (.rail(VCC3V3), .net(BREQ_N));  // 1k to +3V3
    pull_up R20 (.rail(VCC5_A), .net(BPRN_n));  // 4.7k to +5V_A
    sn74lvth162245 U1 (
        .p1(MASTER), .p2(ADRE_n), .p3(ADRF_n), .p4(GND), .p5(ADRD_n), .p6(ADRC_n), .p7(VCC3V3), .p8(ADRB_n),
        .p9(ADRA_n), .p10(GND), .p11(ADR8_n), .p12(ADR9_n), .p13(ADR6_n), .p14(ADR7_n), .p15(GND), .p16(ADR5_n),
        .p17(ADR4_n), .p18(VCC3V3), .p19(ADR3_n), .p20(ADR2_n), .p21(GND), .p22(ADR0_n), .p23(ADR1_n),
        .p24(MASTER), .p25(BUF_OE_N), .p26(A1), .p27(A0), .p28(GND), .p29(A2), .p30(A3), .p31(VCC3V3), .p32(A4),
        .p33(A5), .p34(GND), .p35(A7), .p36(A6), .p37(A9), .p38(A8), .p39(GND), .p40(A10), .p41(A11), .p42(VCC3V3),
        .p43(A12), .p44(A13), .p45(GND), .p46(A15), .p47(A14), .p48(BUF_OE_N)
    );
    sn74lvth162245 U2 (
        .p1(MASTER), .p2(), .p3(), .p4(GND), .p5(), .p6(MRDC_n), .p7(VCC3V3), .p8(MWTC_n), .p9(), .p10(GND),
        .p11(), .p12(IORC_n), .p13(IOWC_n), .p14(LOCK_n), .p15(GND), .p16(BHEN_n), .p17(ADR10_n), .p18(VCC3V3),
        .p19(ADR11_n), .p20(ADR12_n), .p21(GND), .p22(INTA_n), .p23(ADR13_n), .p24(MASTER), .p25(BUF_OE_N),
        .p26(A19), .p27(INTA), .p28(GND), .p29(A18), .p30(A17), .p31(VCC3V3), .p32(A16), .p33(BHEN), .p34(GND),
        .p35(LOCK), .p36(IOWC), .p37(IORC), .p38(), .p39(GND), .p40(), .p41(MWTC), .p42(VCC3V3), .p43(MRDC),
        .p44(), .p45(GND), .p46(), .p47(), .p48(BUF_OE_N)
    );
    sn74lvth162245 U3 (
        .p1(DAT_DIR), .p2(DATF_n), .p3(DATE_n), .p4(GND), .p5(DATC_n), .p6(DATD_n), .p7(VCC3V3), .p8(DATB_n),
        .p9(DATA_n), .p10(GND), .p11(DAT8_n), .p12(DAT9_n), .p13(DAT7_n), .p14(DAT6_n), .p15(GND), .p16(DAT5_n),
        .p17(DAT4_n), .p18(VCC3V3), .p19(DAT3_n), .p20(DAT2_n), .p21(GND), .p22(DAT1_n), .p23(DAT0_n),
        .p24(DAT_DIR), .p25(BUF_OE_N), .p26(D0), .p27(D1), .p28(GND), .p29(D2), .p30(D3), .p31(VCC3V3), .p32(D4),
        .p33(D5), .p34(GND), .p35(D6), .p36(D7), .p37(D9), .p38(D8), .p39(GND), .p40(D10), .p41(D11), .p42(VCC3V3),
        .p43(D13), .p44(D12), .p45(GND), .p46(D14), .p47(D15), .p48(BUF_OE_N)
    );
    sn74lvth162244 U4 (
        .p1(VCC3V3), .p2(), .p3(), .p4(GND), .p5(), .p6(), .p7(VCC3V3), .p8(), .p9(), .p10(GND), .p11(),
        .p12(CCLK_IN), .p13(CBRQ_IN), .p14(INH2_IN), .p15(GND), .p16(INH1_IN), .p17(XACK_IN), .p18(VCC3V3),
        .p19(BUSY_IN), .p20(BPRN_IN), .p21(GND), .p22(INIT_IN), .p23(BCLK_IN), .p24(BUF_OE_N), .p25(BUF_OE_N),
        .p26(BCLK_n), .p27(INIT_n), .p28(GND), .p29(BPRN_n), .p30(BUSY_n), .p31(VCC3V3), .p32(XACK_n),
        .p33(INH1_n), .p34(GND), .p35(INH2_n), .p36(CBRQ_n), .p37(CCLK_n), .p38(), .p39(GND), .p40(), .p41(),
        .p42(VCC3V3), .p43(), .p44(), .p45(GND), .p46(), .p47(), .p48(BUF_OE_N)
    );
    sn74lvth126 U6 (
        .p1(INT3_EN), .p2(GND), .p3(INT3_n), .p4(INT2_EN), .p5(GND), .p6(INT2_n), .p7(GND), .p8(INT0_n), .p9(GND),
        .p10(INT0_EN), .p11(INT1_n), .p12(GND), .p13(INT1_EN), .p14(VCC3V3)
    );
    sn74lvth126 U7 (
        .p1(INT7_EN), .p2(GND), .p3(INT7_n), .p4(INT6_EN), .p5(GND), .p6(INT6_n), .p7(GND), .p8(INT4_n), .p9(GND),
        .p10(INT4_EN), .p11(INT5_n), .p12(GND), .p13(INT5_EN), .p14(VCC3V3)
    );
    sn74lvth126 U8 (
        .p1(INIT_EN), .p2(GND), .p3(INIT_n), .p4(BCLK_EN), .p5(BCLK_OUT), .p6(BCLK_n), .p7(GND), .p8(BUSY_n),
        .p9(GND), .p10(BUSY_EN), .p11(XACK_n), .p12(GND), .p13(XACK_EN), .p14(VCC3V3)
    );
    sn74lvth126 U9 (
        .p1(INH1_EN), .p2(GND), .p3(INH1_n), .p4(INH2_EN), .p5(GND), .p6(INH2_n), .p7(GND), .p8(CCLK_n),
        .p9(CCLK_OUT), .p10(CCLK_EN), .p11(CBRQ_n), .p12(GND), .p13(CBRQ_EN), .p14(VCC3V3)
    );
    sn74lvc2g32 U10 (
        .p1(BPRN_n), .p2(REQ), .p3(BREQ_n), .p4(GND), .p5(BREQ_N), .p6(GND), .p7(BPRO_n), .p8(VCC3V3)
    );
    sn74lv595a U12 (
        .p1(INT1_EN), .p2(INT2_EN), .p3(INT3_EN), .p4(INT5_EN), .p5(INT7_EN), .p6(INT6_EN), .p7(INT4_EN), .p8(GND),
        .p9(), .p10(VCC3V3), .p11(SR_CLK), .p12(SR_STB), .p13(BUF_OE_N), .p14(SR_DOUT), .p15(INT0_EN), .p16(VCC3V3)
    );
    sn74lvc165a U13 (
        .p1(SR_STB), .p2(SR_CLK), .p3(INT1_n), .p4(INT3_n), .p5(INT5_n), .p6(INT6_n), .p7(), .p8(GND), .p9(SR_DIN),
        .p10(GND), .p11(INT7_n), .p12(INT4_n), .p13(INT2_n), .p14(INT0_n), .p15(GND), .p16(VCC3V3)
    );
endmodule
