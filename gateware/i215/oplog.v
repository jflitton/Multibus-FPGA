// The 215 role's operation log on the iCELink's serial port (docs/gateware.md, 215 role): a line of hex fields for
// each operation, 1 Mbaud, no flow control. Up to 16 wait their turn; more are dropped (a line takes 0.45 ms).
//   u ff mmmm cccc hh ss bbbbb nnnn ss aaaaaa
//   unit, function, modifier, cylinder, head, sector, buffer (20-bit address), count (low 16 bits), status, actual
//   count (low 24 bits)

`default_nettype none

module oplog #(
    parameter integer DIV = 100      // clocks a bit: 1 Mbaud at 100 MHz
) (
    input  wire         clk,
    input  wire         stb,         // one clock
    input  wire [127:0] rec,
    output wire         tx
);
    reg  [127:0] fifo [0:15];
    reg  [3:0]   wp = 4'd0, rp = 4'd0;
    reg  [4:0]   cnt = 5'd0;
    reg  [127:0] q = 128'd0, sh = 128'd0;
    reg  [5:0]   i = 6'd0;
    reg          run = 1'b0, sp = 1'b0, go = 1'b0, take = 1'b0, fresh = 1'b0;
    reg  [7:0]   ch = 8'd0;
    wire         rdy;
    wire [3:0]   nib = sh[127:124];
    wire         space = i == 6'd0 || i == 6'd2 || i == 6'd6 || i == 6'd10 || i == 6'd12 || i == 6'd14 ||
                         i == 6'd19 || i == 6'd23 || i == 6'd25;

    always @(posedge clk) begin
        if (stb && cnt != 5'd16) begin fifo[wp] <= rec; wp <= wp + 4'd1; end
        q <= fifo[rp];
        fresh <= cnt != 5'd0;                   // q holds a record written into an empty FIFO
        take <= 1'b0;
        go <= 1'b0;
        cnt <= cnt + (stb && cnt != 5'd16 ? 5'd1 : 5'd0) - (take ? 5'd1 : 5'd0);
        if (!run) begin
            if (cnt != 5'd0 && fresh && !take) begin
                sh <= q; rp <= rp + 4'd1; take <= 1'b1; run <= 1'b1; i <= 6'd0; sp <= 1'b0;
            end
        end else if (rdy && !go) begin
            go <= 1'b1;
            if (sp) begin ch <= 8'h20; sp <= 1'b0; end
            else if (i < 6'd32) begin
                ch <= {4'd0, nib} + (nib < 4'd10 ? 8'h30 : 8'h37);          // 0-9, A-F
                sh <= {sh[123:0], 4'h0}; sp <= space; i <= i + 6'd1;
            end else if (i == 6'd32) begin ch <= 8'h0D; i <= 6'd33; end
            else if (i == 6'd33) begin ch <= 8'h0A; i <= 6'd34; end
            else begin go <= 1'b0; run <= 1'b0; end
        end
    end

    uart_tx #(.DIV(DIV)) u (.clk(clk), .go(go), .data(ch), .ready(rdy), .tx(tx));
endmodule

`default_nettype wire
