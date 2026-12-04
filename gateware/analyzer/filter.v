// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The filter and the trigger (docs/gateware.md, Trigger, filter, buffer), set by the host's ARM (link.v).
//
// `cfg` is ARM's 48 bytes as they came, byte 0 in bits 7:0:
//   0-27   four filter windows, 7 bytes each: the commands (bit 0 MRDC/, 1 MWTC/, 2 IORC/, 3 IOWC/, 4 INTA/, 5 two
//          at once), then the lowest and highest address, 3 bytes each. A window with no commands matches nothing.
//   28     bit 0: events kept
//   29     the trigger: 0 at once, 1 a cycle in the trigger window with the data below, 2 INIT/ released
//   30-36  the trigger window
//   37-38  the data, 39-40 which of its bits must match
//   41-44  records kept after the trigger (capture.v)
//   45-47  0
// A cycle is kept if any filter window matches it, and so is a cycle that triggers. Cycles come out two clocks
// later, with `trig` for the one that triggers.

`default_nettype none

module filter (
    input  wire         clk,
    input  wire [383:0] cfg,
    input  wire         init,       // filtered, 1 = low
    input  wire         cy_valid,
    input  wire [127:0] cy_rec,
    input  wire         ev_valid,
    input  wire [127:0] ev_rec,
    output reg          cy_out_valid = 1'b0,
    output reg  [127:0] cy_out = 128'd0,
    output wire         ev_out_valid,
    output wire [127:0] ev_out,
    output reg          trig = 1'b0
);
    wire [2:0]  code = cy_rec[36:34];
    wire [23:0] a    = cy_rec[60:37];
    wire [7:0]  kind = cfg[239:232];

    // A clock to compare, a clock to combine
    reg         v1 = 1'b0, dm = 1'b0, init_d = 1'b0, rel = 1'b0;
    reg [127:0] r1 = 128'd0;
    reg [4:0]   hit = 5'd0;   // windows 0-3, then the trigger's
    genvar k;
    generate
        for (k = 0; k < 5; k = k + 1) begin : g_w
            localparam integer B = (k < 4) ? 56 * k : 240;
            always @(posedge clk)
                hit[k] <= cfg[B + code] && a >= cfg[B + 8 +: 24] && a <= cfg[B + 32 +: 24];
        end
    endgenerate

    always @(posedge clk) begin
        v1 <= cy_valid;
        r1 <= cy_rec;
        dm <= ((cy_rec[80:65] ^ cfg[311:296]) & cfg[327:312]) == 16'd0;
        init_d <= init;
        rel <= init_d && !init;

        cy_out_valid <= v1 && (hit[3:0] != 4'd0 || kind == 8'd1 && hit[4] && dm);
        cy_out <= r1;
        trig <= kind == 8'd0 || kind == 8'd1 && v1 && hit[4] && dm || kind == 8'd2 && rel;
    end

    assign ev_out_valid = ev_valid && cfg[224];
    assign ev_out = ev_rec;
endmodule

`default_nettype wire
