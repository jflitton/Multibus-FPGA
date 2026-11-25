// The module's 25 MHz oscillator to the 100 MHz system clock and the SDRAM's clock (docs/gateware.md, Clock).
// Settings from Trellis's ecppll: ecppll -i 25 -o 100 --clkout1 100 --phase1 270 (VCO 600 MHz). CLKOS's phase is
// CPHASE + FPHASE/8 VCO cycles past CLKOP's: 4.5 of 1.67 ns, 7.5 ns.

module pll_100 (
    input  wire clk25,
    output wire clk,        // 100 MHz
    output wire clk_sdram,  // 100 MHz, 270°: the SDRAM's clock, through an output DDR register (sdram.v)
    output wire locked
);
    (* FREQUENCY_PIN_CLKI = "25" *) (* FREQUENCY_PIN_CLKOP = "100" *) (* FREQUENCY_PIN_CLKOS = "100" *)
    (* ICP_CURRENT = "12" *) (* LPF_RESISTOR = "8" *) (* MFG_ENABLE_FILTEROPAMP = "1" *) (* MFG_GMCREF_SEL = "2" *)
    EHXPLLL #(
        .PLLRST_ENA("DISABLED"), .INTFB_WAKE("DISABLED"), .STDBY_ENABLE("DISABLED"), .DPHASE_SOURCE("DISABLED"),
        .OUTDIVIDER_MUXA("DIVA"), .OUTDIVIDER_MUXB("DIVB"), .OUTDIVIDER_MUXC("DIVC"), .OUTDIVIDER_MUXD("DIVD"),
        .CLKI_DIV(1), .CLKFB_DIV(4), .FEEDBK_PATH("CLKOP"),
        .CLKOP_ENABLE("ENABLED"), .CLKOP_DIV(6), .CLKOP_CPHASE(2), .CLKOP_FPHASE(0),
        .CLKOS_ENABLE("ENABLED"), .CLKOS_DIV(6), .CLKOS_CPHASE(6), .CLKOS_FPHASE(4)
    ) pll (
        .RST(1'b0), .STDBY(1'b0), .CLKI(clk25), .CLKOP(clk), .CLKOS(clk_sdram), .CLKOS2(), .CLKOS3(),
        .CLKFB(clk), .CLKINTFB(), .PHASESEL0(1'b0), .PHASESEL1(1'b0), .PHASEDIR(1'b1), .PHASESTEP(1'b1),
        .PHASELOADREG(1'b1), .PLLWAKESYNC(1'b0), .ENCLKOP(1'b0), .ENCLKOS(), .ENCLKOS2(), .ENCLKOS3(),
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
