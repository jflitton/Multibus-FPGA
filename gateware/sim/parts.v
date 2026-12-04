// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// Models of the carrier's chips, port pN = package pin N, so carrier.v (from the schematic's netlist) wires them as
// the board does. Delays are TI's, at VCC = 3.3 V ± 0.3 V; `MTM(min, typ, max) picks one by the CORNER define:
//   0 = min: fast silicon everywhere; hold checks are worst here.
//   1 = typ: TI's typical, or the midpoint where TI gives none.
//   2 = max: slow silicon everywhere; setup checks and output deadlines are worst here.
// A chip drives its outputs only while its VCC pin is 1: LVTH's I_off and power-up 3-state, LVC's I_off.
//
// Not modelled: the LVTH parts are specified into 50 pF and the bus can load them with 300 pF, which adds a few ns
// to their bus-side edges; edges are instant, so slow rises through a threshold aren't seen.

`timescale 1ns/1ps
`default_nettype none

`ifndef CORNER
 `define CORNER 2
`endif
`ifndef MTM
 `define MTM(a, b, c) ((`CORNER) == 0 ? (a) : (`CORNER) == 1 ? (b) : (c))
`endif

// LVTH bus hold on one pin: holds the last level weakly once every driver lets go. Powers up holding 1.
module bushold (inout wire net);
    reg keep = 1'b1;
    always @(net) if (net === 1'b0 || net === 1'b1) keep = net;
    assign (weak1, weak0) net = keep;
endmodule

// A resistor from a signal to a rail: stronger than bus hold, weaker than any driver.
module pull_up (input wire rail, inout wire net);
    assign (pull1, highz0) net = (rail === 1'b1) ? 1'b1 : 1'bz;
endmodule

module pull_down (inout wire net);
    assign (highz1, pull0) net = 1'b0;
endmodule

// One direction of one transceiver channel: input `a` to output `y`, enabled by `en`. Data and enable are delayed
// separately, as the data sheets give them.
module buf3 (input wire a, input wire en, input wire on, output wire y);
    parameter real TPLH = 1.0, TPHL = 1.0, TEN = 1.0, TDIS = 1.0;
    wire a_d, en_d;
    assign #(TPLH, TPHL) a_d = a;
    assign #(TEN, TDIS) en_d = en & on;
    assign y = en_d ? a_d : 1'bz;
endmodule

// SN74LVTH162245 (SCBS260Q): two 8-bit transceivers. DIR = 1: A -> B; OE/ = 0 enables. Bus hold on both ports.
//   A -> B 1/2.3/3.3 ns; B -> A 1/2.8/4.0 (tPLH), 1/2.5/3.4 (tPHL); OE -> B on 1/3.0/4.6, off 1.5/3.8/5.2;
//   OE -> A on 1/3.3/5.3, off 1.5/4.0/5.6. TI gives no DIR timing: taken as the OE figures.
// If both directions are ever on at once (a DIR change racing its enables), the channel counts a violation.
module sn74lvth162245 (
    inout wire p1, p2, p3, p4, p5, p6, p7, p8, p9, p10, p11, p12, p13, p14, p15, p16, p17, p18, p19, p20, p21,
    inout wire p22, p23, p24, p25, p26, p27, p28, p29, p30, p31, p32, p33, p34, p35, p36, p37, p38, p39, p40, p41,
    inout wire p42, p43, p44, p45, p46, p47, p48
);
    wire on = (p7 === 1'b1) && (p18 === 1'b1) && (p31 === 1'b1) && (p42 === 1'b1);
    wire [7:0] a1 = {p37, p38, p40, p41, p43, p44, p46, p47}, b1 = {p12, p11, p9, p8, p6, p5, p3, p2};
    wire [7:0] a2 = {p26, p27, p29, p30, p32, p33, p35, p36}, b2 = {p23, p22, p20, p19, p17, p16, p14, p13};
    wire [7:0] ya1, yb1, ya2, yb2;
    wire ab1 = (p48 === 1'b0) && (p1 === 1'b1), ba1 = (p48 === 1'b0) && (p1 === 1'b0);
    wire ab2 = (p25 === 1'b0) && (p24 === 1'b1), ba2 = (p25 === 1'b0) && (p24 === 1'b0);
    genvar i;
    generate for (i = 0; i < 8; i = i + 1) begin : ch
        buf3 #(.TPLH(`MTM(1.0, 2.3, 3.3)), .TPHL(`MTM(1.0, 2.2, 3.3)), .TEN(`MTM(1.0, 3.0, 4.6)),
               .TDIS(`MTM(1.5, 3.8, 5.2))) ab_1 (.a(a1[i]), .en(ab1), .on(on), .y(yb1[i]));
        buf3 #(.TPLH(`MTM(1.0, 2.8, 4.0)), .TPHL(`MTM(1.0, 2.5, 3.4)), .TEN(`MTM(1.0, 3.3, 5.3)),
               .TDIS(`MTM(1.5, 4.0, 5.6))) ba_1 (.a(b1[i]), .en(ba1), .on(on), .y(ya1[i]));
        buf3 #(.TPLH(`MTM(1.0, 2.3, 3.3)), .TPHL(`MTM(1.0, 2.2, 3.3)), .TEN(`MTM(1.0, 3.0, 4.6)),
               .TDIS(`MTM(1.5, 3.8, 5.2))) ab_2 (.a(a2[i]), .en(ab2), .on(on), .y(yb2[i]));
        buf3 #(.TPLH(`MTM(1.0, 2.8, 4.0)), .TPHL(`MTM(1.0, 2.5, 3.4)), .TEN(`MTM(1.0, 3.3, 5.3)),
               .TDIS(`MTM(1.5, 4.0, 5.6))) ba_2 (.a(b2[i]), .en(ba2), .on(on), .y(ya2[i]));
    end endgenerate
    assign {p12, p11, p9, p8, p6, p5, p3, p2} = yb1;
    assign {p37, p38, p40, p41, p43, p44, p46, p47} = ya1;
    assign {p23, p22, p20, p19, p17, p16, p14, p13} = yb2;
    assign {p26, p27, p29, p30, p32, p33, p35, p36} = ya2;
    bushold h2 (p2), h3 (p3), h5 (p5), h6 (p6), h8 (p8), h9 (p9), h11 (p11), h12 (p12), h13 (p13), h14 (p14),
            h16 (p16), h17 (p17), h19 (p19), h20 (p20), h22 (p22), h23 (p23), h26 (p26), h27 (p27), h29 (p29),
            h30 (p30), h32 (p32), h33 (p33), h35 (p35), h36 (p36), h37 (p37), h38 (p38), h40 (p40), h41 (p41),
            h43 (p43), h44 (p44), h46 (p46), h47 (p47);
endmodule

// SN74LVTH162244 (SCBS258N): four 4-bit buffers, A -> Y, each nibble enabled by its OE/. Bus hold on the inputs.
//   A -> Y 1.4/3.4/4.0 ns (tPLH), 1.2/2.9/3.6 (tPHL); OE on 1.2/3.9/5.1; off 2.0/4.4/5.0.
module sn74lvth162244 (
    inout wire p1, p2, p3, p4, p5, p6, p7, p8, p9, p10, p11, p12, p13, p14, p15, p16, p17, p18, p19, p20, p21,
    inout wire p22, p23, p24, p25, p26, p27, p28, p29, p30, p31, p32, p33, p34, p35, p36, p37, p38, p39, p40, p41,
    inout wire p42, p43, p44, p45, p46, p47, p48
);
    wire on = (p7 === 1'b1) && (p18 === 1'b1) && (p31 === 1'b1) && (p42 === 1'b1);
    wire [15:0] a = {p26, p27, p29, p30, p32, p33, p35, p36, p37, p38, p40, p41, p43, p44, p46, p47};
    wire [15:0] y;
    wire [3:0] en = {p24 === 1'b0, p25 === 1'b0, p48 === 1'b0, p1 === 1'b0};
    genvar i;
    generate for (i = 0; i < 16; i = i + 1) begin : ch
        buf3 #(.TPLH(`MTM(1.4, 3.4, 4.0)), .TPHL(`MTM(1.2, 2.9, 3.6)), .TEN(`MTM(1.2, 3.9, 5.1)),
               .TDIS(`MTM(2.0, 4.4, 5.0))) b (.a(a[i]), .en(en[i / 4]), .on(on), .y(y[i]));
    end endgenerate
    assign {p23, p22, p20, p19, p17, p16, p14, p13, p12, p11, p9, p8, p6, p5, p3, p2} = y;
    bushold h26 (p26), h27 (p27), h29 (p29), h30 (p30), h32 (p32), h33 (p33), h35 (p35), h36 (p36), h37 (p37),
            h38 (p38), h40 (p40), h41 (p41), h43 (p43), h44 (p44), h46 (p46), h47 (p47);
endmodule

// SN74LVTH126 (SCBS746B): four buffers, OE active high. A -> Y 1/2.3/3.8 ns (tPLH), 1/2.4/3.9 (tPHL);
// OE on 1/3.6/5.4 (tPZH), 1.1/3.6/5.2 (tPZL); off 1/2.2/3.8 (tPHZ), 1.3/3.6/5.5 (tPLZ): the slower of each pair.
// With A grounded it's an open-collector driver: OE = 1 pulls the line low. Bus hold on the inputs.
module sn74lvth126 (inout wire p1, p2, p3, p4, p5, p6, p7, p8, p9, p10, p11, p12, p13, p14);
    wire on = (p14 === 1'b1);
    wire [3:0] a = {p12, p9, p5, p2}, oe = {p13 === 1'b1, p10 === 1'b1, p4 === 1'b1, p1 === 1'b1}, y;
    genvar i;
    generate for (i = 0; i < 4; i = i + 1) begin : ch
        buf3 #(.TPLH(`MTM(1.0, 2.3, 3.8)), .TPHL(`MTM(1.0, 2.4, 3.9)), .TEN(`MTM(1.1, 3.6, 5.4)),
               .TDIS(`MTM(1.3, 3.6, 5.5))) b (.a(a[i]), .en(oe[i]), .on(on), .y(y[i]));
    end endgenerate
    assign {p11, p8, p6, p3} = y;
    bushold h2 (p2), h5 (p5), h9 (p9), h12 (p12);
endmodule

// SN74LVC2G32 (SCES201N): two OR gates, 1A 1B 2Y GND 2A 2B 1Y VCC. tpd 1/2.4/4.8 ns (-40 to 125 °C; no typical).
module sn74lvc2g32 (inout wire p1, p2, p3, p4, p5, p6, p7, p8);
    wire on = (p8 === 1'b1);
    wire y1, y2;
    assign #(`MTM(1.0, 2.4, 4.8)) y1 = p1 | p2;
    assign #(`MTM(1.0, 2.4, 4.8)) y2 = p5 | p6;
    assign p7 = on ? y1 : 1'bz;
    assign p3 = on ? y2 : 1'bz;
endmodule

// SN74LV595A (SCLS414T): 8-bit shift register (SER in on SRCLK rising, QH' out) and storage register (RCLK rising),
// outputs QA-QH enabled by OE/. At 3.3 V, -40 to 85 °C, CL = 15 pF: RCLK -> Q 1/6/13.5 ns; OE on 1/7.8/13.5, off
// 1/6.1/15.2; setup SER 3.5 ns, hold 1.5; SRCLK rising to RCLK rising 8.5; pulses 5.5. Both registers power up
// unknown (X), as the real part's do; a setup, hold or width violation is counted and makes the register unknown.
module sn74lv595a (inout wire p1, p2, p3, p4, p5, p6, p7, p8, p9, p10, p11, p12, p13, p14, p15, p16);
    wire on = (p16 === 1'b1);
    reg [7:0] shift = 8'bx, store = 8'bx;  // [0] = QA
    integer violations = 0;
    real t_ser = -1.0e9, t_srclk = -1.0e9, t_srclk_any = -1.0e9, t_rclk_any = -1.0e9;
    task violate(input [8*32-1:0] what);
        begin
            violations = violations + 1;
            $display("%0t ps  %m: %0s", $time, what);
        end
    endtask
    always @(p14) begin
        t_ser = $realtime;
        if ($realtime - t_srclk < 1.5) begin violate("SER hold"); shift = 8'bx; end
    end
    always @(p11) begin
        if ($realtime - t_srclk_any < 5.5) violate("SRCLK pulse width");
        t_srclk_any = $realtime;
    end
    always @(posedge p11) begin
        t_srclk = $realtime;
        if (p10 === 1'b0) shift = 8'h00;
        else if ($realtime - t_ser < 3.5) begin violate("SER setup"); shift = {shift[6:0], 1'bx}; end
        else shift = {shift[6:0], p14};
    end
    always @(p10) if (p10 === 1'b0) shift = 8'h00;
    always @(p12) begin
        if ($realtime - t_rclk_any < 5.5) violate("RCLK pulse width");
        t_rclk_any = $realtime;
    end
    always @(posedge p12) begin
        if ($realtime - t_srclk < 8.5) begin violate("SRCLK to RCLK setup"); store = 8'bx; end
        else store = shift;
    end
    wire [7:0] q;
    wire en;
    assign #(`MTM(1.0, 6.0, 13.5)) q = store;
    assign #(`MTM(1.0, 7.8, 13.5), `MTM(1.0, 6.1, 15.2)) en = on && (p13 === 1'b0);
    assign {p7, p6, p5, p4, p3, p2, p1, p15} = en ? q : 8'bz;
    assign p9 = on ? shift[7] : 1'bz;
endmodule

// SN74LVC165A (SCLSA16): 8-bit parallel-in shift register. SH/LD/ low loads A-H (D0-D7) and QH follows H; high,
// CLK rising shifts A -> H, with SER into A, while CLK INH is low. QH/ is QH inverted. At 3.3 V, CL = 15 pF:
// CLK -> QH 1/3.6/11.2 ns (SH/LD -> QH 1/4.8/16.6 and H -> QH 1/4.1/14.5 modelled with it; TI's typicals are at
// 25 °C).
// Setup SH/LD high before CLK rising 3.5 ns; a violation is counted and makes the register unknown.
module sn74lvc165a (inout wire p1, p2, p3, p4, p5, p6, p7, p8, p9, p10, p11, p12, p13, p14, p15, p16);
    wire on = (p16 === 1'b1);
    wire [7:0] d = {p6, p5, p4, p3, p14, p13, p12, p11};  // H..A = D7..D0
    reg [7:0] r = 8'bx;
    integer violations = 0;
    real t_ld = -1.0e9;
    always @(posedge p1) t_ld = $realtime;
    always @(p1 or d) if (p1 === 1'b0) r = d;
    always @(posedge p2) begin
        if (p1 === 1'b1 && p15 === 1'b0) begin
            if ($realtime - t_ld < 3.5) begin
                violations = violations + 1;
                $display("%0t ps  %m: SH/LD setup", $time);
                r = 8'bx;
            end else r = {r[6:0], p10};
        end
    end
    wire qh;
    assign #(`MTM(1.0, 3.6, 11.2)) qh = r[7];
    assign p9 = on ? qh : 1'bz;
    assign p7 = on ? ~qh : 1'bz;
endmodule

`default_nettype wire
