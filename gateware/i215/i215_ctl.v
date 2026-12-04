// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The iSBC 215's host protocol at the command level (docs/gateware.md, 215B role): the logic of the
// MAME model that boots iNDX in nrm-mame (isbc215_cmd.cpp), checked against the 215B's own firmware (addresses in
// it are given in hex below) and the 215 manual. Every host access goes through mb_master.v; sectors come from
// sd_spi.v.
//
// Wake-up port (wake, wake_val): 02 holds the board in reset; 00 lets it go; 01 is a channel attention: the first
// after a reset initializes (the WUB's CCB pointer read, the CCB's busy flag cleared), each later one starts an
// operation, or waits for the one running. (The INT line is cleared by any write, in the top level.)
// Blocks: WUB = WUA x 16: +2 CCB pointer. CCB +0 command, +1 busy (FF while an operation runs), +2 pointer to CIB+4,
// +9 channel 2's busy flag (FF from one completion to the next channel attention). CIB +1 operation status, +3 status
// semaphore (FF when posted; the host clears it, and the board waits for that), +8 IOPB pointer. IOPB +4 actual count
// (32 bits), +8 device code, +A unit, +B function, +C modifier (bit 0: no interrupt), +E cylinder, +10 head, +11
// sector, +12 buffer pointer, +16 requested count (32 bits).
// Functions: 00 Initialize, 04 Read, 06 Write, 0F Diagnostic (the boot ROM and iNDX); 0E Buffer I/O (the power-up
// test); 01 Transfer Status (after an error). Any other fails with a hard error. Status: bit 0 complete, bits 4-5
// unit, bit 6 hard error, bit 7 summary error: C1h | unit for every error here.
// Units 0-3 are the disk images fat_scan.v finds on the microSD (HD0*.img to HD3*.img, or a raw card as unit 0): a
// unit's block = (cyl x heads + head) x sectors + sector from its image's first, running on across tracks and
// cylinders, within the image. Heads, sectors and cylinders are the unit's last Initialize table with cylinders, and
// Wini_P35's (R2.6) until one comes. A unit with no image is not ready, as the 215B posts a unit that isn't
// connected, to an Initialize whose table has cylinders (023Ch; the power-up test then prints NOT INSTALLED). A table
// of zeros passes it, as the boot ROM and iNDX send units they don't use. Operations wait while the card is scanned
// (`hold`); the first channel attention after a reset doesn't, as the power-up test allows it only a few ms.
// Initialize's actual count is CFCE7B45h for unit 0 (bits 1-0 = 01: a 215B, R2.5) and 8 for the others, as the
// 215B's firmware writes. It answers within 50 us: iNDX polls only that long before falling back to a 1.74 s wait.

module i215_ctl #(
    parameter [15:0] WUA       = 16'h2063,
    parameter integer CYLS     = 525,      // each unit's geometry until an Initialize sets it: Wini_P35 (R2.6)
    parameter integer HEADS    = 5,
    parameter integer SECTORS  = 23,
    parameter integer RETRY_US = 100       // the status semaphore checked again after this long
) (
    input  wire        clk,
    input  wire        stop,               // reset, INIT/, or the card not ready
    input  wire        wake,               // one clock: a write to the wake-up port
    input  wire [1:0]  wake_val,
    // fat_scan.v: the images
    input  wire        hold,
    input  wire [3:0]  present,
    input  wire [127:0] img_base,          // unit u's first block on the card at [32u +: 32]
    input  wire [127:0] img_blocks,        // and its size in blocks
    output reg         irq = 1'b0,         // one clock: interrupt the host
    output reg  [1:0]  mode = 2'd1,        // 0 held, 1 waiting to initialize, 2 idle, 3 busy: for the LEDs
    // mb_master.v
    output reg         bm_req = 1'b0,
    output reg         bm_wr = 1'b0,
    output reg         bm_wide = 1'b0,
    output reg  [19:0] bm_addr = 20'd0,
    output reg  [15:0] bm_wdata = 16'd0,
    output reg         bm_hold = 1'b0,
    input  wire        bm_ack,
    input  wire        bm_cycling,         // mb_master.v is in a cycle
    input  wire [15:0] bm_rdata,
    // sd_spi.v
    output reg         sd_start = 1'b0,
    output reg         sd_wr = 1'b0,
    output reg  [31:0] sd_lba = 32'd0,
    input  wire        sd_busy,
    input  wire        sd_done,
    input  wire        sd_err,
    input  wire        sd_ready,
    input  wire [8:0]  sd_idx,
    input  wire [7:0]  sd_rd_byte,
    input  wire        sd_rd_stb,
    output wire [7:0]  sd_wr_byte,
    // the last operation, for the log
    output reg         op_done = 1'b0,     // one clock
    output wire [127:0] op_rec
);
    localparam [1:0] HELD = 0, NEED_INIT = 1, IDLE = 2, BUSY = 3;
    localparam [7:0] F_INIT = 8'h00, F_STATUS = 8'h01, F_FORMAT = 8'h02, F_READ = 8'h04, F_WRITE = 8'h06,
                     F_BUFIO = 8'h0E, F_DIAG = 8'h0F;
    // Status (CIB byte 1): 01h done, the unit in bits 4-5; a hard error adds 80h (summary) and 40h (hard), as the
    // firmware posts it (00E4h). Every error here is hard.
    localparam [7:0] ST_DONE = 8'h01, ST_HARD = 8'hC1;
    // Hard error bits (Transfer Status bytes 0-1; the 215 manual, Table 3-2): B invalid command, C sector not found
    // (a microSD block that wouldn't read or write), D invalid address, E selected unit not ready. A unit byte with
    // bits outside 13h set gets D and E, as the firmware gives it (0059h).
    localparam [15:0] HE_INVALID = 16'h0800, HE_MEDIA = 16'h1000, HE_ADDRESS = 16'h2000, HE_NOT_READY = 16'h4000,
                      HE_UNIT = 16'h6000;
    localparam [19:0] WUB = {WUA, 4'h0};

    // ---- the buffer: sectors at 000-1FF, the board's 2 KB RAM (its 4000-47FF) at 800-FFF. Port A is the logic's,
    // and takes the card's bytes as a sector comes in (nothing else uses the buffer then); port B reads for the card.
    // (This Yosys maps a RAM with two write ports to flip-flops.)
    reg  [7:0]  ram [0:4095];
    reg  [11:0] ra = 12'd0;
    reg  [7:0]  ra_wd = 8'd0, ra_q = 8'd0;
    reg         ra_we = 1'b0;
    reg  [7:0]  rb_q = 8'd0;
    wire [11:0] pa = sd_rd_stb ? {3'd0, sd_idx} : ra;
    always @(posedge clk) begin
        if (sd_rd_stb || ra_we) ram[pa] <= sd_rd_stb ? sd_rd_byte : ra_wd;
        ra_q <= ram[pa];
    end
    always @(posedge clk) rb_q <= ram[{3'd0, sd_idx}];
    assign sd_wr_byte = rb_q;

    // ---- the operation
    reg [1:0]  ca_mode = NEED_INIT;
    reg        pending = 1'b0, ch2 = 1'b0;
    reg [19:0] ccb = 20'd0, cib = 20'd0, iopb = 20'd0, ptr = 20'd0, buf0 = 20'd0;
    reg [15:0] dev = 16'd0, mods = 16'd0, cyl = 16'd0, hard = 16'd0, tmp = 16'd0;
    reg [15:0] e_cyl = 16'd0;                   // the failed operation's address, for Transfer Status
    reg [7:0]  e_head = 8'd0, e_sector = 8'd0;
    reg [7:0]  unit = 8'd0, func = 8'd0, head = 8'd0, sector = 8'd0, status = 8'd0;
    reg [31:0] count = 32'd0, actual = 32'd0, left = 32'd0, lba = 32'd0;
    reg [15:0] remain = 16'd0;                  // bytes left in this DMA run
    reg        to_host = 1'b0, board = 1'b0;
    reg        tbl_cyls = 1'b0;                 // Initialize's drive table has a cylinder count
    reg [7:0]  lo = 8'd0, hi = 8'd0;
    reg [31:0] pattern = 32'd0;                 // Format's user pattern, its byte 1 lowest
    reg [23:0] wait_n = 24'd0;
    reg [6:0]  st = 7'd0, ret = 7'd0, dma_ret = 7'd0, ptr_ret = 7'd0;
    reg [19:0] ptr_addr = 20'd0;
    reg [15:0] ptr_off = 16'd0;

    localparam [6:0]
        S_IDLE = 0, S_BUS = 1, S_INIT0 = 2, S_INIT1 = 3, S_INIT2 = 4,
        S_START = 5, S_ST1 = 6, S_ST2 = 7, S_ST3 = 8, S_ST4 = 9, S_ST5 = 10, S_ST6 = 11,
        S_IO0 = 12, S_IO1 = 13, S_IO2 = 14, S_IO3 = 15, S_IO4 = 16, S_IO5 = 17, S_IO6 = 18, S_IO7 = 19, S_IO8 = 20,
        S_DISPATCH = 21, S_PTR0 = 22, S_PTR1 = 23, S_PTR2 = 24,
        S_TBL0 = 25, S_TBL1 = 26, S_TBL2 = 27, S_TBL3 = 28,
        S_XFER = 29, S_XF1 = 30, S_XF2 = 31, S_XSD = 32, S_XSDW = 33, S_XNEXT = 34, S_XFILL = 35, S_XLBA = 36,
        S_BIO = 37, S_TS0 = 38, S_TS1 = 39,
        S_DONE0 = 40, S_DONE1 = 41, S_SEM = 42, S_SEMW = 43, S_DONE2 = 44, S_DONE3 = 45, S_DONE4 = 46, S_DONE5 = 47,
        S_DMA = 48, S_DRD0 = 49, S_DRD1 = 50, S_DRD2 = 51, S_DWR0 = 52, S_DWR1 = 53, S_DSTEP = 54, S_DRD3 = 55,
        S_DRD4 = 56, S_TBL4 = 57, S_DSET = 58, S_LBA0 = 59, S_LBA1 = 60, S_LBA2 = 61, S_LBA3 = 62,
        S_FMT1 = 63, S_FMT2 = 64, S_FMT3 = 65, S_FMT4 = 66, S_FMT5 = 67;

    // a host access, then on to `next`
    task bus(input [19:0] a, input w, input wd, input [15:0] d, input [6:0] next);
        begin
            bm_addr <= a; bm_wr <= w; bm_wide <= wd; bm_wdata <= d; bm_req <= 1'b1; bm_hold <= 1'b1;
            ret <= next; st <= S_BUS;
        end
    endtask
    // a segment:offset pointer at a, into ptr, then on to `next`
    task pointer(input [19:0] a, input [6:0] next);
        begin ptr_addr <= a; ptr_ret <= next; st <= S_PTR0; end
    endtask
    // a DMA run of `n` bytes between the buffer at `r` and the host at ptr, then on to `next`
    task dma(input th, input brd, input [11:0] r, input [15:0] n, input [6:0] next);
        begin to_host <= th; board <= brd; ra <= r; remain <= n; dma_ret <= next; st <= S_DSET; end
    endtask
    task fail(input [7:0] s, input [15:0] h);
        begin
            status <= s | {2'b00, unit[1:0], 4'h0}; hard <= h; st <= S_DONE0;
            e_cyl <= cyl; e_head <= head; e_sector <= sector;
        end
    endtask

    // each unit's geometry, and the operation's unit's: settled a clock after `unit` (dispatch is later)
    reg  [63:0]  g_cyls = {4{CYLS[15:0]}};
    reg  [31:0]  g_heads = {4{HEADS[7:0]}}, g_secs = {4{SECTORS[7:0]}};
    reg  [15:0]  u_cyls = 16'd0, t_cyls = 16'd0;
    reg  [7:0]   u_heads = 8'd0, u_secs = 8'd0, t_heads = 8'd0, t_secs = 8'd0;
    reg  [31:0]  u_base = 32'd0, u_blocks = 32'd0;
    reg          u_present = 1'b0;
    always @(posedge clk) begin
        u_cyls <= g_cyls[16 * unit[1:0] +: 16];
        u_heads <= g_heads[8 * unit[1:0] +: 8];
        u_secs <= g_secs[8 * unit[1:0] +: 8];
        u_base <= img_base[32 * unit[1:0] +: 32];
        u_blocks <= img_blocks[32 * unit[1:0] +: 32];
        u_present <= present[unit[1:0]];
    end
    // the address outside the unit's geometry: registered (timing), as cyl, head and sector settle well before
    // dispatch. Format leaves the sector out: it formats the whole track.
    reg          chs_out = 1'b0, track_out = 1'b0;
    always @(posedge clk) begin
        track_out <= cyl >= u_cyls || head >= u_heads;
        chs_out <= cyl >= u_cyls || head >= u_heads || sector >= u_secs;
    end
    // the block, (cyl x heads + head) x sectors + sector: two products by shift and add, 8 clocks each
    reg  [31:0]  m_a = 32'd0, m_acc = 32'd0;
    reg  [7:0]   m_b = 8'd0;
    reg  [2:0]   m_n = 3'd0;
    reg          m_second = 1'b0;

    wire [11:0] ra_next = board ? {1'b1, ra[10:0] + 11'd1} : ra + 12'd1;
    // a word transfer: the host address even, 2 bytes left. Registered (timing): S_DSET gives it a clock to follow
    // ptr and remain, which change only before it
    reg         two = 1'b0;
    always @(posedge clk) two <= !ptr[0] && remain[15:1] != 15'd0;
    wire        big = |left[31:10] || left[9] && |left[8:0];   // over a sector left (no carry chain: timing)
    wire [31:0] sec_bytes = big ? 32'd512 : left;

    always @(posedge clk) begin
        irq <= 1'b0;
        op_done <= 1'b0;
        sd_start <= 1'b0;
        ra_we <= 1'b0;
        if (wake && wake_val == 2'd2) ca_mode <= HELD;
        if (wake && wake_val == 2'd0 && ca_mode == HELD) ca_mode <= NEED_INIT;
        if (wake && wake_val == 2'd1 && ca_mode != HELD) pending <= 1'b1;
        mode <= ca_mode == BUSY || st != S_IDLE ? BUSY : ca_mode;

        if (stop || wake && wake_val == 2'd2) begin
            st <= S_IDLE; bm_req <= 1'b0; bm_hold <= 1'b0; pending <= 1'b0; ch2 <= 1'b0;
            if (stop) ca_mode <= NEED_INIT;
        end else case (st)
            S_IDLE: begin
                bm_hold <= 1'b0;
                if (pending && !(wake && wake_val == 2'd1) && !bm_cycling && !(ca_mode == IDLE && hold)) begin
                    pending <= 1'b0;
                    if (ca_mode == NEED_INIT) bus(WUB, 1'b0, 1'b0, 16'd0, S_INIT0);   // the bus-width byte
                    else if (ca_mode == IDLE) begin ca_mode <= BUSY; st <= S_START; end
                end
            end
            S_BUS: if (bm_ack) begin bm_req <= 1'b0; tmp <= bm_rdata; st <= ret; end

            // the first channel attention after a reset: as the 8089 initializes
            S_INIT0: pointer(WUB + 20'd2, S_INIT1);
            S_INIT1: begin ccb <= ptr; bus(ptr, 1'b0, 1'b1, 16'd0, S_INIT2); end
            S_INIT2: begin ca_mode <= IDLE; bus(ccb + 20'd1, 1'b1, 1'b0, 16'h0000, S_IDLE); end

            // an operation: the blocks
            S_START: pointer(WUB + 20'd2, S_ST1);                          // the WUB again, as the firmware does
            S_ST1: begin ccb <= ptr; bus(ptr, 1'b0, 1'b0, 16'd0, S_ST2); end   // CCB command
            S_ST2: bus(ccb + 20'd1, 1'b1, 1'b0, 16'h00FF, S_ST3);           // busy
            S_ST3: if (ch2) begin ch2 <= 1'b0; bus(ccb + 20'd9, 1'b1, 1'b0, 16'h0000, S_ST4); end
                   else st <= S_ST4;
            S_ST4: pointer(ccb + 20'd2, S_ST5);
            S_ST5: begin cib <= ptr - 20'd4; pointer(ptr + 20'd4, S_ST6); end  // CIB + 8: the IOPB pointer
            S_ST6: begin iopb <= ptr; bus(ptr + 20'h08, 1'b0, 1'b1, 16'd0, S_IO0); end
            S_IO0: begin dev <= tmp; bus(iopb + 20'h0A, 1'b0, 1'b1, 16'd0, S_IO1); end
            S_IO1: begin unit <= tmp[7:0]; func <= tmp[15:8]; bus(iopb + 20'h0C, 1'b0, 1'b1, 16'd0, S_IO2); end
            S_IO2: begin mods <= tmp; bus(iopb + 20'h0E, 1'b0, 1'b1, 16'd0, S_IO3); end
            S_IO3: begin cyl <= tmp; bus(iopb + 20'h10, 1'b0, 1'b1, 16'd0, S_IO4); end
            S_IO4: begin head <= tmp[7:0]; sector <= tmp[15:8]; pointer(iopb + 20'h12, S_IO5); end
            S_IO5: begin buf0 <= ptr; bus(iopb + 20'h16, 1'b0, 1'b1, 16'd0, S_IO6); end
            S_IO6: begin count[15:0] <= tmp; bus(iopb + 20'h18, 1'b0, 1'b1, 16'd0, S_IO7); end
            S_IO7: begin count[31:16] <= tmp; st <= S_IO8; end
            S_IO8: begin
                actual <= 32'd0; status <= ST_DONE | {2'b00, unit[1:0], 4'h0}; left <= count;
                st <= S_DISPATCH;
            end
            S_DISPATCH:
                if ((unit & 8'hEC) != 8'h00) fail(ST_HARD, HE_UNIT);
                else if (dev != 16'd0) fail(ST_HARD, HE_INVALID);                    // no iSBX 218 floppy
                else case (func)
                    F_INIT: st <= S_TBL0;
                    F_DIAG: st <= S_DONE0;
                    F_STATUS: st <= S_TS0;
                    F_BUFIO:
                        if (cyl[15:14] != 2'b01) fail(ST_HARD, HE_ADDRESS);
                        else begin actual <= count; dma(head == 8'h00, 1'b1, {1'b1, cyl[10:0]}, count[15:0], S_DONE0); end
                    F_FORMAT:
                        if (!u_present || !sd_ready) fail(ST_HARD, HE_NOT_READY);
                        else if (track_out) fail(ST_HARD, HE_ADDRESS);
                        else bus(ptr, 1'b0, 1'b1, 16'd0, S_FMT1);                    // the type, pattern byte 1
                    F_READ, F_WRITE:
                        if (!u_present || !sd_ready) fail(ST_HARD, HE_NOT_READY);
                        else if (chs_out) fail(ST_HARD, HE_ADDRESS);
                        else st <= S_LBA0;
                    default: fail(ST_HARD, HE_INVALID);
                endcase

            // segment:offset at ptr_addr
            S_PTR0: bus(ptr_addr, 1'b0, 1'b1, 16'd0, S_PTR1);
            S_PTR1: begin ptr_off <= tmp; bus(ptr_addr + 20'd2, 1'b0, 1'b1, 16'd0, S_PTR2); end
            S_PTR2: begin ptr <= {tmp, 4'h0} + {4'h0, ptr_off}; st <= ptr_ret; end

            // Initialize: the drive table's 8 bytes are read as the firmware does (023Ch); only its cylinder count is
            // used. As the firmware (0297h): a table with cylinders looks for the drive, and a unit with none (1-3, or
            // 0 with no microSD) is not ready, C1h and hard error E (the power-up test's first round, which then
            // prints NOT INSTALLED); a table of zeros passes any unit without looking (the power-up test's second
            // round, and units 1-3 from the boot ROM and iNDX). The actual count is set either way.
            S_TBL0: bus(ptr, 1'b0, 1'b1, 16'd0, S_TBL1);
            S_TBL1: begin                                                   // cylinders
                tbl_cyls <= tmp != 16'd0; t_cyls <= tmp; bus(ptr + 20'd2, 1'b0, 1'b1, 16'd0, S_TBL2);
            end
            S_TBL2: begin t_heads <= tmp[7:0] + tmp[15:8]; bus(ptr + 20'd4, 1'b0, 1'b1, 16'd0, S_TBL3); end  // fixed, removable
            S_TBL3: begin t_secs <= tmp[7:0]; bus(ptr + 20'd6, 1'b0, 1'b1, 16'd0, S_TBL4); end              // sectors
            S_TBL4: begin
                actual <= unit[1:0] == 2'd0 ? 32'hCFCE_7B45 : 32'd8;
                if (tbl_cyls && t_heads != 8'd0 && t_secs != 8'd0) begin
                    g_cyls[16 * unit[1:0] +: 16] <= t_cyls;
                    g_heads[8 * unit[1:0] +: 8] <= t_heads;
                    g_secs[8 * unit[1:0] +: 8] <= t_secs;
                end
                if (tbl_cyls && (!u_present || !sd_ready)) fail(ST_HARD, HE_NOT_READY);
                else st <= S_DONE0;
            end

            // Format Track (the firmware's 03FDh): the buffer's 6 bytes are the track type, a 4-byte user pattern
            // and the interleave. The firmware fills its sector buffer with the pattern repeated (0474h) and writes
            // every sector of the track. An image has only the data fields, so each sector of the track gets the
            // pattern, through Write's path; the type and interleave don't matter (no alternate tracks here). iNDX's
            // FORMAT then reads each track back and checks the pattern.
            S_FMT1: begin pattern[7:0] <= tmp[15:8]; bus(ptr + 20'd2, 1'b0, 1'b1, 16'd0, S_FMT2); end
            S_FMT2: begin pattern[23:8] <= tmp; bus(ptr + 20'd4, 1'b0, 1'b0, 16'd0, S_FMT3); end
            S_FMT3: begin
                pattern[31:24] <= tmp[7:0]; ra <= 12'd0; bm_hold <= 1'b0;
                left <= {15'd0, u_secs, 9'd0};                                // the track's sectors, as bytes
                st <= S_FMT4;
            end
            S_FMT4: begin ra_wd <= pattern[8 * ra[1:0] +: 8]; ra_we <= 1'b1; st <= S_FMT5; end
            S_FMT5: begin ra <= ra + 12'd1; st <= ra[8:0] == 9'd511 ? S_LBA0 : S_FMT4; end

            // the block of the first sector (u_heads and u_secs are the unit's: dispatch is after S_IO1's unit)
            S_LBA0: begin
                m_a <= {16'd0, cyl}; m_b <= u_heads; m_acc <= {24'd0, head}; m_n <= 3'd0; m_second <= 1'b0;
                st <= S_LBA1;
            end
            S_LBA1: begin
                if (m_b[0]) m_acc <= m_acc + m_a;
                m_a <= {m_a[30:0], 1'b0}; m_b <= {1'b0, m_b[7:1]}; m_n <= m_n + 3'd1;
                if (m_n == 3'd7) st <= m_second ? S_LBA3 : S_LBA2;
            end
            S_LBA2: begin
                m_a <= m_acc; m_b <= u_secs; m_n <= 3'd0; m_second <= 1'b1;
                m_acc <= func == F_FORMAT ? 32'd0 : {24'd0, sector};               // Format: the track's first
                st <= S_LBA1;
            end
            S_LBA3: begin lba <= m_acc; st <= S_XFER; end

            // Read and Write, a sector at a time
            S_XFER: if (left == 32'd0) begin
                        if (func == F_FORMAT) actual <= 32'd0;                          // as the MAME model
                        st <= S_DONE0;
                    end else if (lba >= u_blocks) fail(ST_HARD, HE_ADDRESS);           // past the image
                    else if (func == F_READ || func == F_FORMAT) st <= S_XSD;         // Format: the buffer's filled
                    else dma(1'b0, 1'b0, 12'd0, sec_bytes[15:0], S_XFILL);
            S_XFILL: if (ra[9] || sec_bytes == 32'd512) st <= S_XSD;           // a short sector: zeros after
                     else begin ra_wd <= 8'h00; ra_we <= 1'b1; st <= S_XF1; end
            S_XF1: begin ra <= ra + 12'd1; st <= S_XFILL; end
            S_XSD: if (!sd_busy) begin
                sd_start <= 1'b1; sd_wr <= func != F_READ; sd_lba <= u_base + lba; bm_hold <= 1'b0;
                st <= S_XSDW;
            end
            S_XSDW: if (sd_done) begin
                if (sd_err) fail(ST_HARD, HE_MEDIA);
                else if (func == F_READ) dma(1'b1, 1'b0, 12'd0, sec_bytes[15:0], S_XNEXT);
                else st <= S_XNEXT;
            end
            S_XNEXT: begin
                actual <= actual + sec_bytes; left <= left - sec_bytes; lba <= lba + 32'd1;
                st <= S_XFER;
            end

            // Transfer Status: 12 bytes about the last error, as the manual's Table 3-1: hard error word, soft error
            // byte, the desired cylinder, head and sector, the actual ones (the same: no seek here), retries
            S_TS0: begin tmp <= 16'd0; st <= S_TS1; end
            S_TS1: begin                                                    // into the board RAM's top, then out
                ra_we <= 1'b1;
                case (tmp[3:0])
                    4'd0: ra_wd <= hard[7:0];   4'd1: ra_wd <= hard[15:8];  4'd2: ra_wd <= 8'h00;
                    4'd3: ra_wd <= e_cyl[7:0];  4'd4: ra_wd <= e_cyl[15:8]; 4'd5: ra_wd <= e_head;
                    4'd6: ra_wd <= e_sector;    4'd7: ra_wd <= e_cyl[7:0];  4'd8: ra_wd <= e_cyl[15:8];
                    4'd9: ra_wd <= e_head;      4'd10: ra_wd <= e_sector;   default: ra_wd <= 8'h00;
                endcase
                ra <= 12'hFF0 + {8'd0, tmp[3:0]};
                tmp <= tmp + 16'd1;
                if (tmp[3:0] == 4'd11) begin actual <= 32'd12; st <= S_BIO; end
            end
            S_BIO: dma(1'b1, 1'b1, 12'hFF0, 16'd12, S_DONE0);

            // completion: actual count, then the status when the host has taken the last
            S_DONE0: bus(iopb + 20'h04, 1'b1, 1'b1, actual[15:0], S_DONE1);
            S_DONE1: bus(iopb + 20'h06, 1'b1, 1'b1, actual[31:16], S_SEM);
            S_SEM: bus(cib + 20'd3, 1'b0, 1'b0, 16'd0, S_SEMW);
            S_SEMW: if (tmp[7:0] == 8'h00) bus(cib + 20'd1, 1'b1, 1'b0, {8'h00, status}, S_DONE2);
                    else begin
                        bm_hold <= 1'b0;
                        if (wait_n == RETRY_US * 100) begin wait_n <= 24'd0; st <= S_SEM; end
                        else wait_n <= wait_n + 24'd1;
                    end
            S_DONE2: bus(cib + 20'd3, 1'b1, 1'b0, 16'h00FF, S_DONE3);
            S_DONE3: bus(ccb + 20'd1, 1'b1, 1'b0, 16'h0000, S_DONE4);
            S_DONE4: bus(ccb + 20'd9, 1'b1, 1'b0, 16'h00FF, S_DONE5);
            S_DONE5: begin
                ch2 <= 1'b1; ca_mode <= IDLE; op_done <= 1'b1; bm_hold <= 1'b0;
                if (!status[7]) hard <= 16'd0;                              // kept for Transfer Status
                if (!mods[0]) irq <= 1'b1;
                st <= S_IDLE;
            end

            // DMA between the buffer (ra) and the host (ptr): words where the host address is even
            S_DMA: if (remain == 16'd0) begin bm_hold <= 1'b0; st <= dma_ret; end
                   else if (to_host) st <= S_DRD0;
                   else bus(ptr, 1'b0, two, 16'd0, S_DWR0);
            S_DRD0: st <= S_DRD1;                                           // the RAM reads ra
            S_DRD1: begin lo <= ra_q; if (two) begin ra <= ra_next; st <= S_DRD2; end else st <= S_DRD4; end
            S_DRD2: st <= S_DRD3;                                           // and the next byte
            S_DRD3: begin hi <= ra_q; st <= S_DRD4; end
            S_DRD4: bus(ptr, 1'b1, two, {hi, lo}, S_DSTEP);                 // from registers: the RAM's out is slow
            S_DWR0: begin ra_wd <= tmp[7:0]; ra_we <= 1'b1; lo <= tmp[15:8];
                    if (two) st <= S_DWR1; else st <= S_DSTEP; end
            S_DWR1: begin ra <= ra_next; ra_wd <= lo; ra_we <= 1'b1; st <= S_DSTEP; end
            S_DSTEP: begin
                ra <= ra_next;
                ptr <= ptr + (two ? 20'd2 : 20'd1);
                remain <= remain - (two ? 16'd2 : 16'd1);
                st <= S_DSET;
            end
            S_DSET: st <= S_DMA;
            default: st <= S_IDLE;
        endcase
    end

    // the operation, for the log: unit, function, modifier, cylinder, head, sector, buffer, count, status, actual
    assign op_rec = {unit[3:0], func, mods, cyl, head, sector, buf0, count[15:0], status, actual[23:0]};
endmodule
