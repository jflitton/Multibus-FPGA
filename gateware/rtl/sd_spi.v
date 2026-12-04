// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The module's microSD card in SPI mode (docs/gateware.md, 215 role): its start-up, then 512-byte block reads and
// writes. SPI mode uses CLK, CMD (data to the card), DAT0 (from the card) and DAT3 (chip select); sdtest showed a
// card answering on those four. Mode 0: the clock idles low, data changes after a falling edge, the card takes it on
// the rising edge. The FPGA takes the card's bit at the falling edge: at 25 MHz the card's output delay (up to 14 ns,
// SD Physical Layer spec) leaves it valid from about 20 ns after the previous falling edge until after the next.
//
// Start-up, at 400 kHz or less (HALF_SLOW): 80 clocks deselected; CMD0 until R1 = 01h; CMD8 (2.7-3.6 V, check
// pattern AAh): illegal = a version 1 card, else its R7 must echo the pattern; CMD55 + ACMD41 (HCS for version 2)
// until R1 = 00h; for version 2, CMD58: OCR bit 30 (CCS) = block addressing; byte addressing gets CMD16 (512).
// Then the fast clock (HALF_FAST). CRCs are off in SPI mode except for CMD0 and CMD8, whose are fixed.
// Read: CMD17, R1 00h, the data token FEh, 512 bytes (out on rd_stb with idx), 2 CRC bytes ignored.
// Write: CMD24, R1 00h, a gap byte, FEh, 512 bytes (wr_byte: the byte at idx from a RAM port with a clock of
// latency), 2 CRC bytes, the data response (xxx0 010 1 = accepted), then busy (DAT0 low) until FFh.
// Each command: one FFh with the card selected first; one FFh deselected after. Timeouts end in `err`. A failed
// start-up is tried again every RETRY clocks, or at once for a request, which fails if it fails again. `lba` is the
// card's block number.

module sd_spi #(
    parameter integer HALF_SLOW   = 125,        // system clocks a half SD clock in start-up: 400 kHz at 100 MHz
    parameter integer HALF_FAST   = 2,          // then 25 MHz
    parameter integer INIT_LOOPS  = 3000,       // ACMD41 tries, about 1 s at 400 kHz
    parameter integer TOKEN_BYTES = 400_000,    // a read's data token: about 135 ms at 25 MHz
    parameter integer BUSY_BYTES  = 1_600_000,  // a write's busy: about 540 ms
    parameter integer RETRY       = 50_000_000  // a failed start-up again after 0.5 s
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,          // a block, taken when !busy
    input  wire        wr,
    input  wire [31:0] lba,
    output wire        busy,
    output reg         done = 1'b0,    // one clock, for a request; err with it
    output reg         err = 1'b0,
    output reg         ready = 1'b0,   // started up
    output reg  [8:0]  idx = 9'd0,     // the byte being read or written
    output reg  [7:0]  rd_byte = 8'd0,
    output reg         rd_stb = 1'b0,
    input  wire [7:0]  wr_byte,
    output reg         sclk = 1'b0,
    output reg         mosi = 1'b1,
    input  wire        miso,
    output reg         cs_n = 1'b1
);
    // ---- a byte each way
    reg  [7:0]  tx = 8'hFF, rx = 8'hFF;
    reg  [2:0]  bitn = 3'd0;
    reg  [7:0]  t = 8'd0;
    reg         miso_s = 1'b1;
    reg         xfer = 1'b0, xgo = 1'b0, fast = 1'b0;
    reg  [7:0]  xbyte = 8'hFF;
    wire [7:0]  half = fast ? HALF_FAST[7:0] - 8'd1 : HALF_SLOW[7:0] - 8'd1;
    always @(posedge clk) begin
        miso_s <= miso;
        if (!xfer) begin
            sclk <= 1'b0;
            if (xgo) begin xfer <= 1'b1; tx <= xbyte; mosi <= xbyte[7]; bitn <= 3'd0; t <= 8'd0; end
        end else if (t != half) t <= t + 8'd1;
        else begin
            t <= 8'd0;
            if (!sclk) sclk <= 1'b1;
            else begin
                sclk <= 1'b0;
                rx <= {rx[6:0], miso_s};
                if (bitn == 3'd7) begin xfer <= 1'b0; mosi <= 1'b1; end
                else begin bitn <= bitn + 3'd1; tx <= {tx[6:0], 1'b1}; mosi <= tx[6]; end
            end
        end
    end

    // ---- commands
    localparam [4:0] S_OFF = 0, S_PWR = 1, S_CMD = 2, S_R1 = 3, S_TAIL = 4, S_AFTER = 5, S_IDLE = 6, S_TOKEN = 7,
                     S_DATA = 8, S_CRC = 9, S_WGAP = 10, S_WTOK = 11, S_WDATA = 12, S_WWAIT = 13, S_WCRC = 14,
                     S_WRESP = 15, S_WBUSY = 16, S_DESEL = 17;
    localparam [2:0] C_CMD0 = 0, C_CMD8 = 1, C_CMD55 = 2, C_ACMD41 = 3, C_CMD58 = 4, C_CMD16 = 5, C_CMD17 = 6,
                     C_CMD24 = 7;
    reg [4:0]  st = S_OFF;
    reg [2:0]  which = C_CMD0;
    reg [47:0] frame = 48'd0;
    reg [3:0]  k = 4'd0;           // bytes of a frame, a reply or a tail
    reg [3:0]  tries = 4'd0;
    reg [31:0] tmo = 32'd0;        // loops or bytes waited
    reg [31:0] rt = 32'd0;         // clocks since a failed start-up
    reg [7:0]  r1 = 8'hFF;
    reg [31:0] tail = 32'd0;
    reg        v2 = 1'b0, ccs = 1'b0, op_wr = 1'b0, pend = 1'b0;
    reg [31:0] op_lba = 32'd0;
    assign busy = pend || st != S_IDLE && st != S_OFF;

    task send(input [5:0] cmd, input [31:0] arg, input [7:0] crc7, input [2:0] w);
        begin
            frame <= {2'b01, cmd, arg, crc7};
            which <= w; k <= 4'd0; cs_n <= 1'b0;
            xbyte <= 8'hFF; xgo <= 1'b1;           // one FFh with the card selected first
            st <= S_CMD;
        end
    endtask

    task finish(input e);                          // a request's end, or a failed start-up's
        begin
            done <= pend; err <= e; pend <= 1'b0;
            if (e && !ready) rt <= 32'd0;
            xbyte <= 8'hFF; xgo <= 1'b1; st <= S_DESEL;
        end
    endtask

    task ff(input [4:0] next);                     // read a byte: send FFh
        begin xbyte <= 8'hFF; xgo <= 1'b1; st <= next; end
    endtask

    always @(posedge clk) begin
        xgo <= 1'b0;
        done <= 1'b0;
        rd_stb <= 1'b0;
        if (rt != RETRY) rt <= rt + 32'd1;
        if (start && !busy) begin pend <= 1'b1; op_wr <= wr; op_lba <= lba; end
        if (rst) begin
            st <= S_OFF; cs_n <= 1'b1; ready <= 1'b0; fast <= 1'b0; pend <= 1'b0; err <= 1'b0; rt <= RETRY;
        end else if (!xfer && !xgo) case (st)
            S_OFF: if (pend || rt == RETRY) begin           // start up
                fast <= 1'b0; ready <= 1'b0; cs_n <= 1'b1; k <= 4'd0;
                ff(S_PWR);
            end
            S_PWR: if (k == 4'd9) begin tries <= 4'd0; send(6'd0, 32'd0, 8'h95, C_CMD0); end  // 10 bytes: 80 clocks
                   else begin k <= k + 4'd1; ff(S_PWR); end
            S_CMD: begin                                    // the frame, 6 bytes
                xbyte <= frame[47:40]; frame <= {frame[39:0], 8'hFF}; xgo <= 1'b1;
                if (k == 4'd5) begin k <= 4'd0; st <= S_R1; end else k <= k + 4'd1;
            end
            S_R1: if (k != 4'd0 && !rx[7]) begin            // R1: the first byte with bit 7 clear, within 8 (NCR)
                r1 <= rx; k <= 4'd0; tail <= 32'd0;
                if (which == C_CMD8 && !rx[2] || which == C_CMD58) ff(S_TAIL);
                else st <= S_AFTER;
            end else if (k == 4'd9) begin r1 <= 8'hFF; st <= S_AFTER; end
            else begin k <= k + 4'd1; ff(S_R1); end
            S_TAIL: begin                                   // R7 or R3: 4 more bytes
                tail <= {tail[23:0], rx};
                if (k == 4'd3) st <= S_AFTER;
                else begin k <= k + 4'd1; ff(S_TAIL); end
            end
            S_AFTER: case (which)                           // what the reply means
                C_CMD0: if (r1 == 8'h01) send(6'd8, 32'h0000_01AA, 8'h87, C_CMD8);
                        else if (tries == 4'd15) finish(1'b1);
                        else begin tries <= tries + 4'd1; send(6'd0, 32'd0, 8'h95, C_CMD0); end
                C_CMD8: if (r1 == 8'hFF) finish(1'b1);
                        else if (r1[2]) begin v2 <= 1'b0; tmo <= 32'd0; send(6'd55, 32'd0, 8'hFF, C_CMD55); end
                        else if (tail[11:0] == 12'h1AA) begin v2 <= 1'b1; tmo <= 32'd0; send(6'd55, 32'd0, 8'hFF, C_CMD55); end
                        else finish(1'b1);
                C_CMD55: send(6'd41, v2 ? 32'h4000_0000 : 32'd0, 8'hFF, C_ACMD41);
                C_ACMD41: if (r1 == 8'h00) begin
                              if (v2) send(6'd58, 32'd0, 8'hFF, C_CMD58);
                              else begin ccs <= 1'b0; send(6'd16, 32'd512, 8'hFF, C_CMD16); end
                          end else if (r1 != 8'h01 || tmo == INIT_LOOPS) finish(1'b1);
                          else begin tmo <= tmo + 32'd1; send(6'd55, 32'd0, 8'hFF, C_CMD55); end
                C_CMD58: if (r1 != 8'h00) finish(1'b1);
                         else if (tail[30]) begin ccs <= 1'b1; ready <= 1'b1; fast <= 1'b1; ff(S_DESEL); end
                         else begin ccs <= 1'b0; send(6'd16, 32'd512, 8'hFF, C_CMD16); end
                C_CMD16: if (r1 != 8'h00) finish(1'b1);
                         else begin ready <= 1'b1; fast <= 1'b1; ff(S_DESEL); end
                C_CMD17: if (r1 != 8'h00) finish(1'b1); else begin tmo <= 32'd0; ff(S_TOKEN); end
                default: if (r1 != 8'h00) finish(1'b1); else ff(S_WGAP);      // CMD24
            endcase
            S_IDLE: if (pend) begin
                if (op_wr) send(6'd24, ccs ? op_lba : {op_lba[22:0], 9'd0}, 8'hFF, C_CMD24);
                else send(6'd17, ccs ? op_lba : {op_lba[22:0], 9'd0}, 8'hFF, C_CMD17);
            end
            S_TOKEN: if (rx == 8'hFE) begin idx <= 9'd0; ff(S_DATA); end
                     else if (rx != 8'hFF || tmo == TOKEN_BYTES) finish(1'b1);   // an error token, or none
                     else begin tmo <= tmo + 32'd1; ff(S_TOKEN); end
            S_DATA: begin                                   // byte idx is in rx
                rd_byte <= rx; rd_stb <= 1'b1;
                if (idx == 9'd511) begin k <= 4'd0; ff(S_CRC); end
                else ff(S_DATA);
            end
            S_CRC: if (k == 4'd1) finish(1'b0); else begin k <= k + 4'd1; ff(S_CRC); end
            S_WGAP: begin xbyte <= 8'hFE; xgo <= 1'b1; idx <= 9'd0; st <= S_WTOK; end
            S_WTOK: begin xbyte <= wr_byte; xgo <= 1'b1; st <= S_WDATA; end
            S_WDATA: if (idx == 9'd511) begin k <= 4'd0; ff(S_WCRC); end
                     else begin idx <= idx + 9'd1; st <= S_WWAIT; end
            S_WWAIT: st <= S_WTOK;                          // the RAM's read of the new idx
            S_WCRC: if (k == 4'd1) begin tmo <= 32'd0; ff(S_WRESP); end else begin k <= k + 4'd1; ff(S_WCRC); end
            S_WRESP: if ((rx & 8'h11) == 8'h01) begin       // xxx0 sss1: the data response
                         if (rx[3:1] != 3'b010) finish(1'b1);
                         else begin tmo <= 32'd0; ff(S_WBUSY); end
                     end else if (tmo == 32'd8) finish(1'b1);
                     else begin tmo <= tmo + 32'd1; ff(S_WRESP); end
            S_WBUSY: if (rx == 8'hFF) finish(1'b0);
                     else if (tmo == BUSY_BYTES) finish(1'b1);
                     else begin tmo <= tmo + 32'd1; ff(S_WBUSY); end
            S_DESEL: begin cs_n <= 1'b1; ff(ready ? S_IDLE : S_OFF); end   // one FFh deselected
            default: st <= S_OFF;
        endcase
        if (rd_stb && st == S_DATA) idx <= idx + 9'd1;    // after each byte read out (not the last)
    end
endmodule
