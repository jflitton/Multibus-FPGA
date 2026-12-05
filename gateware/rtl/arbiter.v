// SPDX-FileCopyrightText: 2026 Jeff Flitton
// SPDX-License-Identifier: CERN-OHL-S-2.0

// The bus arbiter for a master, as an 8289 does it (B10-B14; docs/gateware.md, Arbitration sampler). A first
// version, for the 215 stub; the 215 role uses it too.
//
// On BCLK/'s falling edge: BPRN/, BUSY/ and CBRQ/ are registered in their I/O cells through the zero-hold input
// delay, and BREQ/, BPRO/ (through REQ the gate) and CBRQ/ move from output registers in their I/O cells, so each is
// the I/O cell's clock-to-out after the edge (B11; carrier.md, Timing paths). The bus is taken on what that same edge
// sampled, as an 8289 takes it: BUSY/ moves from an output register on BCLK/'s rising edge, half a period later
// (52 ns on the NRM, so BUSY/ is down about 70 ns after the edge, B11's limit, and before the next edge's 25 ns
// setup). Deciding an edge later would let a higher-priority master that asked at the edge between take the bus as
// well: it sees BUSY/ still high (2026-12-03, the CSU bench). The state is kept again in the fabric, since an I/O
// cell's register feeds only its pin.
//
//   want seen (two edges to cross over): BREQ/ low, BPRO/ high
//   then, BREQ/ low since the edge before, BPRN/ low and BUSY/ high at an edge: BUSY/ low, the bus is ours; until
//   then CBRQ/ low while BUSY/ is low (W23, CBRQ_OUT)
//   want gone: the bus is kept until another master asks for it: BPRN/ high (a higher priority), or CBRQ/ low
//   (any master, whatever W18 says: an 8289 gives an idle bus to CBRQ/ unless CRQLCK is low, and the 215 ties
//   CRQLCK high; AP-51 A-115); then BUSY/ lets go, and BREQ/ and BPRO/ at the next edge
// `have` rises only while `want` is seen and the bus is ours, so a role that raises `want` again and waits for
// `have` never acts on a bus it is just giving up. `asked` tells a role holding the bus between cycles to let go
// (B13): another master's CBRQ/ at an edge (W18, ANY_REQ; the card's own CBRQ/ left out), or BPRN/ high. A master
// role's bus_in.v doesn't see these pins (ARB_DDR 0), so this is the only place it can learn of them. Everything
// starts released.

module arbiter #(
    parameter integer ANY_REQ  = 1,  // W18, an 8289's ANYRQST: 1 = CBRQ/ ends a run too, 0 = only a higher priority
    parameter integer CBRQ_OUT = 1   // W23: 1 = assert CBRQ/ while waiting for a busy bus
) (
    input  wire clk,     // the system clock, for want and have
    input  wire want,    // drop it only after letting go of every bus line
    output wire have,    // the bus is ours, for this want
    output wire asked,   // another master wants the bus (system clock)
    // pins: bus levels through RX (BCLK_IN falls with BCLK/); enables to G and Q
    input  wire BCLK_IN, BPRN_IN, BUSY_IN, CBRQ_IN,
    (* syn_useioff *) output reg BREQ_N = 1'b1,
    (* syn_useioff *) output reg REQ = 1'b0,
    (* syn_useioff *) output reg BUSY_EN = 1'b0,
    (* syn_useioff *) output reg CBRQ_EN = 1'b0
);
    wire bprn_d, busy_d, cbrq_d;
    DELAYG #(.DEL_MODE("SCLK_ZEROHOLD")) bprn_dl (.A(BPRN_IN), .Z(bprn_d));
    DELAYG #(.DEL_MODE("SCLK_ZEROHOLD")) busy_dl (.A(BUSY_IN), .Z(busy_d));
    DELAYG #(.DEL_MODE("SCLK_ZEROHOLD")) cbrq_dl (.A(CBRQ_IN), .Z(cbrq_d));
    (* syn_useioff *) reg bprn_s = 1'b1;
    (* syn_useioff *) reg busy_s = 1'b1;
    (* syn_useioff *) reg cbrq_s = 1'b1;

    // The fabric's copies differ from the I/O registers' inputs, or synthesis merges them into one register that
    // can't go in an I/O cell: own inverted, and no copy of BREQ/ (it's from want_s).
    reg own_n = 1'b1;                       // BUSY/ is ours: set on the rising edge, with BUSY_EN
    reg mine = 1'b0;                        // own, for this want
    reg [3:0] want_s = 4'b0000;
    wire want_b = want_s[1];
    wire req = want_s[3];                   // BREQ/ low since the edge before this one: the chain has seen it
    wire own = !own_n;
    wire prio = !bprn_s, free = busy_s, cbrq = !cbrq_s;
    wire n_own = own ? want_b || prio && !cbrq : want_b && req && prio && free;
    wire n_req = want_b || own;
    wire n_cbrq = CBRQ_OUT && want_b && !own && !free;
    reg  cbrq_on_n = 1'b1;                  // CBRQ_EN's copy, inverted (a different D, so it isn't merged into it)
    reg  cbrq_was_n = 1'b1;                 // ... as it was before the last edge: in what that edge sampled
    reg  others = 1'b0;                     // another master asked, at the last edge
    always @(negedge BCLK_IN) begin
        bprn_s <= bprn_d;
        busy_s <= busy_d;
        cbrq_s <= cbrq_d;
        want_s <= {want_s[2:0], want};
        BREQ_N <= !n_req;
        REQ <= n_req;
        CBRQ_EN <= n_cbrq;
        cbrq_on_n <= !n_cbrq;
        cbrq_was_n <= cbrq_on_n;
    end
    // on what the falling edge sampled
    always @(posedge BCLK_IN) begin
        own_n <= !n_own;
        mine <= n_own && want_b;
        BUSY_EN <= n_own;
        others <= !prio || ANY_REQ && cbrq && cbrq_was_n;
    end

    reg [1:0] have_s = 2'b00, asked_s = 2'b00;
    always @(posedge clk) begin
        have_s <= {have_s[0], mine};
        asked_s <= {asked_s[0], others};
    end
    assign have = have_s[1];
    assign asked = asked_s[1];
endmodule
