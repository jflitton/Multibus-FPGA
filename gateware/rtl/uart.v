// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The iCELink's serial port (docs/gateware.md, Host link): 8N1, DIV clocks a bit (100 at 100 MHz: 1 Mbaud).
// No flow control, so both ends talk in blocks with a CRC-32 (analyzer/link.v).

`default_nettype none

// Receive. The line is synchronised, a start bit counts once it's still low half a bit after its edge (a shorter
// pulse is noise), and each bit is taken at its middle. A byte whose stop bit is low is dropped (`ferr` pulses).
module uart_rx #(
    parameter integer DIV = 100
) (
    input  wire       clk,
    input  wire       rx,
    output reg        valid = 1'b0,   // a byte, for one clock
    output reg  [7:0] data = 8'd0,
    output reg        ferr = 1'b0
);
    reg [2:0]  s = 3'b111;
    reg        busy = 1'b0;
    reg [3:0]  n = 4'd0;              // 0 the start bit, 1-8 data, 9 the stop bit
    reg [15:0] t = 16'd0;
    reg [7:0]  sh = 8'd0;
    wire       line = s[2];

    always @(posedge clk) begin
        s <= {s[1:0], rx};
        valid <= 1'b0;
        ferr <= 1'b0;
        if (!busy) begin
            if (!line) begin
                busy <= 1'b1;
                n <= 4'd0;
                t <= DIV / 2 - 1;
            end
        end else if (t != 16'd0)
            t <= t - 16'd1;
        else begin
            t <= DIV - 1;
            n <= n + 4'd1;
            if (n == 4'd0) begin
                if (line) busy <= 1'b0;   // noise, not a start bit
            end else if (n != 4'd9)
                sh <= {line, sh[7:1]};
            else begin
                busy <= 1'b0;
                valid <= line;
                ferr <= !line;
                data <= sh;
            end
        end
    end
endmodule

// Send. `go` with `ready` takes a byte; `ready` is back once its stop bit has had its whole time.
module uart_tx #(
    parameter integer DIV = 100
) (
    input  wire       clk,
    input  wire       go,
    input  wire [7:0] data,
    output wire       ready,
    output reg        tx = 1'b1
);
    reg [9:0]  sh = 10'h3FF;
    reg [3:0]  n = 4'd0;              // bits still to start
    reg [15:0] t = 16'd0;
    assign ready = n == 4'd0 && t == 16'd0;

    always @(posedge clk) begin
        if (t != 16'd0)
            t <= t - 16'd1;
        else if (n != 4'd0) begin
            tx <= sh[0];
            sh <= {1'b1, sh[9:1]};
            n <= n - 4'd1;
            t <= DIV - 1;
        end else if (go) begin
            sh <= {1'b1, data, 1'b0};
            n <= 4'd10;
        end
    end
endmodule

`default_nettype wire
