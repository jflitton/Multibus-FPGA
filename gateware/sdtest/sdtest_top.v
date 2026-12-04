// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// Bring-up check of the module's microSD pins (docs/gateware.md, Bring-up), on the module alone with a card in. In
// SPI mode, every half second: 80 clocks with the card deselected, then its reset command, CMD0 (40 00 00 00 00 95),
// and up to 8 bytes for its answer, R1, which should be 01h (idle). That uses CLK, CMD (data to the card), DAT0 (from
// the card) and DAT3 (chip select); SPI mode doesn't use DAT1 and DAT2.
//   LED: blue for the first second; then green, R1 01h; yellow, another R1; red, no answer.
//   Serial, 1 Mbaud on the iCELink's port, a line a try: "try 03: CMD0 R1=01 byte 1" (R1 FF, byte 0: no answer).
// It drives nothing on the carrier. Put the analyzer back after.

`default_nettype none

module sdtest_top #(
    parameter integer FIRST = 25_000_000,  // the first try after 1 s
    parameter integer AGAIN = 12_500_000,  // then every 0.5 s
    parameter integer HALF  = 64           // 25 MHz clocks a half SD clock: 195 kHz (a card allows 400 kHz until set up)
) (
    input  wire       CLK25,
    output wire       LED_R, LED_G, LED_B,
    output wire       UART_TX,
    input  wire       UART_RX,
    output reg        SD_CLK = 1'b0,
    output wire       SD_CMD,
    inout  wire [3:0] SD_D
);
    wire clk = CLK25;

    // DAT0 in, DAT3 the chip select out, DAT1 and DAT2 left to their pull-ups
    reg  cs_n = 1'b1;
    wire miso;
    BB d0 (.I(1'b0), .T(1'b1), .O(miso), .B(SD_D[0]));
    BB d1 (.I(1'b0), .T(1'b1), .O(),     .B(SD_D[1]));
    BB d2 (.I(1'b0), .T(1'b1), .O(),     .B(SD_D[2]));
    BB d3 (.I(cs_n), .T(1'b0), .O(),     .B(SD_D[3]));

    // A byte each way, SPI mode 0: data out from a falling edge, both ends take it on the rising edge
    reg  [7:0] tx_sh = 8'hFF, rx_sh = 8'hFF;
    reg  [2:0] bitn = 3'd0;
    reg  [7:0] t = 8'd0;
    reg  [1:0] miso_s = 2'b11;
    reg        xfer = 1'b0, xgo = 1'b0, xdone = 1'b0;
    reg  [7:0] xbyte = 8'hFF;
    always @(posedge clk) begin
        miso_s <= {miso_s[0], miso};
        xdone <= 1'b0;
        if (!xfer) begin
            if (xgo) begin xfer <= 1'b1; tx_sh <= xbyte; bitn <= 3'd0; t <= 8'd0; end
        end else begin
            t <= t + 8'd1;
            if (t == HALF - 1) begin
                SD_CLK <= 1'b1;
                rx_sh <= {rx_sh[6:0], miso_s[1]};
            end
            if (t == 2 * HALF - 1) begin
                SD_CLK <= 1'b0;
                tx_sh <= {tx_sh[6:0], 1'b1};
                bitn <= bitn + 3'd1;
                t <= 8'd0;
                if (bitn == 3'd7) begin xfer <= 1'b0; xdone <= 1'b1; end
            end
        end
    end
    assign SD_CMD = tx_sh[7];

    // A try: bytes 0-9 deselected (80 clocks), 10-15 CMD0, 16-23 looking for R1, 24 deselected again
    function [7:0] cmd0(input [4:0] i);
        case (i)
            5'd10:   cmd0 = 8'h40;
            5'd15:   cmd0 = 8'h95;
            default: cmd0 = (i > 5'd10 && i < 5'd15) ? 8'h00 : 8'hFF;
        endcase
    endfunction

    localparam [2:0] WAIT = 0, SEND = 1, BYTE = 2, PRINT = 3;
    reg [2:0]  st = WAIT;
    reg [24:0] w = 25'd0;
    reg [4:0]  idx = 5'd0;
    reg        first = 1'b1, got = 1'b0;
    reg [7:0]  r1 = 8'hFF, tries = 8'd0;
    reg [3:0]  at = 4'd0;
    reg [4:0]  ch = 5'd0;
    wire       ready;
    reg        go_q = 1'b0;  // the clock after a byte goes, while `ready` hasn't dropped yet
    always @(posedge clk) begin
        xgo <= 1'b0;
        case (st)
            WAIT: begin
                w <= w + 25'd1;
                if (w == (first ? FIRST : AGAIN) - 1) begin
                    w <= 25'd0; idx <= 5'd0; got <= 1'b0; r1 <= 8'hFF; at <= 4'd0; st <= SEND;
                end
            end
            SEND: begin
                cs_n <= !(idx >= 5'd10 && idx <= 5'd23);
                xbyte <= cmd0(idx);
                xgo <= 1'b1;
                st <= BYTE;
            end
            BYTE: if (xdone) begin
                if (idx >= 5'd16 && idx <= 5'd23 && !rx_sh[7]) begin
                    got <= 1'b1; r1 <= rx_sh; at <= idx - 5'd15; idx <= 5'd24; st <= SEND;
                end else if (idx == 5'd24) begin
                    cs_n <= 1'b1; first <= 1'b0; tries <= tries + 8'd1; ch <= 5'd0; st <= PRINT;
                end else begin
                    idx <= idx + 5'd1; st <= SEND;
                end
            end
            PRINT: if (ready && !go_q) begin
                if (ch == 5'd26) st <= WAIT; else ch <= ch + 5'd1;
            end
            default: st <= WAIT;
        endcase
    end

    // The line: "try XX: CMD0 R1=XX byte N\r\n"
    function [7:0] hex(input [3:0] n);
        hex = n < 4'd10 ? 8'h30 + n : 8'h37 + n;
    endfunction
    reg [7:0] c;
    always @(*) begin
        case (ch)
            5'd0: c = "t";  5'd1: c = "r";  5'd2: c = "y";  5'd3: c = " ";
            5'd4: c = hex(tries[7:4]);  5'd5: c = hex(tries[3:0]);
            5'd6: c = ":";  5'd7: c = " ";  5'd8: c = "C";  5'd9: c = "M";  5'd10: c = "D";  5'd11: c = "0";
            5'd12: c = " "; 5'd13: c = "R"; 5'd14: c = "1"; 5'd15: c = "=";
            5'd16: c = hex(r1[7:4]);  5'd17: c = hex(r1[3:0]);
            5'd18: c = " "; 5'd19: c = "b"; 5'd20: c = "y"; 5'd21: c = "t"; 5'd22: c = "e"; 5'd23: c = " ";
            5'd24: c = hex(at);  5'd25: c = 8'h0D;
            default: c = 8'h0A;
        endcase
    end
    wire go = st == PRINT && ready && !go_q;
    always @(posedge clk) go_q <= go;
    uart_tx #(.DIV(25)) tx (.clk(clk), .go(go), .data(c), .ready(ready), .tx(UART_TX));

    assign LED_B = first;
    assign LED_G = !first && got;
    assign LED_R = !first && !(got && r1 == 8'h01);
endmodule

`default_nettype wire
