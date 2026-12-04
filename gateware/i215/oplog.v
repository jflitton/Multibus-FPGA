// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The 215 role's log on the iCELink's serial port (docs/gateware.md, 215 role): a line for each operation and for
// each disk image found on the microSD, 1 Mbaud, no flow control. Up to 16 lines wait their turn; more are dropped (a
// line takes about 0.45 ms).
//   an operation (op_stb, op_rec):   u ff mmmm cccc hh ss bbbbb nnnn ss aaaaaa
//     unit, function, modifier, cylinder, head, sector, buffer (20-bit address), count (low 16 bits), status, actual
//     count (low 24 bits)
//   an image (img_stb, img_rec from fat_scan.v):   HDu label........ nnnnnnnn code
//     the unit (SD for the card as a whole), the long name's first 13 characters, the size in blocks, and OK, FRAG
//     (fragmented: not used), DUP (a second image for the unit: not used), EMPT, RAW (a raw card: unit 0), FAT? (not
//     FAT32) or ERR (a read failed)

`default_nettype none

module oplog #(
    parameter integer DIV = 100      // clocks a bit: 1 Mbaud at 100 MHz
) (
    input  wire         clk,
    input  wire         op_stb,      // one clock
    input  wire [127:0] op_rec,
    input  wire         img_stb,     // one clock
    input  wire [143:0] img_rec,     // {unit, code, label (13 bytes), blocks}
    output wire         tx
);
    // a record: {1 = an image, 144 bits}. An image's goes in a clock after its strobe, or later if an operation's
    // takes that clock.
    reg  [144:0] fifo [0:15];
    reg  [3:0]   wp = 4'd0, rp = 4'd0;
    reg  [4:0]   cnt = 5'd0;
    reg  [144:0] q = 145'd0, sh = 145'd0;
    reg  [143:0] img_hold = 144'd0;
    reg          img_pend = 1'b0;
    reg  [5:0]   i = 6'd0;
    reg          run = 1'b0, sp = 1'b0, go = 1'b0, take = 1'b0, fresh = 1'b0;
    reg          rdy_r = 1'b0, go_d = 1'b0;   // the UART's ready a clock late: wait 2 clocks after go
    reg  [7:0]   ch = 8'd0;
    wire         rdy;
    wire         put = op_stb || img_pend;
    wire [144:0] rec = op_stb ? {17'd0, op_rec} : {1'b1, img_hold};
    wire [3:0]   nib = sh[127:124];
    wire         space = i == 6'd0 || i == 6'd2 || i == 6'd6 || i == 6'd10 || i == 6'd12 || i == 6'd14 ||
                         i == 6'd19 || i == 6'd23 || i == 6'd25;
    function [7:0] hex(input [3:0] n);
        hex = {4'd0, n} + (n < 4'd10 ? 8'h30 : 8'h37);
    endfunction

    // an image's line, character i (0-32): HDu, a space, the label, a space, the blocks, a space, the code, CR LF.
    // The label, the blocks and the code's text shift out, so each character comes from a fixed place.
    wire [3:0]   im_unit = sh[143:140];
    wire [7:0]   im_lab = sh[135:128];
    reg  [31:0]  code_text, ct = 32'd0;
    always @* case (q[139:136])
        4'd0: code_text = "OK  ";  4'd1: code_text = "FRAG";  4'd2: code_text = "DUP ";  4'd3: code_text = "EMPT";
        4'd4: code_text = "RAW ";  4'd5: code_text = "FAT?";  default: code_text = "ERR ";
    endcase
    reg  [7:0]   im_ch;
    always @*
        if (i == 6'd0) im_ch = im_unit == 4'hF ? "S" : "H";
        else if (i == 6'd1) im_ch = "D";
        else if (i == 6'd2) im_ch = im_unit == 4'hF ? " " : hex(im_unit);
        else if (i == 6'd3 || i == 6'd17 || i == 6'd26) im_ch = " ";
        else if (i < 6'd17) im_ch = im_lab < 8'h20 || im_lab > 8'h7E ? " " : im_lab;   // NUL and FFh padding
        else if (i < 6'd26) im_ch = hex(sh[31:28]);
        else if (i < 6'd31) im_ch = ct[31:24];
        else if (i == 6'd31) im_ch = 8'h0D;
        else im_ch = 8'h0A;

    always @(posedge clk) begin
        if (put && cnt != 5'd16) begin fifo[wp] <= rec; wp <= wp + 4'd1; end
        if (img_stb) begin img_pend <= 1'b1; img_hold <= img_rec; end
        else if (!op_stb) img_pend <= 1'b0;
        q <= fifo[rp];
        fresh <= cnt != 5'd0;                   // q holds a record written into an empty FIFO
        take <= 1'b0;
        go <= 1'b0;
        rdy_r <= rdy; go_d <= go;
        cnt <= cnt + (put && cnt != 5'd16 ? 5'd1 : 5'd0) - (take ? 5'd1 : 5'd0);
        if (!run) begin
            if (cnt != 5'd0 && fresh && !take) begin
                sh <= q; ct <= code_text; rp <= rp + 4'd1; take <= 1'b1; run <= 1'b1; i <= 6'd0; sp <= 1'b0;
            end
        end else if (rdy_r && !go && !go_d) begin
            go <= 1'b1;
            if (sh[144]) begin                  // an image
                if (i == 6'd33) begin go <= 1'b0; run <= 1'b0; end
                else begin
                    ch <= im_ch; i <= i + 6'd1;
                    if (i >= 6'd4 && i < 6'd17) sh[135:32] <= {sh[127:32], 8'h00};
                    if (i >= 6'd18 && i < 6'd26) sh[31:0] <= {sh[27:0], 4'h0};
                    if (i >= 6'd27 && i < 6'd31) ct <= {ct[23:0], 8'h00};
                end
            end else if (sp) begin ch <= 8'h20; sp <= 1'b0; end
            else if (i < 6'd32) begin
                ch <= hex(nib);
                sh <= {sh[144:128], sh[123:0], 4'h0}; sp <= space; i <= i + 6'd1;
            end else if (i == 6'd32) begin ch <= 8'h0D; i <= 6'd33; end
            else if (i == 6'd33) begin ch <= 8'h0A; i <= 6'd34; end
            else begin go <= 1'b0; run <= 1'b0; end
        end
    end

    uart_tx #(.DIV(DIV)) u (.clk(clk), .go(go), .data(ch), .ready(rdy), .tx(tx));
endmodule

`default_nettype wire
