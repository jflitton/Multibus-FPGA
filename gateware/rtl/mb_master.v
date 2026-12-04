// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// A role's bus-master cycles (docs/gateware.md, 215 role): one memory read or write at a time, through the
// arbiter (arbiter.v), with the stub's timing (stub_215_top.v), B6 and B7:
//   address, BHEN/ and write data out 6 clocks before the command (tAS, tDS >= 50 ns); the command until a clock after
//   XACK/ and at least 11 clocks (tCMD); 6 clocks after it (tAH, tDHW); XACK/ seen high and 10 clocks before the next (tCSEP);
//   1 ms with no XACK/ ends the cycle (B7) and flags it.
// Transfers as the real 215 makes them (its analyzer trace, 2026-12-02): a word at an even address with BHEN/ low; a
// byte, even or odd, on DAT0-7 with BHEN/ high (a 16-bit slave's swap buffer takes an odd one there). A word at an
// odd address goes as two byte cycles, low byte first. A write byte goes out on both halves of the data bus.
// Taking the transceivers: MASTER first, then the FPGA drives their A sides a clock later; DAT_DIR, then the data;
// letting go, the other way round (stub_215_top.v), so the FPGA and a transceiver never drive the same pin.
//
// `req` is a level: hold it, with the fields, until `ack`. Dropped before the cycle starts, it cancels. The bus is
// kept between cycles while `hold` is high and no other master asks (CBRQ/), else let go after each cycle.

module mb_master #(
    parameter integer BUS16 = 1  // S2-1: 1 = 16-bit data bus, 0 = 8-bit (every transfer a byte)
) (
    input  wire        clk,
    input  wire        stop,          // reset, INIT/, or the card not ready: everything let go at once
    input  wire        req,
    input  wire        wr,
    input  wire        wide,          // 16 bits; else a byte, in wdata[7:0] and rdata[7:0]
    input  wire [19:0] addr,
    input  wire [15:0] wdata,
    input  wire        hold,
    output reg         ack = 1'b0,    // one clock
    output reg  [15:0] rdata = 16'd0,
    output reg         timeout = 1'b0, // with ack: a cycle of this transfer had no XACK/ in 1 ms
    output wire        cycling,       // in a transfer (an abandoned request's still finishes)
    // the arbiter
    output reg         want = 1'b0,
    input  wire        have,
    input  wire        asked,         // CBRQ/ low
    // to the pins, logical (1 = asserted)
    output reg         master = 1'b0,
    output reg         oe = 1'b0,     // drive the address, BHEN/ and command transceivers' A sides
    output reg         d_dir = 1'b0,
    output reg         d_oe = 1'b0,
    output reg  [19:0] a_out = 20'd0,
    output reg  [15:0] d_out = 16'd0,
    output reg         bhen_out = 1'b0,
    output reg         mrdc_out = 1'b0,
    output reg         mwtc_out = 1'b0,
    input  wire        xack,
    input  wire [15:0] dat
);
    localparam [3:0] IDLE = 0, ASK = 1, TDB = 2, TURN = 3, CYC = 4, WDIR = 5, SETUP = 6, CMD = 7, HOLD = 8, SEP = 9,
                     NEXT = 10, OWN = 11, OFF = 12, LETGO = 13, REL = 14;
    reg [3:0]  st = IDLE;
    reg [16:0] n = 17'd0;
    reg        split = 1'b0, second = 1'b0, to = 1'b0;
    reg        fin = 1'b0, fin_to = 1'b0;  // CMD: XACK/ seen (or 1 ms gone), acted on a clock later (timing)
    reg [7:0]  lo = 8'd0;
    wire       w16 = wide && BUS16 != 0;
    assign cycling = st >= CYC && st <= NEXT;

    always @(posedge clk) begin
        n <= n + 17'd1;
        ack <= 1'b0;
        if (stop) begin
            st <= IDLE; want <= 1'b0; master <= 1'b0; oe <= 1'b0; d_dir <= 1'b0; d_oe <= 1'b0;
            mrdc_out <= 1'b0; mwtc_out <= 1'b0; fin <= 1'b0;
        end else case (st)
            IDLE: if (req) begin want <= 1'b1; st <= ASK; end
            ASK:  if (!req) begin want <= 1'b0; st <= REL; end
                  else if (have) begin n <= 17'd0; st <= TDB; end
            TDB:  if (n == 17'd8) begin master <= 1'b1; st <= TURN; end  // >= 50 ns after BUSY/ (R2.8)
            TURN: begin oe <= 1'b1; st <= req ? CYC : OFF; end
            CYC: begin                                                    // a transfer, or its second byte
                split <= w16 && addr[0];
                second <= 1'b0; to <= 1'b0;
                a_out <= addr;
                bhen_out <= w16 && !addr[0];
                d_out <= w16 && !addr[0] ? wdata : {2{wdata[7:0]}};
                n <= 17'd0;
                if (wr) begin d_dir <= 1'b1; st <= WDIR; end else st <= SETUP;
            end
            WDIR: begin d_oe <= 1'b1; n <= 17'd0; st <= SETUP; end
            SETUP: if (n == 17'd5) begin
                if (wr) mwtc_out <= 1'b1; else mrdc_out <= 1'b1;
                n <= 17'd0; st <= CMD;
            end
            CMD: if (!fin) begin
                if (xack && n >= 17'd10 || n == 17'd99_999) begin         // tCMD >= 100 ns; 1 ms (B7)
                    fin <= 1'b1; fin_to <= !xack;
                end
            end else begin                                                // the slave still holds XACK/ and data
                fin <= 1'b0;
                if (fin_to) to <= 1'b1;
                if (second) rdata <= {dat[7:0], lo};
                else if (split) lo <= dat[7:0];
                else rdata <= bhen_out ? dat : {8'h00, dat[7:0]};
                mrdc_out <= 1'b0; mwtc_out <= 1'b0; n <= 17'd0; st <= HOLD;
            end
            HOLD: if (n == 17'd5) begin
                d_oe <= 1'b0;
                n <= 17'd0; st <= SEP;
            end
            SEP: if (xack) n <= 17'd0;                                    // XACK/ high, then tCSEP
                 else if (n == 17'd10) begin d_dir <= 1'b0; st <= NEXT; end
            NEXT: if (split && !second) begin                             // the odd word's high byte
                second <= 1'b1;
                a_out <= addr + 20'd1;
                d_out <= {2{wdata[15:8]}};
                n <= 17'd0;
                if (wr) begin d_dir <= 1'b1; st <= WDIR; end else st <= SETUP;
            end else begin
                ack <= 1'b1; timeout <= to;
                st <= hold && !asked ? OWN : OFF;
            end
            OWN: if (asked || !hold) st <= OFF;                           // the requester's next, or let go
                 else if (req && !ack) st <= CYC;
            OFF:   begin oe <= 1'b0; st <= LETGO; end
            LETGO: begin master <= 1'b0; want <= 1'b0; st <= REL; end
            REL:   if (!have) st <= IDLE;
            default: st <= IDLE;
        endcase
    end
endmodule
