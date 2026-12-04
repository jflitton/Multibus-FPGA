// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The CSU role (R3; docs/gateware.md, CSU role): the NRM's Central Storage Unit, 512 KB in the module's SDRAM behind
// the board's page map, with its 8741 as the CPIO's ROMs use it and as the real board answered on the analyzer
// (2026-12-03). It sits in the 215 role's bitstream, so the 215's own transfers into the map come in on the m_ port
// (bm_route.v) instead of over the bus.
//
// The map: 128 pages of 8 KB over the 1 MB bus, each unmapped or on one of 64 physical pages. After INIT/ it holds
// the power-on map, bus pages P0 to P0 + NP - 1 on physical pages 0 up (the NRM: 60000-DFFFF, all 512 KB).
// A20-A23 aren't decoded: the NRM doesn't drive them, and its boot ROM programs all 16 megabytes alike.
//
// The 8741 (status and command at PORT, result and parameter at PORT + 1), as the CPIO sees it:
//   status: bit 0 low = a result waiting; bit 1 high = it takes a byte; bit 2 high = ready for a command (no
//     parameters owed, nothing being done); bit 3 low = the last byte written was a command; bits 4-7 high.
//     Idle FFh; F3h after 88h, FBh after each parameter, as traced. Bits 1-2 are low only while a map change is
//     applied, about 1 us; the ROMs poll them without a timeout.
//   00h: drops any parameters owed and the result. 0Dh: result SELFTEST (08h, the power-up test's PASSED).
//   88h + five parameters (megabyte, first bus page, count, 0 map / 1 unmap, first physical page): the boot ROM's
//     map change (07FB), applied a page a clock. Anything else: taken, and nothing done.
//   The result port reads FFh until a result is given, then the last one.
//
// A memory cycle (MRDC/ or MWTC/ on a mapped page, no INH1/ or INH2/): one SDRAM block, its word picked or its bytes
// written (byte steering as B9: an 8-bit master's odd byte comes and goes on DAT0-7), then XACK/. A write's XACK/
// comes when the SDRAM takes the block; one block waits in sdram.v at most, in order, so a read after it sees it.
// An I/O cycle at PORT or PORT + 1 answers three clocks after it's seen (a read's byte a clock after that). XACK/, DAT_DIR and the data drive drop
// straight from the command and inhibit pins (stub_mem_top.v's release, within B8's 65 ns and R3.3's 100 ns).
// The bus slave goes first at the SDRAM; the 215's transfers wait for it.

`default_nettype none

module csu #(
    parameter integer ON = 1,
    parameter [15:0] PORT = 16'h0060,
    parameter [6:0]  P0 = 7'h30,      // power-on map: bus pages P0 ...
    parameter [7:0]  NP = 8'd64,      // ... NP of them, on physical pages 0 up
    parameter [7:0]  SELFTEST = 8'h08
) (
    input  wire         clk,
    input  wire         stop,          // reset, INIT/, or the card not ready: the power-on map again
    // the bus through card_io.v, 1 = asserted
    input  wire [19:0]  adr,
    input  wire [15:0]  dat,
    input  wire         bhen, mrdc, mwtc, iorc, iowc, inh1, inh2,
    input  wire         master,        // the card has the bus: its cycles aren't this slave's
    // the same lines at the pins, 0 = asserted, for the release
    input  wire         MRDC_n, MWTC_n, IORC_n, IOWC_n, INH1_n, INH2_n,
    output wire         xack_en,
    output wire         dat_dir,
    output wire         d_drive,
    output wire [15:0]  d_out,
    // the 215's own transfers (bm_route.v): a word at an even address, or a byte in wdata[7:0] and rdata[7:0]
    input  wire [19:0]  m_addr,
    output wire         m_hit,         // m_addr's page is mapped
    input  wire         m_req,         // a level, held with the fields until m_ack
    input  wire         m_wr,
    input  wire         m_wide,
    input  wire [15:0]  m_wdata,
    output reg          m_ack = 1'b0,
    output reg  [15:0]  m_rdata = 16'd0,
    // the SDRAM (sdram.v, BYTE_EN), its first 512 KB: 16-byte blocks
    output reg          sd_req_valid = 1'b0,
    input  wire         sd_req_ready,
    output reg          sd_req_we = 1'b0,
    output reg  [14:0]  sd_req_blk = 15'd0,
    output reg  [127:0] sd_req_wdata = 128'd0,
    output reg  [15:0]  sd_req_be = 16'd0,
    input  wire         sd_rd_valid,
    input  wire [127:0] sd_rd_data,
    output wire         active         // a cycle or transfer in progress (an LED)
);
    // ---- the map: {mapped, physical page}, written by the power-on sweep and by 88h
    reg  [6:0] map [0:127];
    reg  [6:0] s_ent = 7'd0;           // adr's page, a clock late: the address leads the command by 50 ns (tAS)
    reg        s_port = 1'b0;          // adr is PORT or PORT + 1, the same way
    wire [6:0] m_ent = map[m_addr[19:13]];
    always @(posedge clk) begin
        s_ent <= map[adr[19:13]];
        s_port <= adr[15:1] == PORT[15:1];
    end
    assign m_hit = ON != 0 && m_ent[6];

    reg        ini = 1'b1;             // sweeping the power-on map in
    reg  [6:0] ii = 7'd0;
    wire [6:0] ii_off = ii - P0;
    reg        apl = 1'b0;             // applying 88h
    reg  [6:0] ap_bus = 7'd0;
    reg  [5:0] ap_phys = 6'd0;
    reg  [7:0] ap_left = 8'd0;
    reg        ap_more = 1'b0;         // ap_left isn't 0 (a register, for the RAM's write enable)
    reg        ap_unmap = 1'b0;
    always @(posedge clk) begin
        if (ini)
            map[ii] <= {{1'b0, ii_off} < {1'b0, NP}, ii_off[5:0]};
        else if (apl && ap_more)
            map[ap_bus] <= {!ap_unmap, ap_phys};
    end

    // ---- the 8741
    reg  [7:0] cmd = 8'd0;
    reg  [2:0] owed = 3'd0;            // parameters still to come
    reg  [7:0] par0 = 8'd0, par1 = 8'd0, par2 = 8'd0, par3 = 8'd0;
    reg        obf = 1'b0;
    reg  [7:0] result = 8'hFF;
    reg        last_cmd = 1'b0;
    wire [7:0] status = {4'hF, !last_cmd, owed == 3'd0 && !apl, !apl, !obf};

    // ---- the bus slave
    wire       mcyc = ON != 0 && (mrdc || mwtc) && s_ent[6] && !inh1 && !inh2 && !master;
    wire       icyc = ON != 0 && (iorc || iowc) && s_port && !master;
    reg        act = 1'b0, mem = 1'b0, read = 1'b0, a0 = 1'b0, steer = 1'b0;
    reg        rd = 1'b0, drive = 1'b0, ack = 1'b0;
    reg  [15:0] mem_q = 16'd0;         // a memory read's word, from the sequencer
    reg  [7:0]  io_q = 8'd0;           // a port read's byte
    assign d_out = mem ? mem_q : {2{io_q}};  // two registers, so neither's logic meets the other's
    reg  [1:0] step = 2'd0;
    reg        s_pend = 1'b0;          // the slave's SDRAM access, waiting for the sequencer
    reg        s_data = 1'b0;          // its read data is in d_out: DAT_DIR, drive, XACK/ follow
    reg        s_we = 1'b0;
    reg  [18:0] s_pa = 19'd0;          // physical byte address
    reg  [15:0] s_wd = 16'd0;
    reg  [1:0] s_be = 2'b00;
    wire [7:0] w_byte = adr[0] && bhen ? dat[15:8] : dat[7:0];  // a port write's byte
    wire       odd8 = adr[0] && !bhen;

    // ---- the SDRAM sequencer: one access at a time, the slave's first
    reg        sq = 1'b0;              // an access out
    reg        sq_slave = 1'b0;
    reg        sq_wait = 1'b0;         // a read, taken, its data not back
    reg  [2:0] sq_w = 3'd0;            // the word in the block
    reg        sq_hi = 1'b0;           // the 215's byte read: the odd byte
    reg        s_done = 1'b0;          // the slave's access has finished (one clock)
    wire       m_go = m_req && !m_ack;  // routed here on m_hit; served even if a map change lands meanwhile

    always @(posedge clk) begin
        s_done <= 1'b0;
        m_ack <= 1'b0;

        // the power-on map, and 88h's pages
        if (stop) begin
            ini <= 1'b1; ii <= 7'd0; apl <= 1'b0;
        end else if (ini) begin
            ii <= ii + 7'd1;
            if (ii == 7'd127) ini <= 1'b0;
        end else if (apl) begin
            if (!ap_more) apl <= 1'b0;
            else begin
                ap_left <= ap_left - 8'd1; ap_more <= ap_left != 8'd1;
                ap_bus <= ap_bus + 7'd1; ap_phys <= ap_phys + 6'd1;
            end
        end

        // the sequencer
        if (stop) begin
            sq <= 1'b0; sq_wait <= 1'b0; sd_req_valid <= 1'b0;
        end else if (!sq) begin
            if (s_pend) begin
                sq <= 1'b1; sq_slave <= 1'b1; s_pend <= 1'b0;
                sd_req_valid <= 1'b1; sd_req_we <= s_we; sd_req_blk <= s_pa[18:4]; sq_w <= s_pa[3:1];
                sd_req_wdata <= {8{s_wd}}; sd_req_be <= {14'd0, s_be} << {s_pa[3:1], 1'b0};
            end else if (m_go) begin
                sq <= 1'b1; sq_slave <= 1'b0; sq_hi <= m_addr[0];
                sd_req_valid <= 1'b1; sd_req_we <= m_wr; sd_req_blk <= {m_ent[5:0], m_addr[12:4]};
                sq_w <= m_addr[3:1];
                sd_req_wdata <= {8{m_wide ? m_wdata : {m_wdata[7:0], m_wdata[7:0]}}};
                sd_req_be <= {14'd0, m_wide || m_addr[0], m_wide || !m_addr[0]} << {m_addr[3:1], 1'b0};
            end
        end else if (sd_req_valid) begin
            if (sd_req_ready) begin
                sd_req_valid <= 1'b0;
                if (sd_req_we) begin
                    sq <= 1'b0;
                    if (sq_slave) s_done <= 1'b1; else m_ack <= 1'b1;
                end else
                    sq_wait <= 1'b1;
            end
        end else if (sq_wait && sd_rd_valid) begin
            sq_wait <= 1'b0; sq <= 1'b0;
            if (sq_slave) begin
                s_done <= 1'b1;
                mem_q <= {sd_rd_data[16 * sq_w + 8 +: 8],
                          steer ? sd_rd_data[16 * sq_w + 8 +: 8] : sd_rd_data[16 * sq_w +: 8]};
            end else begin
                m_ack <= 1'b1;
                m_rdata <= sq_hi ? {8'd0, sd_rd_data[16 * sq_w + 8 +: 8]} : sd_rd_data[16 * sq_w +: 16];
            end
        end

        // the slave
        if (stop || ini) begin
            act <= 1'b0; rd <= 1'b0; drive <= 1'b0; ack <= 1'b0; s_pend <= 1'b0; s_data <= 1'b0;
        end else if (!act) begin
            // not while the sequencer still has an abandoned cycle's access: its end would be taken for this one's
            if ((mcyc || icyc) && !(sq && sq_slave) && !s_pend) begin
                act <= 1'b1; mem <= mcyc; read <= mcyc ? mrdc : iorc; a0 <= adr[0]; steer <= odd8; step <= 2'd0;
                if (mcyc) begin
                    s_pend <= 1'b1; s_we <= mwtc; s_pa <= {s_ent[5:0], adr[12:0]};
                    s_wd <= {odd8 ? dat[7:0] : dat[15:8], dat[7:0]};
                    s_be <= {adr[0] || bhen, !adr[0]};
                end
                if (icyc && iorc && adr[0]) obf <= 1'b0;
                if (icyc && iowc) begin
                    last_cmd <= !adr[0];
                    if (!adr[0]) begin
                        cmd <= w_byte; owed <= 3'd0;
                        case (w_byte)
                            8'h00: obf <= 1'b0;
                            8'h0D: begin result <= SELFTEST; obf <= 1'b1; end
                            8'h88: owed <= 3'd5;
                            default: ;
                        endcase
                    end else if (owed != 3'd0) begin
                        owed <= owed - 3'd1;
                        case (owed)
                            3'd5: par0 <= w_byte;
                            3'd4: par1 <= w_byte;
                            3'd3: par2 <= w_byte;
                            3'd2: par3 <= w_byte;
                            default: if (cmd == 8'h88) begin  // the fifth: apply
                                apl <= 1'b1; ap_bus <= par1[6:0]; ap_left <= par2; ap_more <= par2 != 8'd0;
                                ap_unmap <= par3[0];
                                ap_phys <= w_byte[5:0];
                            end
                        endcase
                    end
                end
            end
        end else if (mem ? !(mrdc || mwtc) : !(iorc || iowc)) begin
            act <= 1'b0; rd <= 1'b0; drive <= 1'b0; ack <= 1'b0; s_data <= 1'b0;
        end else if (mem) begin
            if (s_done) begin
                if (read) begin s_data <= 1'b1; rd <= 1'b1; end
                else ack <= 1'b1;
            end else if (s_data) begin
                if (!drive) drive <= 1'b1;
                else ack <= 1'b1;
            end
        end else begin
            if (step != 2'd3) step <= step + 2'd1;
            case (step)
                2'd0: begin rd <= read; io_q <= a0 ? result : status; end
                2'd1: drive <= read;
                2'd2: ack <= 1'b1;
                default: ;
            endcase
        end
    end

    // Straight from the pins (low = asserted): the command still on, and no inhibit on a memory cycle
    wire live    = mem ? (!MRDC_n || !MWTC_n) && INH1_n && INH2_n : !IORC_n || !IOWC_n;
    wire live_rd = mem ? !MRDC_n && INH1_n && INH2_n : !IORC_n;
    assign xack_en = act && ack && live;
    assign dat_dir = act && rd && live_rd;
    assign d_drive = act && drive && live_rd;
    assign active = act || sq;
endmodule

`default_nettype wire
