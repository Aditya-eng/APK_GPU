// DVI 1.0 TMDS encoder (8b/10b transition-minimised, DC balanced).
// Latency: 3 clocks (input register -> q_m register -> output symbol register).
// sym[0] is the first bit on the wire.
`default_nettype none
module tsr_tmds_enc (
    input  wire       clk,
    input  wire       rst,
    input  wire [7:0] d,
    input  wire       c0,
    input  wire       c1,
    input  wire       de,
    output reg  [9:0] sym
);
    // ---------------------------------------------------------- stage A
    reg [7:0] d_a;
    reg       c0_a, c1_a, de_a;
    always @(posedge clk) begin
        d_a  <= d;
        c0_a <= c0;
        c1_a <= c1;
        de_a <= rst ? 1'b0 : de;
    end

    function [3:0] ones8(input [7:0] x);
        ones8 = x[0] + x[1] + x[2] + x[3] + x[4] + x[5] + x[6] + x[7];
    endfunction

    wire [3:0] n1d = ones8(d_a);
    wire use_xnor = (n1d > 4'd4) || (n1d == 4'd4 && d_a[0] == 1'b0);
    wire [8:0] q_m;
    assign q_m[0] = d_a[0];
    genvar i;
    generate
        for (i = 1; i < 8; i = i + 1) begin : g_qm
            assign q_m[i] = use_xnor ? ~(q_m[i-1] ^ d_a[i]) : (q_m[i-1] ^ d_a[i]);
        end
    endgenerate
    assign q_m[8] = ~use_xnor;

    // ---------------------------------------------------------- stage B
    reg [8:0] q_b;
    reg       c0_b, c1_b, de_b;
    always @(posedge clk) begin
        q_b  <= q_m;
        c0_b <= c0_a;
        c1_b <= c1_a;
        de_b <= rst ? 1'b0 : de_a;
    end

    wire [3:0] n1q = ones8(q_b[7:0]);
    // bal = N1(q_m[7:0]) - N0(q_m[7:0]) = 2*N1 - 8, range -8..+8
    wire signed [5:0] bal = $signed({1'b0, n1q, 1'b0}) - 6'sd8;
    // Running disparity of the data bits sent so far (DVI spec "Cnt").
    reg  signed [5:0] cnt;

    always @(posedge clk) begin
        if (rst) begin
            sym <= 10'b1101010100;
            cnt <= 6'sd0;
        end else if (!de_b) begin
            cnt <= 6'sd0;
            case ({c1_b, c0_b})
                2'b00: sym <= 10'b1101010100;
                2'b01: sym <= 10'b0010101011;
                2'b10: sym <= 10'b0101010100;
                default: sym <= 10'b1010101011;
            endcase
        end else if (cnt == 6'sd0 || n1q == 4'd4) begin
            sym <= {~q_b[8], q_b[8], q_b[8] ? q_b[7:0] : ~q_b[7:0]};
            cnt <= q_b[8] ? cnt + bal : cnt - bal;
        end else if ((cnt > 6'sd0 && n1q > 4'd4) || (cnt < 6'sd0 && n1q < 4'd4)) begin
            sym <= {1'b1, q_b[8], ~q_b[7:0]};
            cnt <= cnt + (q_b[8] ? 6'sd2 : 6'sd0) - bal;
        end else begin
            sym <= {1'b0, q_b[8], q_b[7:0]};
            cnt <= cnt - (q_b[8] ? 6'sd0 : 6'sd2) + bal;
        end
    end
endmodule
`default_nettype wire
