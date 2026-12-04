// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// Simulation models of the ECP5 primitives the gateware instantiates. Yosys has its own (as black boxes) for
// synthesis; only the bench reads this file.

`timescale 1ns/1ps
`default_nettype none

// Corners as parts.v has them. ECP5 data sheet, -6, I/O registers on a PLL clock: clock to output at most 4.1 ns
// (no minimum given: 1.0 here), input setup 0.85 ns and hold 0.98 ns. At the max corner the SDRAM's clock output
// is 0.5 ns slower than the other outputs, the worst case for the SDRAM's hold times.
`ifndef CORNER
 `define CORNER 2
`endif
`ifndef MTM
 `define MTM(a, b, c) ((`CORNER) == 0 ? (a) : (`CORNER) == 1 ? (b) : (c))
`endif
`define ECP5_TCO `MTM(1.0, 2.8, 3.6)
`define ECP5_TCO_CLK `MTM(1.0, 2.8, 4.1)

// EHXPLLL, as rtl/pll.v uses it: CLKOP at 100 MHz and CLKOS the same, later by its CPHASE and FPHASE, both starting
// once CLKI has toggled for 1 µs, and LOCK with them. CLKI's own frequency isn't checked. With DPHASE_SOURCE
// "ENABLED" and PHASESEL 00, each falling edge of PHASESTEP moves CLKOS 1/8 VCO cycle, later with PHASEDIR 0
// (FPGA-TN-02200 §18.4.1); edges already on their way keep their time, so a step later stretches one cycle.
module EHXPLLL #(
    parameter PLLRST_ENA = "DISABLED", INTFB_WAKE = "DISABLED", STDBY_ENABLE = "DISABLED",
    parameter DPHASE_SOURCE = "DISABLED", OUTDIVIDER_MUXA = "DIVA", OUTDIVIDER_MUXB = "DIVB",
    parameter OUTDIVIDER_MUXC = "DIVC", OUTDIVIDER_MUXD = "DIVD", FEEDBK_PATH = "CLKOP",
    parameter CLKOP_ENABLE = "ENABLED", CLKOS_ENABLE = "ENABLED", CLKOS2_ENABLE = "DISABLED",
    parameter CLKOS3_ENABLE = "DISABLED",
    parameter integer CLKI_DIV = 1, CLKFB_DIV = 1, CLKOP_DIV = 8, CLKOS_DIV = 8, CLKOS2_DIV = 8, CLKOS3_DIV = 8,
    parameter integer CLKOP_CPHASE = 0, CLKOP_FPHASE = 0, CLKOS_CPHASE = 0, CLKOS_FPHASE = 0,
    parameter integer CLKOS2_CPHASE = 0, CLKOS2_FPHASE = 0, CLKOS3_CPHASE = 0, CLKOS3_FPHASE = 0
) (
    input  wire CLKI, CLKFB, RST, STDBY, PHASESEL0, PHASESEL1, PHASEDIR, PHASESTEP, PHASELOADREG, PLLWAKESYNC,
    input  wire ENCLKOP, ENCLKOS, ENCLKOS2, ENCLKOS3,
    output reg  CLKOP = 1'b0,
    output wire CLKOS,
    output wire CLKOS2, CLKOS3, CLKINTFB, INTLOCK, REFCLK,
    output reg  LOCK = 1'b0
);
    real t_first = -1.0;
    always @(posedge CLKI) if (t_first < 0.0) t_first = $realtime;
    always @(posedge CLKI) if (!LOCK && t_first >= 0.0 && $realtime - t_first >= 1000.0) LOCK <= 1'b1;
    always begin
        wait (LOCK);
        #5.0 CLKOP = ~CLKOP;
    end
    // VCO cycles: 10 ns / CLKOS_DIV; CPHASE counts them and FPHASE eighths of one
    localparam real SHIFT = ((CLKOS_CPHASE - CLKOP_CPHASE) + (CLKOS_FPHASE - CLKOP_FPHASE) / 8.0) * 10.0 / CLKOS_DIV;
    real shift = SHIFT;
    integer steps = 0;
    always @(negedge PHASESTEP)
        if (LOCK && DPHASE_SOURCE == "ENABLED" && {PHASESEL1, PHASESEL0} == 2'b00) begin
            steps = steps + (PHASEDIR ? -1 : 1);
            shift = SHIFT + steps * 10.0 / (8 * CLKOS_DIV);
        end
    reg clkos = 1'b0;
    always @(CLKOP) clkos <= #(shift) CLKOP;
    assign CLKOS = clkos;
    assign {CLKOS2, CLKOS3, CLKINTFB, INTLOCK, REFCLK} = 5'b0;
endmodule

// IDDRX1F: D sampled at each rising edge of SCLK (Q0) and the falling edge after it (Q1); both appear at the next
// rising edge. The order bus_in.v takes (see there).
module IDDRX1F (input wire D, SCLK, RST, output reg Q0 = 1'b0, Q1 = 1'b0);
    reg r = 1'b0, f = 1'b0;
    always @(posedge SCLK) begin
        Q0 <= r;
        Q1 <= f;
        r <= D;
    end
    always @(negedge SCLK) f <= D;
endmodule

// ODDRX1F: Q is D0 while SCLK is high and D1 while it's low, each registered on the edge before. Only the SDRAM's
// clock uses one.
module ODDRX1F (input wire SCLK, RST, D0, D1, output wire Q);
    reg q0 = 1'b0, q1 = 1'b0;
    always @(posedge SCLK) begin
        q0 <= D0;
        q1 <= D1;
    end
    assign #(`ECP5_TCO_CLK) Q = SCLK ? q0 : q1;
endmodule

// I/O cell registers. Outputs change their clock-to-output after the edge; an input that changes within the setup
// or hold time of the edge it's taken on is taken as X.
module OFS1P3BX (input wire D, SP, SCLK, PD, output reg Q = 1'b1);
    always @(posedge SCLK or posedge PD)
        if (PD) Q <= 1'b1;
        else if (SP) Q <= #(`ECP5_TCO) D;
endmodule

module OFS1P3DX (input wire D, SP, SCLK, CD, output reg Q = 1'b0);
    always @(posedge SCLK or posedge CD)
        if (CD) Q <= 1'b0;
        else if (SP) Q <= #(`ECP5_TCO) D;
endmodule

module IFS1P3DX (input wire D, SP, SCLK, CD, output reg Q = 1'b0);
    localparam real T_SU = 0.85, T_H = 0.98;
    real t_d = -1.0e9, t_clk = -1.0e9;
    always @(D) begin
        if ($realtime - t_clk < T_H) Q <= 1'bx;
        t_d = $realtime;
    end
    always @(posedge SCLK or posedge CD)
        if (CD) Q <= 1'b0;
        else if (SP) begin
            t_clk = $realtime;
            Q <= ($realtime - t_d < T_SU) ? 1'bx : D;
        end
endmodule

// DELAYG: an input's fixed delay. arbiter.v's SCLK_ZEROHOLD trades input setup for zero hold at an I/O register
// clocked from a pin; here a pass-through, later by up to 1 ns.
module DELAYG #(parameter DEL_MODE = "USER_DEFINED", parameter integer DEL_VALUE = 0) (input wire A, output wire Z);
    assign #(`MTM(0.0, 0.5, 1.0)) Z = A;
endmodule

// BB: bidirectional pin, driven from I unless T.
module BB (input wire I, T, output wire O, inout wire B);
    assign B = T ? 1'bz : I;
    assign O = B;
endmodule

`default_nettype wire
