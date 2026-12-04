// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// uart.v at its real rate, 100 clocks a bit at 100 MHz (1 Mbaud), driven by bench_uart.py. tb_card.v runs the link
// at 4 clocks a bit to keep the card's bench quick.

`timescale 1ns/1ps
`default_nettype none

module tb_uart;
    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg        rx = 1'b1;
    wire       rx_valid, rx_ferr;
    wire [7:0] rx_data;
    uart_rx #(.DIV(100)) r (.clk(clk), .rx(rx), .valid(rx_valid), .data(rx_data), .ferr(rx_ferr));

    reg        go = 1'b0;
    reg  [7:0] tx_data = 8'd0;
    wire       tx_ready, tx;
    uart_tx #(.DIV(100)) t (.clk(clk), .go(go), .data(tx_data), .ready(tx_ready), .tx(tx));
endmodule

`default_nettype wire
