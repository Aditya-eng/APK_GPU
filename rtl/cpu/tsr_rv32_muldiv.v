// Iterative RV32M unit: 32-cycle shift-add multiply, 32-cycle restoring divide
// (36 clocks per operation). Signed cases work on magnitudes; one shared
// "~x + cin" negator produces both operand magnitudes and the sign-fixed
// result (for MULH: high word of -p = ~p_hi + (p_lo == 0)).
// Division by zero and overflow follow the RISC-V spec (x/0 = -1, x%0 = x,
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
    localparam P_NEGA = 3'd1, P_NEGB = 3'd2, P_RUN = 3'd3, P_FIX = 3'd4;
    reg [2:0]  ph;
    reg [2:0]  f3;
    reg [31:0] ra, rb;
    reg        a_neg, b_neg, div0;
    reg [63:0] p;        // multiply: {acc_hi, multiplier}; divide: {rem, quotient}
    reg [31:0] m;        // multiplicand / divisor magnitude
    reg [5:0]  cnt;
    wire       is_div = f3[2];

    // shared negator
    reg [31:0] nx;
    reg        ncin;
    always @(*) begin
        case (ph)
            P_NEGA: begin nx = ra; ncin = 1'b1; end
            P_NEGB: begin nx = rb; ncin = 1'b1; end
            default: begin
                if (!is_div)    begin nx = p[63:32]; ncin = (p[31:0] == 32'd0); end  // MULH(SU)
                else if (f3[1]) begin nx = p[63:32]; ncin = 1'b1; end               // REM
                else            begin nx = p[31:0];  ncin = 1'b1; end               // DIV
            end
        endcase
    end
    wire [31:0] neg = ~nx + {31'd0, ncin};

    // iteration datapath
    wire [32:0] mul_sum = {1'b0, p[63:32]} + (p[0] ? {1'b0, m} : 33'd0);
    wire [32:0] trial   = {p[63:32], p[31]};
    wire [33:0] tdiff   = {1'b0, trial} - {2'b00, m};
    wire        ge      = ~tdiff[33];

    wire a_sgn = (funct3 == 3'b001) || (funct3 == 3'b010) || (funct3 == 3'b100) || (funct3 == 3'b110);
    wire b_sgn = (funct3 == 3'b001) || (funct3 == 3'b100) || (funct3 == 3'b110);

    always @(posedge clk) begin
        done <= 1'b0;
        if (rst) begin
            busy <= 1'b0;
            ph <= 3'd0;
        end else if (start) begin
            busy <= 1'b1;
            f3 <= funct3;
            ra <= a;
            rb <= b;
            a_neg <= a_sgn & a[31];
            b_neg <= b_sgn & b[31];
            div0 <= (b == 32'd0);
            ph <= P_NEGA;
        end else begin
            case (ph)
                P_NEGA: begin
                    if (is_div) p <= {32'd0, a_neg ? neg : ra};
                    else        m <= a_neg ? neg : ra;
                    ph <= P_NEGB;
                end
                P_NEGB: begin
                    if (is_div) m <= b_neg ? neg : rb;
                    else        p <= {32'd0, b_neg ? neg : rb};
                    cnt <= 6'd32;
                    ph <= P_RUN;
                end
                P_RUN: begin
                    if (is_div) p <= {(ge ? tdiff[31:0] : trial[31:0]), p[30:0], ge};
                    else        p <= {mul_sum, p[31:1]};
                    cnt <= cnt - 6'd1;
                    if (cnt == 6'd1) ph <= P_FIX;
                end
                P_FIX: begin
                    case (f3)
                        3'b000: result <= p[31:0];                                     // MUL
                        3'b001, 3'b010: result <= (a_neg ^ b_neg) ? neg : p[63:32];    // MULH, MULHSU
                        3'b011: result <= p[63:32];                                    // MULHU
                        3'b100: result <= div0 ? 32'hFFFFFFFF : ((a_neg ^ b_neg) ? neg : p[31:0]);  // DIV
                        3'b101: result <= div0 ? 32'hFFFFFFFF : p[31:0];               // DIVU
                        3'b110: result <= div0 ? ra : (a_neg ? neg : p[63:32]);        // REM
                        default: result <= div0 ? ra : p[63:32];                       // REMU
                    endcase
                    done <= 1'b1;
                    busy <= 1'b0;
                    ph <= 3'd0;
                end
                default: ;
            endcase
        end
    end
endmodule
`default_nettype wire
