// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The 215 role's disk images on the microSD (docs/gateware.md, 215 role): files HD0*.img to HD3*.img in the root
// directory of a FAT32 card are units 0-3, found each time the card starts up. A card whose block 0 doesn't end in
// 55AAh is a raw image instead, all of it unit 0 from block 0.
//
// Block 0 is either a partition table, the first partition FAT32 (type 0Bh or 0Ch), or the volume's own boot
// sector (a card with no partition table). The boot sector must be FAT32's: 512-byte sectors, no fixed root
// directory, no 16-bit FAT size. The root directory's clusters are followed through the FAT. A file is matched on
// its 8.3 name, which FAT keeps beside the long one: HD, the unit's digit, and the extension IMG. A long name
// "HD0 iNDX boot.img" has the short name HD0IND~1.IMG, so the rest of the long name is free; macOS's "._" files
// (_HD0IN~1.IMG) don't match. The first match for a unit is used, and a later one is reported. The long name's first
// 13 characters are the image's label in the log (else the 8.3 name).
//
// The 215 reads an image straight from the card, so its clusters must be one run: each file's FAT chain is checked,
// and a fragmented file isn't used (copied onto a freshly formatted card, a file is one run). Its size, in 512-byte
// blocks, bounds the unit.
//
// A log record for each image found and for a card that isn't FAT32: {unit (Fh: the card), code, label, blocks}.
// Codes: 0 used, 1 fragmented, 2 a second image for the unit, 3 empty, 4 raw card, 5 not FAT32, 6 read error.

`default_nettype none

module fat_scan #(
    parameter integer HOLD = 200_000_000     // the 215 waits up to 2 s from power-up for the first scan
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         sd_ready,
    // block reads through sd_spi.v, while `scanning`
    output reg          start = 1'b0,
    output reg  [31:0]  lba = 32'd0,
    input  wire         sd_busy,
    input  wire         sd_done,
    input  wire         sd_err,
    input  wire [8:0]   idx,
    input  wire [7:0]   rd_byte,
    input  wire         rd_stb,
    output wire         busy,                // operations wait: scanning, or the first card not yet started
    output reg          scanning = 1'b0,
    output reg  [3:0]   present = 4'd0,
    output reg  [127:0] base = 128'd0,       // unit u's first block on the card at [32u +: 32]
    output reg  [127:0] blocks = 128'd0,     // and its size in blocks
    output reg          log_stb = 1'b0,
    output reg  [143:0] log_rec = 144'd0     // {unit, code, label (13 bytes), blocks}
);
    localparam [3:0] C_OK = 0, C_FRAG = 1, C_DUP = 2, C_EMPTY = 3, C_RAW = 4, C_NOFAT = 5, C_ERR = 6;
    localparam [1:0] P_BOOT = 0, P_DIR = 1, P_NEXT = 2, P_WALK = 3;
    localparam [4:0] S_WAIT = 0, S_RQ = 1, S_RD = 2, S_B0 = 3, S_VBR = 4, S_GEO = 5, S_GEO2 = 6, S_CL = 7,
                     S_CL2 = 8, S_DIRB = 9, S_DIRD = 10, S_NEXTD = 11, S_W0 = 12, S_W1 = 13, S_W2 = 14, S_WALKD = 15,
                     S_OKU = 16, S_NEXTU = 17, S_END = 18, S_WU = 19;

    // ---- the first scan's hold
    reg  [27:0] held = 28'd0;
    reg         waited = 1'b0;           // held has reached HOLD (a flag, not a compare, for timing)
    reg         first = 1'b1, was_ready = 1'b0;
    assign busy = scanning || first && !waited;
    always @(posedge clk)
        if (rst) begin held <= 28'd0; waited <= HOLD == 0; end
        else if (!waited) begin held <= held + 28'd1; waited <= held == HOLD[27:0] - 28'd1; end

    // ---- what streams in while scanning, by phase
    reg  [1:0]   phase = P_BOOT;
    reg  [15:0]  bps = 16'd0, rsv = 16'd0, rootent = 16'd0, fatsz16 = 16'd0, sig = 16'd0;
    reg  [7:0]   jmp = 8'd0, spc = 8'd0, nfats = 8'd0, ptype = 8'd0;
    reg  [31:0]  fatsz = 32'd0, rootclus = 32'd0, pstart = 32'd0;
    reg  [255:0] ent = 256'd0;               // a directory entry, byte 0 at the top
    reg          ent_rdy = 1'b0;
    reg  [31:0]  fe = 32'd0;                 // a FAT entry, as it comes in
    reg  [6:0]   fe_k = 7'd0;
    reg          fe_rdy = 1'b0;
    always @(posedge clk) begin
        ent_rdy <= 1'b0;
        fe_rdy <= 1'b0;
        if (start && phase == P_BOOT) sig <= 16'd0;   // a boot sector's read: no signature until it comes
        if (rd_stb && scanning) case (phase)
            P_BOOT: case (idx)
                9'h000: jmp <= rd_byte;
                9'h00B: bps[7:0] <= rd_byte;      9'h00C: bps[15:8] <= rd_byte;
                9'h00D: spc <= rd_byte;
                9'h00E: rsv[7:0] <= rd_byte;      9'h00F: rsv[15:8] <= rd_byte;
                9'h010: nfats <= rd_byte;
                9'h011: rootent[7:0] <= rd_byte;  9'h012: rootent[15:8] <= rd_byte;
                9'h016: fatsz16[7:0] <= rd_byte;  9'h017: fatsz16[15:8] <= rd_byte;
                9'h024: fatsz[7:0] <= rd_byte;    9'h025: fatsz[15:8] <= rd_byte;
                9'h026: fatsz[23:16] <= rd_byte;  9'h027: fatsz[31:24] <= rd_byte;
                9'h02C: rootclus[7:0] <= rd_byte; 9'h02D: rootclus[15:8] <= rd_byte;
                9'h02E: rootclus[23:16] <= rd_byte; 9'h02F: rootclus[31:24] <= rd_byte;
                9'h1C2: ptype <= rd_byte;
                9'h1C6: pstart[7:0] <= rd_byte;   9'h1C7: pstart[15:8] <= rd_byte;
                9'h1C8: pstart[23:16] <= rd_byte; 9'h1C9: pstart[31:24] <= rd_byte;
                9'h1FE: sig[15:8] <= rd_byte;     9'h1FF: sig[7:0] <= rd_byte;
                default: ;
            endcase
            P_DIR: begin
                ent <= {ent[247:0], rd_byte};
                if (idx[4:0] == 5'd31) ent_rdy <= 1'b1;
            end
            default: begin                        // P_NEXT, P_WALK: 32-bit entries, little-endian
                fe <= {rd_byte, fe[31:8]};
                if (idx[1:0] == 2'd3) begin fe_rdy <= 1'b1; fe_k <= idx[8:2]; end
            end
        endcase
    end

    // ---- the volume: a FAT32 boot sector (its jump, as FatFs takes it, and a BPB only FAT32 has)
    reg  [31:0] part = 32'd0, fat_lba = 32'd0, data_lba = 32'd0;
    reg  [2:0]  sh = 3'd0;                   // log2 of sectors a cluster
    wire        spc_ok = spc != 8'd0 && (spc & (spc - 8'd1)) == 8'd0;
    wire        fat32 = sig == 16'h55AA && (jmp == 8'hEB || jmp == 8'hE9 || jmp == 8'hE8) && bps == 16'd512 &&
                        rootent == 16'd0 && fatsz16 == 16'd0 && fatsz != 32'd0 && (nfats == 8'd1 || nfats == 8'd2) &&
                        spc_ok && rsv != 16'd0;
    // the block's tests, a clock behind its bytes (done comes after the 2 CRC bytes)
    reg         is_fat32 = 1'b0, is_mbr = 1'b0, part_ok = 1'b0;
    always @(posedge clk) begin
        is_fat32 <= fat32; is_mbr <= sig == 16'h55AA; part_ok <= ptype == 8'h0B || ptype == 8'h0C;
    end
    reg  [31:0] clus = 32'd0, clus_lba = 32'd0, cl_m2 = 32'd0;
    reg  [4:0]  cl_ret = 5'd0;

    // ---- the directory: matches by unit
    reg  [3:0]   found = 4'd0;
    reg  [27:0]  c0 [0:3];
    reg  [31:0]  sz [0:3];
    reg  [103:0] lab [0:3];
    reg  [103:0] lfn = 104'd0;
    reg          lfn_ok = 1'b0, dir_end = 1'b0;
    reg  [7:0]   sec = 8'd0;                 // sector of the cluster
    reg          sec_last = 1'b0;            // sec is the cluster's last: a clock behind sec, for timing
    reg  [31:0]  nxt = 32'd0;
    function [7:0] eb(input [255:0] e, input integer i);
        eb = e[255 - 8 * i -: 8];
    endfunction
    wire [7:0]  e0 = eb(ent, 0), attr = eb(ent, 11), e21 = eb(ent, 21);
    wire        is_lfn = attr == 8'h0F;
    wire [103:0] lfn_chars = {eb(ent, 1), eb(ent, 3), eb(ent, 5), eb(ent, 7), eb(ent, 9), eb(ent, 14), eb(ent, 16),
                              eb(ent, 18), eb(ent, 20), eb(ent, 22), eb(ent, 24), eb(ent, 28), eb(ent, 30)};
    wire [103:0] short_name = {ent[255:192], ".", ent[191:168], " "};
    wire        hd = e0 == "H" && eb(ent, 1) == "D" && eb(ent, 2) >= "0" && eb(ent, 2) <= "3" &&
                     eb(ent, 8) == "I" && eb(ent, 9) == "M" && eb(ent, 10) == "G" && (attr & 8'h18) == 8'h00;
    wire [1:0]  e_unit = eb(ent, 2) - "0";
    wire [31:0] e_size = {eb(ent, 31), eb(ent, 30), eb(ent, 29), eb(ent, 28)};

    // ---- the walk of a unit's chain: clusters w_first to w_last, FAT sectors w_sec to w_end
    reg  [1:0]  u = 2'd0;
    reg  [27:0] w_first = 28'd0, w_last = 28'd0, w_sec = 28'd0, w_end = 28'd0;
    reg  [32:0] w_bytes = 33'd0;
    reg         bad = 1'b0;
    reg         w_found = 1'b0, w_empty = 1'b0; // unit u's entry, a clock after u changes (S_WU)
    reg         w_more = 1'b0;                  // FAT sectors left to walk
    reg  [27:0] w_c0 = 28'd0;
    reg  [31:0] w_sz = 32'd0;
    reg  [103:0] w_lab = 104'd0;
    reg  [27:0] fe_cl = 28'd0, fe_val = 28'd0;
    reg         fe_go = 1'b0;

    reg  [4:0]  st = S_WAIT, ret = S_WAIT;

    task rd(input [31:0] a, input [1:0] p, input [4:0] next);
        begin lba <= a; phase <= p; ret <= next; st <= S_RQ; end
    endtask
    // a line for the log: the unit and the code now, the record a clock later from what the code names
    reg         n_stb = 1'b0;
    reg  [3:0]  n_un = 4'd0, n_code = 4'd0;
    reg  [103:0] d_lab = 104'd0;            // a second image's name and size (C_DUP)
    reg  [31:0] d_n = 32'd0;
    task note(input [3:0] un, input [3:0] code);
        begin n_stb <= 1'b1; n_un <= un; n_code <= code; end
    endtask
    always @(posedge clk) begin
        log_stb <= n_stb;
        if (n_stb) case (n_code)
            C_OK, C_FRAG: log_rec <= {n_un, n_code, w_lab, w_sz >> 9};
            C_DUP:        log_rec <= {n_un, n_code, d_lab, d_n};
            C_EMPTY:      log_rec <= {n_un, n_code, w_lab, 32'd0};
            C_RAW:        log_rec <= {n_un, n_code, "raw card     ", 32'hFFFF_FFFF};
            C_NOFAT:      log_rec <= {n_un, n_code, "not FAT32    ", 32'd0};
            default:      log_rec <= {n_un, n_code, "read error   ", lba};
        endcase
    end
    task cl(input [31:0] c, input [4:0] next);      // clus_lba <= the first block of cluster c, then next
        begin cl_m2 <= c - 32'd2; cl_ret <= next; st <= S_CL; end
    endtask

    always @(posedge clk) begin
        start <= 1'b0;
        n_stb <= 1'b0;
        was_ready <= sd_ready;
        w_more <= w_sec != w_end;
        sec_last <= sec + 8'd1 == spc;
        w_found <= found[u]; w_empty <= sz[u] == 32'd0; w_c0 <= c0[u]; w_sz <= sz[u]; w_lab <= lab[u];
        // a FAT entry of the chain being walked: one run, ending at the file's last cluster
        fe_go <= 1'b0;
        if (fe_rdy && phase == P_WALK) begin
            fe_cl <= {w_sec[20:0], fe_k}; fe_val <= fe[27:0]; fe_go <= 1'b1;
        end
        if (fe_go && fe_cl >= w_first && fe_cl <= w_last)
            if (fe_cl == w_last ? fe_val < 28'hFFFFFF8 : fe_val != fe_cl + 28'd1) bad <= 1'b1;
        if (fe_rdy && phase == P_NEXT && fe_k == clus[6:0]) nxt <= {4'd0, fe[27:0]};
        // a directory entry
        if (ent_rdy && !dir_end) begin
            if (e0 == 8'h00) dir_end <= 1'b1;
            else if (is_lfn) begin
                lfn_ok <= e0 != 8'hE5 && e0[4:0] == 5'd1;
                lfn <= lfn_chars;
            end else begin
                lfn_ok <= 1'b0;
                if (e0 != 8'hE5 && hd) begin
                    if (found[e_unit]) begin
                        note({2'b00, e_unit}, C_DUP); d_lab <= lfn_ok ? lfn : short_name; d_n <= e_size >> 9;
                    end else begin
                        found[e_unit] <= 1'b1;
                        c0[e_unit] <= {e21[3:0], eb(ent, 20), eb(ent, 27), eb(ent, 26)};
                        sz[e_unit] <= e_size;
                        lab[e_unit] <= lfn_ok ? lfn : short_name;
                    end
                end
            end
        end

        if (rst) begin
            st <= S_WAIT; scanning <= 1'b0; first <= 1'b1; present <= 4'd0;
        end else case (st)
            S_WAIT: if (sd_ready && !was_ready) begin
                scanning <= 1'b1; present <= 4'd0; found <= 4'd0;
                rd(32'd0, P_BOOT, S_B0);
            end
            S_RQ: if (!sd_busy) begin start <= 1'b1; st <= S_RD; end
            S_RD: if (sd_done) begin
                if (sd_err) begin note(4'hF, C_ERR); st <= S_END; end
                else st <= ret;
            end

            // block 0: a raw image, the volume's boot sector, or a partition table
            S_B0: if (!is_mbr) begin
                present <= 4'b0001; base[31:0] <= 32'd0; blocks[31:0] <= 32'hFFFF_FFFF;
                note(4'h0, C_RAW); st <= S_END;
            end else if (is_fat32) begin part <= 32'd0; st <= S_GEO; end
            else if (part_ok) begin
                part <= pstart; rd(pstart, P_BOOT, S_VBR);
            end else begin note(4'hF, C_NOFAT); st <= S_END; end
            S_VBR: if (is_fat32) st <= S_GEO;
                   else begin note(4'hF, C_NOFAT); st <= S_END; end
            S_GEO: begin
                fat_lba <= part + {16'd0, rsv};
                sh <= spc[7] ? 3'd7 : spc[6] ? 3'd6 : spc[5] ? 3'd5 : spc[4] ? 3'd4 :
                      spc[3] ? 3'd3 : spc[2] ? 3'd2 : spc[1] ? 3'd1 : 3'd0;
                st <= S_GEO2;
            end
            S_GEO2: begin
                data_lba <= fat_lba + (nfats == 8'd2 ? {fatsz[30:0], 1'b0} : fatsz);
                clus <= rootclus; sec <= 8'd0; dir_end <= 1'b0; lfn_ok <= 1'b0;
                cl(rootclus, S_DIRB);
            end
            S_CL: begin clus_lba <= data_lba + (cl_m2 << sh); st <= S_CL2; end
            S_CL2: st <= cl_ret;

            // the root directory, a sector at a time, cluster by cluster through the FAT
            S_DIRB: rd(clus_lba + {24'd0, sec}, P_DIR, S_DIRD);
            S_DIRD: if (dir_end) begin u <= 2'd0; st <= S_WU; end
                    else if (!sec_last) begin sec <= sec + 8'd1; st <= S_DIRB; end
                    else begin sec <= 8'd0; rd(fat_lba + {7'd0, clus[31:7]}, P_NEXT, S_NEXTD); end
            S_NEXTD: if (nxt[27:0] < 28'd2 || nxt[27:0] >= 28'hFFFFFF8) begin u <= 2'd0; st <= S_WU; end
                     else begin clus <= nxt; cl(nxt, S_DIRB); end

            // each unit's file: its chain, then where it starts
            S_WU: st <= S_W0;
            S_W0: if (!w_found) st <= S_NEXTU;
                  else if (w_empty) begin note({2'b00, u}, C_EMPTY); st <= S_NEXTU; end
                  else begin
                      w_first <= w_c0; bad <= w_c0 < 28'd2;
                      w_bytes <= {1'b0, w_sz} + (33'h200 << sh) - 33'd1;    // rounded up to whole clusters
                      st <= S_W1;
                  end
            S_W1: begin
                w_last <= w_first + (w_bytes >> (6'd9 + {3'd0, sh})) - 28'd1;
                w_sec <= {7'd0, w_first[27:7]};
                st <= S_W2;
            end
            S_W2: begin
                w_end <= {7'd0, w_last[27:7]};
                rd(fat_lba + {4'd0, w_sec}, P_WALK, S_WALKD);
            end
            S_WALKD: if (fe_rdy || fe_go) ;                                 // the last entry's check
                     else if (w_more) begin
                         w_sec <= w_sec + 28'd1;
                         rd(fat_lba + {4'd0, w_sec + 28'd1}, P_WALK, S_WALKD);
                     end else if (bad) begin
                         note({2'b00, u}, C_FRAG); st <= S_NEXTU;
                     end else cl({4'd0, w_first}, S_OKU);
            S_OKU: begin
                present[u] <= 1'b1;
                base[32 * u +: 32] <= clus_lba;
                blocks[32 * u +: 32] <= w_sz >> 9;
                note({2'b00, u}, C_OK);
                st <= S_NEXTU;
            end
            S_NEXTU: if (u == 2'd3) st <= S_END;
                     else begin u <= u + 2'd1; st <= S_WU; end
            S_END: begin scanning <= 1'b0; first <= 1'b0; phase <= P_BOOT; st <= S_WAIT; end
            default: st <= S_WAIT;
        endcase
    end
endmodule

`default_nettype wire
