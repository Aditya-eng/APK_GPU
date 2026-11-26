// Iterative RV32M unit: 32-cycle shift-add multiply, 32-cycle restoring divide.
// Signed cases work on magnitudes and fix the sign at the end. Division by
// zero and signed overflow follow the RISC-V spec (x/0 = -1, x%0 = x,
// INT_MIN/-1 = INT_MIN, INT_MIN%-1 = 0).
`default_nettype none
module tsr_rv32_muldiv (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    input  wire [2:0]  funct3,
    input  wire [31:0] a,
    input  wire [31:0] b,
    output reg         busy,
    output reg         done,
    output reg  [31:0] result
);
    wire is_div  = funct3[2];
    wire a_sgn   = (funct3 == 3'b001) || (funct3 == 3'b010) || (funct3 == 3'b100) || (funct3 == 3'b110);
    wire b_sgn   = (funct3 == 3'b001) || (funct3 == 3'b100) || (funct3 == 3'b110);
    wire a_neg   = a_sgn & a[31];
    wire b_neg   = b_sgn & b[31];
    wire [31:0] am = a_neg ? -a : a;
    wire [31:0] bm = b_neg ? -b : b;

    reg [63:0] p;        // multiply: {acc_hi, multiplier}; divide: {rem, quotient}
    reg [31:0] m;        // multiplicand / divisor magnitude
    reg [5:0]  cnt;
    reg [2:0]  f3;
    reg        neg_res, neg_rem, div0;
    reg [31:0] a_orig;

    wire [32:0] mul_sum = {1'b0, p[63:32]} + (p[0] ? {1'b0, m} : 33'd0);
    wire [32:0] trial   = {p[63:32], p[31]};
    wire        ge      = trial >= {1'b0, m};
    wire [32:0] tdiff   = trial - {1'b0, m};
    wire [63:0] pneg    = -p;
    wire [31:0] quo_s   = neg_res ? -p[31:0] : p[31:0];
    wire [31:0] rem_s   = neg_rem ? -p[63:32] : p[63:32];

    always @(posedge clk) begin
        done <= 1'b0;
        if (rst) begin
            busy <= 1'b0;
        end else if (start) begin
            busy <= 1'b1;
            cnt <= 6'd32;
            f3 <= funct3;
            a_orig <= a;
            div0 <= (b == 32'd0);
            neg_res <= a_neg ^ b_neg;
            neg_rem <= a_neg;
            if (is_div) begin p <= {32'd0, am}; m <= bm; end
            else        begin p <= {32'd0, bm}; m <= am; end
        end else if (busy) begin
            if (cnt != 6'd0) begin
                cnt <= cnt - 6'd1;
                if (f3[2]) p <= {(ge ? tdiff[31:0] : trial[31:0]), p[30:0], ge};
                else       p <= {mul_sum, p[31:1]};
            end else begin
                busy <= 1'b0;
                done <= 1'b1;
                case (f3)
                    3'b000: result <= p[31:0];                              // MUL
                    3'b001, 3'b010: result <= neg_res ? pneg[63:32] : p[63:32];  // MULH, MULHSU
                    3'b011: result <= p[63:32];                             // MULHU
                    3'b100, 3'b101: result <= div0 ? 32'hFFFFFFFF : (f3[0] ? p[31:0] : quo_s);  // DIV(U)
                    default: result <= div0 ? a_orig : (f3[0] ? p[63:32] : rem_s);             // REM(U)
                endcase
            end
        end
    end
endmodule
`default_nettype wire
