// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The module's SDRAM for the bench: IS42S16160B (COLS 512), or IS42S16320D (COLS 1024). ISSI's timing, the slower
// of the two data sheets: every command checked against the ones before it, every input's setup and hold checked
// at the clock edge that takes it, and read data driven only from tAC after one edge to tOH after the next, X
// between. Only what sdram.v uses is modelled: burst length 1, CAS latency 3, no auto-precharge, no power-down;
// anything else is an error.
//
// Storage: SLOTS rows per bank, row r in slot r % SLOTS. 29 gives rows 0 and every 2^k their own (memtest's
// address walk). Opening a row whose slot holds another row's data loses that data, and `evictions` counts it.
//
// DQM's setup and hold are checked at the edges that move data, the only ones where it does anything. On a WRITE it
// masks bytes (DQM[1] the high byte); on a READ it must be low (its output masking isn't modelled).
//
// `errors` counts broken rules, `violations` setup and hold misses; the bench wants both 0. Messages say which.

`timescale 1ns/1ps
`default_nettype none

module is42s16 #(
    parameter integer COLS    = 512,
    parameter real    T_INIT  = 200000.0,  // ns of NOPs after the clock starts
    parameter real    T_BOARD = 0.2,       // the DQ traces back to the FPGA
    parameter integer SLOTS   = 29
) (
    input  wire        CLK, CKE, CS_N, RAS_N, CAS_N, WE_N,
    input  wire [12:0] A,
    input  wire [1:0]  BA, DQM,
    inout  wire [15:0] DQ
);
    localparam real T_AC = 5.4, T_OH = 2.7, T_HZ = 5.4, T_S = 2.0, T_H = 1.0;
    localparam real T_RC = 67.5, T_RAS = 45.0, T_RAS_MAX = 100000.0, T_RP = 20.0, T_RCD = 20.0, T_RRD = 14.0;
    localparam real T_WR = 14.0, T_MRD = 15.0, T_REFI = 7812.5;
    localparam CB = (COLS == 1024) ? 10 : 9;
    localparam [3:0] C_NOP = 4'b0111, C_ACT = 4'b0011, C_RD = 4'b0101, C_WR = 4'b0100, C_PRE = 4'b0010,
                     C_REF = 4'b0001, C_MRS = 4'b0000;

    integer errors = 0, violations = 0, refreshes = 0, reads = 0, writes = 0, evictions = 0;
    real    max_ref_gap = 0.0;
    reg     started = 1'b0, init_pre = 1'b0, mode_set = 1'b0, ready = 1'b0;
    integer init_refs = 0;

    reg [15:0] mem [0:4*SLOTS*COLS-1];
    reg [12:0] tag [0:4*SLOTS-1];
    reg [4*SLOTS-1:0] tag_v = 0;

    reg [3:0]  active = 4'b0;
    reg [12:0] row [0:3];
    real t_act [0:3], t_pre [0:3], t_wr [0:3];
    real t_act_any = -1.0e9, t_ref = -1.0e9, t_mrs = -1.0e9, t_start = 0.0;
    reg  ras_late_said = 1'b0, ref_late_said = 1'b0;
    integer b, k;
    initial for (b = 0; b < 4; b = b + 1) begin t_act[b] = -1.0e9; t_pre[b] = -1.0e9; t_wr[b] = -1.0e9; end

    task error(input [8*72-1:0] what);
        begin
            errors = errors + 1;
            if (errors <= 10) $display("%t SDRAM: %0s", $realtime, what);
        end
    endtask
    task violation(input [8*24-1:0] what, input real by);
        begin
            violations = violations + 1;
            if (violations <= 10) $display("%t SDRAM: %0s missed by %.2f ns", $realtime, what, by);
        end
    endtask

    // Setup and hold. t_* is each input group's last change; chk_* whether the last edge took it.
    real t_cmd = -1.0e9, t_adr = -1.0e9, t_dq = -1.0e9, t_dqm = -1.0e9, t_cke = -1.0e9, t_edge = -1.0e9;
    reg  chk_adr = 1'b0, chk_dq = 1'b0, chk_dqm = 1'b0;
    always @(DQM) begin
        if (chk_dqm && $realtime - t_edge < T_H) violation("DQM hold", T_H - ($realtime - t_edge));
        t_dqm = $realtime;
    end
    always @(CS_N or RAS_N or CAS_N or WE_N) begin
        if (started && $realtime - t_edge < T_H) violation("command hold", T_H - ($realtime - t_edge));
        t_cmd = $realtime;
    end
    always @(CKE) begin
        if (started && $realtime - t_edge < T_H) violation("CKE hold", T_H - ($realtime - t_edge));
        t_cke = $realtime;
    end
    always @(A or BA) begin
        if (chk_adr && $realtime - t_edge < T_H) violation("address hold", T_H - ($realtime - t_edge));
        t_adr = $realtime;
    end
    always @(DQ) begin
        if (chk_dq && $realtime - t_edge < T_H) violation("write data hold", T_H - ($realtime - t_edge));
        t_dq = $realtime;
    end

    // Read data: q_v[j] is a word due j edges from now
    reg [15:0] q_word [0:3];
    reg [3:0]  q_v = 4'b0;
    reg [15:0] dq_o = 16'hzzzz;
    reg        drv = 1'b0;   // driving DQ (for the bench's contention check)
    assign DQ = dq_o;

    reg [3:0] c;
    integer   idx;
    real      now;
    always @(posedge CLK) begin
        now = $realtime;
        if (!started && CKE === 1'b1) begin
            started = 1'b1;
            t_start = now;
        end
        if (started) begin
            c = {CS_N, RAS_N, CAS_N, WE_N};
            if (^{c, CKE} === 1'bx) error("command or CKE not 0 or 1");
            if (CKE !== 1'b1) error("CKE low (power-down isn't used)");
            if (now - t_cmd < T_S) violation("command setup", T_S - (now - t_cmd));
            if (now - t_cke < T_S) violation("CKE setup", T_S - (now - t_cke));
            if (c[3]) c = C_NOP;
            chk_adr = c == C_ACT || c == C_RD || c == C_WR || c == C_PRE || c == C_MRS;
            chk_dq = c == C_WR;
            chk_dqm = c == C_WR || c == C_RD;
            if (chk_adr && now - t_adr < T_S) violation("address setup", T_S - (now - t_adr));
            if (chk_dqm && now - t_dqm < T_S) violation("DQM setup", T_S - (now - t_dqm));
            if (chk_dq && now - t_dq < T_S) violation("write data setup", T_S - (now - t_dq));
            t_edge = now;

            if (c != C_NOP && now - t_start < T_INIT) error("command in the first 200 us");
            if (c != C_NOP && c != C_PRE && now - t_mrs < T_MRD) error("command within tMRD of the mode register");
            for (b = 0; b < 4; b = b + 1)
                if (active[b] && now - t_act[b] > T_RAS_MAX && !ras_late_said) begin
                    error("row open longer than tRAS max");
                    ras_late_said = 1'b1;
                end
            if (ready && now - t_ref > T_REFI && !ref_late_said) begin
                error("no refresh for 7.8125 us");
                ref_late_said = 1'b1;
            end

            // Read data out
            q_v = q_v >> 1;
            for (k = 0; k < 3; k = k + 1) q_word[k] = q_word[k + 1];

            case (c)
                C_ACT: begin
                    b = BA;
                    if (!ready) error("ACTIVE before precharge, 8 refreshes and the mode register");
                    if (active[b]) error("ACTIVE to an open bank");
                    if (now - t_pre[b] < T_RP) error("ACTIVE within tRP of PRECHARGE");
                    if (now - t_act[b] < T_RC) error("ACTIVE within tRC of ACTIVE, same bank");
                    if (now - t_act_any < T_RRD) error("ACTIVE within tRRD of ACTIVE");
                    if (now - t_ref < T_RC) error("ACTIVE within tRC of REFRESH");
                    active[b] = 1'b1;
                    row[b] = A;
                    t_act[b] = now;
                    t_act_any = now;
                    idx = b * SLOTS + A % SLOTS;
                    if (tag_v[idx] && tag[idx] != A) begin
                        evictions = evictions + 1;
                        for (k = 0; k < COLS; k = k + 1) mem[idx * COLS + k] = 16'hxxxx;
                    end
                    tag[idx] = A;
                    tag_v[idx] = 1'b1;
                end
                C_RD, C_WR: begin
                    b = BA;
                    if (!active[b]) error("READ or WRITE to a closed bank");
                    else if (now - t_act[b] < T_RCD) error("READ or WRITE within tRCD of ACTIVE");
                    if (A[10]) error("auto-precharge (not modelled)");
                    if (c == C_RD && DQM !== 2'b00) error("DQM set on a READ (not modelled)");
                    if (c == C_WR && ^DQM === 1'bx) error("DQM not 0 or 1 on a WRITE");
                    if (((A & 13'h1BFF) >> CB) != 0) error("column address above the part's columns");
                    idx = (b * SLOTS + row[b] % SLOTS) * COLS + A[CB-1:0];
                    if (c == C_RD) begin
                        q_v[3] = 1'b1;   // CAS latency 3: due at the third edge from this one
                        q_word[3] = mem[idx];
                        reads = reads + 1;
                    end else begin
                        if (drv) error("WRITE while the SDRAM drives DQ");
                        if (!DQM[0] && ^DQ[7:0] === 1'bx || !DQM[1] && ^DQ[15:8] === 1'bx)
                            error("WRITE data not 0 or 1");
                        if (!DQM[0]) mem[idx][7:0] = DQ[7:0];
                        if (!DQM[1]) mem[idx][15:8] = DQ[15:8];
                        t_wr[b] = now;
                        writes = writes + 1;
                    end
                end
                C_PRE: begin
                    for (b = 0; b < 4; b = b + 1)
                        if (A[10] || BA == b) begin
                            if (active[b]) begin
                                if (now - t_act[b] < T_RAS) error("PRECHARGE within tRAS of ACTIVE");
                                if (now - t_wr[b] < T_WR) error("PRECHARGE within write recovery of WRITE");
                                active[b] = 1'b0;
                            end
                            t_pre[b] = now;
                        end
                    if (A[10]) init_pre = 1'b1;
                end
                C_REF: begin
                    if (active != 4'b0) error("REFRESH with a bank open");
                    for (b = 0; b < 4; b = b + 1) if (now - t_pre[b] < T_RP) error("REFRESH within tRP of PRECHARGE");
                    if (now - t_ref < T_RC) error("REFRESH within tRC of REFRESH");
                    if (!init_pre) error("REFRESH before the first PRECHARGE");
                    if (ready && now - t_ref > max_ref_gap) max_ref_gap = now - t_ref;
                    t_ref = now;
                    ref_late_said = 1'b0;
                    refreshes = refreshes + 1;
                    if (!ready) begin
                        init_refs = init_refs + 1;
                        if (init_refs >= 8 && mode_set) ready = 1'b1;
                    end
                end
                C_MRS: begin
                    if (active != 4'b0) error("MODE REGISTER SET with a bank open");
                    if (!init_pre) error("MODE REGISTER SET before the first PRECHARGE");
                    if (A[2:0] != 3'd0 || A[3] || A[6:4] != 3'd3 || A[8:7] != 2'd0 || A[12:10] != 3'd0 || BA != 2'd0)
                        error("mode other than burst length 1, CAS latency 3");
                    t_mrs = now;
                    mode_set = 1'b1;
                    if (init_refs >= 8) ready = 1'b1;
                end
                C_NOP: ;
                default: error("command not used by sdram.v");
            endcase

            // DQ: a word due at the next edge drives from tAC after this one; the one due now holds until tOH
            if (q_v[1]) begin
                if (q_v[0]) dq_o <= #(T_OH + T_BOARD) 16'hxxxx;
                else dq_o <= #(T_BOARD) 16'hxxxx;  // on from tLZ, 0
                drv <= #(T_BOARD) 1'b1;
                dq_o <= #(T_AC + T_BOARD) q_word[1];
            end else if (q_v[0]) begin
                dq_o <= #(T_OH + T_BOARD) 16'hxxxx;
                dq_o <= #(T_HZ + T_BOARD) 16'hzzzz;
                drv <= #(T_HZ + T_BOARD) 1'b0;
            end
        end
    end
endmodule

`default_nettype wire
