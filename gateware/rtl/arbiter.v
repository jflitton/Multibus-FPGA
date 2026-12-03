// The bus arbiter for a master, as an 8289 does it (B10-B14; docs/gateware.md, Arbitration sampler). A first
// version, for the 215 stub; the 215 role uses it too.
//
// On BCLK/'s falling edge: BPRN/, BUSY/ and CBRQ/ are registered in their I/O cells through the zero-hold input
// delay, and BREQ/, BPRO/ (through REQ and the gate), BUSY/ and CBRQ/ move from output registers in their I/O cells,
// so each is the I/O cell's clock-to-out after the edge (B11; signals.md, Timing paths). The state is kept again in
// the fabric, since an I/O cell's register feeds only its pin.
//
//   want seen (two edges to cross over): BREQ/ low, BPRO/ high
//   then BPRN/ low and BUSY/ high at an edge: BUSY/ low, the bus is ours; until then CBRQ/ low while BUSY/ is low
//   (W23, CBRQ_OUT)
//   want gone: the bus is kept until another master asks for it: BPRN/ high (a higher priority), or CBRQ/ low
//   (any request, W18, ANY_REQ); then BUSY/, BREQ/ and BPRO/ let go together (R2.7)
// `have` rises only while `want` is seen and the bus is ours, so a role that raises `want` again and waits for
// `have` never acts on a bus it is just giving up. Everything starts released.

module arbiter #(
    parameter integer ANY_REQ  = 1,  // W18: 1 = give the bus up on any request (CBRQ/), 0 = only to a higher priority
    parameter integer CBRQ_OUT = 1   // W23: 1 = assert CBRQ/ while waiting for a busy bus
) (
    input  wire clk,     // the system clock, for want and have
    input  wire want,    // drop it only after letting go of every bus line
    output wire have,    // the bus is ours, for this want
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
    // can't go in an I/O cell: own inverted, and req from the want seen an edge earlier.
    reg own_n = 1'b1;                       // BUSY/ isn't ours
    reg mine = 1'b0;                        // own, for this want
    reg [2:0] want_s = 3'b000;
    wire want_b = want_s[1];
    wire own = !own_n;
    wire req = want_s[2] || own;            // BREQ/ low, BPRO/ high, since the last edge
    wire prio = !bprn_s, free = busy_s, asked = !cbrq_s;
    wire n_own = own ? want_b || prio && !(ANY_REQ && asked) : want_b && req && prio && free;
    wire n_req = want_b || n_own;
    always @(negedge BCLK_IN) begin
        bprn_s <= bprn_d;
        busy_s <= busy_d;
        cbrq_s <= cbrq_d;
        want_s <= {want_s[1:0], want};
        own_n <= !n_own;
        mine <= n_own && want_b;
        BREQ_N <= !n_req;
        REQ <= n_req;
        BUSY_EN <= n_own;
        CBRQ_EN <= CBRQ_OUT && want_b && !n_own && !free;
    end

    reg [1:0] have_s = 2'b00;
    always @(posedge clk) have_s <= {have_s[0], mine};
    assign have = have_s[1];
endmodule
