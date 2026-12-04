// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The module's 25 MHz oscillator to the 100 MHz system clock and the SDRAM's clock (docs/gateware.md, Clock).
// Settings from Trellis's ecppll: ecppll -i 25 -o 100 --clkout1 100 --phase1 <degrees> --dynamic (VCO 600 MHz).
// CLKOS's phase is CPHASE + FPHASE/8 VCO cycles past CLKOP's, whose CPHASE is 2: PHASE eighths of a VCO cycle, 7.5°
// each (35, 262.5°: 4.375 VCO cycles of 1.67 ns, 7.29 ns), as ecppll sets them for any multiple of 7.5°.
//
// `step` moves CLKOS 1/8 of a VCO cycle later, 7.5° (memtest --sweep). Lattice FPGA-TN-02200 §18.3.9, §18.4.1:
// PHASESEL 00 is CLKOS, PHASEDIR 0 delays, a step is taken at PHASESTEP's falling edge, which has to be high and low
// for at least four VCO cycles (6.7 ns) with PHASESEL and PHASEDIR steady 5 ns before; delaying is glitch-free,
// advancing may not be, so steps only ever delay and a whole turn is 48 of them.

module pll_100 #(
    parameter integer PHASE = 35  // CLKOS after CLKOP, in 7.5° steps, 0-47
) (
    input  wire clk25,
    output wire clk,        // 100 MHz
    output wire clk_sdram,  // 100 MHz, PHASE later: the SDRAM's clock, through an output DDR register (sdram.v)
    output wire locked,
    input  wire step        // high for 2 clocks or more, then low for 2 or more: CLKOS 7.5° later
);
    (* FREQUENCY_PIN_CLKI = "25" *) (* FREQUENCY_PIN_CLKOP = "100" *) (* FREQUENCY_PIN_CLKOS = "100" *)
    (* ICP_CURRENT = "12" *) (* LPF_RESISTOR = "8" *) (* MFG_ENABLE_FILTEROPAMP = "1" *) (* MFG_GMCREF_SEL = "2" *)
    EHXPLLL #(
        .PLLRST_ENA("DISABLED"), .INTFB_WAKE("DISABLED"), .STDBY_ENABLE("DISABLED"), .DPHASE_SOURCE("ENABLED"),
        .OUTDIVIDER_MUXA("DIVA"), .OUTDIVIDER_MUXB("DIVB"), .OUTDIVIDER_MUXC("DIVC"), .OUTDIVIDER_MUXD("DIVD"),
        .CLKI_DIV(1), .CLKFB_DIV(4), .FEEDBK_PATH("CLKOP"),
        .CLKOP_ENABLE("ENABLED"), .CLKOP_DIV(6), .CLKOP_CPHASE(2), .CLKOP_FPHASE(0),
        .CLKOS_ENABLE("ENABLED"), .CLKOS_DIV(6), .CLKOS_CPHASE(2 + PHASE / 8), .CLKOS_FPHASE(PHASE % 8)
    ) pll (
        .RST(1'b0), .STDBY(1'b0), .CLKI(clk25), .CLKOP(clk), .CLKOS(clk_sdram), .CLKOS2(), .CLKOS3(),
        .CLKFB(clk), .CLKINTFB(), .PHASESEL0(1'b0), .PHASESEL1(1'b0), .PHASEDIR(1'b0), .PHASESTEP(step),
        .PHASELOADREG(1'b0), .PLLWAKESYNC(1'b0), .ENCLKOP(1'b0), .ENCLKOS(), .ENCLKOS2(), .ENCLKOS3(),
        .LOCK(locked), .INTLOCK(), .REFCLK()
    );
endmodule

// Reset, held until the PLL has been locked for 16 clocks; losing lock resets again.
module reset_sync (
    input  wire clk,
    input  wire locked,
    output reg  rst = 1'b1
);
    reg [1:0] lk = 2'b00;
    reg [3:0] n = 4'd0;
    always @(posedge clk) begin
        lk <= {lk[0], locked};
        if (!lk[1]) begin
            n <= 4'd0;
            rst <= 1'b1;
        end else if (n != 4'hF) begin
            n <= n + 4'd1;
        end else begin
            rst <= 1'b0;
        end
    end
endmodule
