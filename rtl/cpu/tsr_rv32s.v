// tsr_rv32s — Tessera's bit-serial RV32I core (Tessera v2 host CPU).
//
// Same bus and trap behaviour as tsr_rv32 (HAS_M = 0), a fraction of the area:
// operands live in two 32-bit shift registers and a 1-bit ALU processes one
// bit per clock, LSB first. Immediates are never assembled into a 32-bit word:
// the immediate bit for the current position is picked straight out of the
// instruction register. The PC has its own +4 incrementer; every other sum
// (branch / jump targets, load / store addresses, link values) goes through
// the serial ALU. Shifts and the load / store byte alignment use the operand
// register as a 1-bit-per-clock shifter.
//
// Timing: ALU instructions ~37 clocks, taken branches and jumps ~70, loads and
// stores ~40-100. Plenty for a host that only feeds the GPU's command ring.
//
// Bus: mem_valid is held with a stable address until mem_ready (one cycle);
// mem_wstrb == 0 means read, and read data is valid with mem_ready.
`default_nettype none
module tsr_rv32s #(
    parameter [31:0] RESET_PC = 32'h0000_0000
) (
    input  wire        clk,
    input  wire        rst,
    output reg         mem_valid,
    output reg  [31:0] mem_addr,
    output reg  [31:0] mem_wdata,
    output reg  [3:0]  mem_wstrb,
    input  wire        mem_ready,
    input  wire [31:0] mem_rdata,
    output reg         trap
);
    localparam S_FETCH = 4'd0, S_DEC = 4'd1, S_RS2 = 4'd2, S_PASS = 4'd3, S_POST = 4'd4,
               S_WB = 4'd5, S_MEM = 4'd6, S_SHIFT = 4'd7, S_LOADA = 4'd8, S_TRAP = 4'd9,
               S_STD = 4'd10;
    localparam OP_LUI = 5'b01101, OP_AUIPC = 5'b00101, OP_JAL = 5'b11011, OP_JALR = 5'b11001,
               OP_BR = 5'b11000, OP_LD = 5'b00000, OP_ST = 5'b01000, OP_IMM = 5'b00100,
               OP_OP = 5'b01100, OP_FENCE = 5'b00011;

    reg [3:0]  st;
    reg [31:0] pc, ir, A, B;
    reg [4:0]  cnt;
    reg        phase;        // second serial pass of JAL / JALR / taken branches
    reg        carry, zero, lt, ltu;
    reg        sh_left, sh_arith, sh_more;  // shifter direction; a right shift follows (loads)
    reg        jump;         // next fetch from mem_addr (already holds the target)

    // ------------------------------------------------------------ register file
    reg  [31:0] rf [0:31];
    reg  [31:0] rf_rdata;
    reg  [4:0]  rf_raddr;
    reg         rf_we;
    integer i;
    initial for (i = 0; i < 32; i = i + 1) rf[i] = 32'd0;
    always @(posedge clk) begin
        if (rf_we && ir[11:7] != 5'd0) rf[ir[11:7]] <= A;
        rf_rdata <= rf[rf_raddr];
    end
    always @(*) rf_raddr = (st == S_FETCH) ? mem_rdata[19:15] : ir[24:20];

    // ------------------------------------------------------------ decode
    wire [4:0] opc = ir[6:2];
    wire [2:0] f3 = ir[14:12];
    wire       f7_5 = ir[30];
    wire       legal_hi = (ir[1:0] == 2'b11);
    wire       is_op = (opc == OP_OP), is_imm = (opc == OP_IMM);
    wire       is_alu = is_op || is_imm;
    wire       is_shift = is_alu && (f3 == 3'b001 || f3 == 3'b101);
    wire       op_legal = (ir[31:25] == 7'd0) || (ir[31:25] == 7'b0100000 && (f3 == 3'b000 || f3 == 3'b101));
    wire       imm_legal = (f3 != 3'b001 && f3 != 3'b101) || ir[31:25] == 7'd0 ||
                           (f3 == 3'b101 && ir[31:25] == 7'b0100000);
    reg        legal;
    always @(*) begin
        case (opc)
            OP_LUI, OP_AUIPC, OP_JAL, OP_FENCE: legal = 1'b1;
            OP_JALR: legal = (f3 == 3'b000);
            OP_BR:   legal = (f3 != 3'b010) && (f3 != 3'b011);
            OP_LD:   legal = (f3 != 3'b011) && (f3 != 3'b110) && (f3 != 3'b111);
            OP_ST:   legal = !f3[2] && (f3 != 3'b011);
            OP_IMM:  legal = imm_legal;
            OP_OP:   legal = op_legal;
            default: legal = 1'b0;
        endcase
        legal = legal && legal_hi;
    end

    // ------------------------------------------------------------ serial ALU
    // operand 2 of the current pass: rs2 (rotating in B), an immediate bit, or 4
    localparam F_I = 3'd0, F_S = 3'd1, F_B = 3'd2, F_U = 3'd3, F_J = 3'd4, F_RS2 = 3'd5, F_FOUR = 3'd6;
    reg [2:0] bsel;
    always @(*) begin
        case (opc)
            OP_OP:          bsel = F_RS2;
            OP_LUI, OP_AUIPC: bsel = F_U;
            OP_JAL:         bsel = phase ? F_FOUR : F_J;
            OP_JALR:        bsel = phase ? F_FOUR : F_I;
            OP_BR:          bsel = phase ? F_B : F_RS2;
            OP_ST:          bsel = F_S;
            default:        bsel = F_I;  // OP-IMM, loads
        endcase
    end
    reg ib;  // immediate bit number cnt of the selected format
    always @(*) begin
        case (bsel)
            F_I:    ib = (cnt < 5'd11) ? ir[5'd20 + cnt] : ir[31];
            F_S:    ib = (cnt < 5'd5) ? ir[5'd7 + cnt] : (cnt < 5'd11) ? ir[5'd20 + cnt] : ir[31];
            F_B:    ib = (cnt == 5'd0) ? 1'b0 : (cnt < 5'd5) ? ir[5'd7 + cnt] :
                         (cnt < 5'd11) ? ir[5'd20 + cnt] : (cnt == 5'd11) ? ir[7] : ir[31];
            F_U:    ib = (cnt < 5'd12) ? 1'b0 : ir[cnt];
            F_J:    ib = (cnt == 5'd0) ? 1'b0 : (cnt < 5'd11) ? ir[5'd20 + cnt] :
                         (cnt == 5'd11) ? ir[20] : (cnt < 5'd20) ? ir[cnt] : ir[31];
            F_FOUR: ib = (cnt == 5'd2);
            default: ib = B[0];
        endcase
    end
    wire       first = !phase;
    wire [2:0] fn = (is_alu && first) ? f3 : 3'b000;  // later passes and addresses: ADD
    wire       sub = (is_alu && first && ((is_op && f3 == 3'b000 && f7_5) || f3 == 3'b010 || f3 == 3'b011)) ||
                     (opc == OP_BR && first);
    wire       a0 = A[0], b0 = ib;
    wire       bb = b0 ^ sub;
    wire       s_bit = a0 ^ bb ^ carry;
    wire       c_out = (a0 & bb) | (a0 & carry) | (bb & carry);
    reg        res;
    always @(*) begin
        case (fn)
            3'b100: res = a0 ^ b0;
            3'b110: res = a0 | b0;
            3'b111: res = a0 & b0;
            default: res = s_bit;  // ADD / SUB / SLT(U) compare
        endcase
    end

    // ------------------------------------------------------------ branch decision
    reg br_take;
    always @(*) begin
        case (f3)
            3'b000: br_take = zero;
            3'b001: br_take = ~zero;
            3'b100: br_take = lt;
            3'b101: br_take = ~lt;
            3'b110: br_take = ltu;
            default: br_take = ~ltu;
        endcase
    end

    wire [31:0] pc4 = pc + 32'd4;
    wire [1:0]  off = mem_addr[1:0];

    always @(posedge clk) begin
        rf_we <= 1'b0;
        if (rst) begin
            pc <= RESET_PC;
            mem_valid <= 1'b1;
            mem_addr <= RESET_PC;
            mem_wstrb <= 4'd0;
            mem_wdata <= 32'd0;
            trap <= 1'b0;
            st <= S_FETCH;
        end else begin
            case (st)
                S_FETCH: if (mem_ready) begin
                    ir <= mem_rdata;
                    pc <= mem_addr;
                    mem_valid <= 1'b0;
                    st <= S_DEC;
                end
                S_DEC: begin  // rf_rdata = rs1
                    if (opc == OP_AUIPC || opc == OP_JAL) A <= pc;
                    else if (opc == OP_LUI || ir[19:15] == 5'd0) A <= 32'd0;
                    else A <= rf_rdata;
                    phase <= 1'b0;
                    jump <= 1'b0;
                    st <= legal ? S_RS2 : S_TRAP;
                    if (!legal) trap <= 1'b1;
                end
                S_RS2: begin  // rf_rdata = rs2
                    B <= (ir[24:20] == 5'd0) ? 32'd0 : rf_rdata;
                    cnt <= 5'd0;
                    carry <= sub;
                    zero <= 1'b1;
                    if (opc == OP_FENCE) begin
                        mem_addr <= pc4;
                        mem_valid <= 1'b1;
                        st <= S_FETCH;
                    end else if (is_shift) begin
                        cnt <= is_imm ? ir[24:20] : rf_rdata[4:0];
                        sh_left <= (f3 == 3'b001);
                        sh_arith <= f7_5;
                        sh_more <= 1'b0;
                        st <= S_SHIFT;
                    end else st <= S_PASS;
                end
                S_PASS: begin
                    A <= {res, A[31:1]};
                    B <= {B[0], B[31:1]};
                    carry <= c_out;
                    zero <= zero & ~s_bit;
                    cnt <= cnt + 5'd1;
                    if (cnt == 5'd31) begin
                        lt <= (a0 ^ b0) ? a0 : s_bit;
                        ltu <= ~c_out;
                        st <= S_POST;
                    end
                end
                S_POST: begin  // A = result of the pass
                    cnt <= 5'd0;
                    carry <= 1'b0;
                    case (opc)
                        OP_OP, OP_IMM: begin
                            if (f3 == 3'b010) A <= {31'd0, lt};
                            else if (f3 == 3'b011) A <= {31'd0, ltu};
                            st <= S_WB;
                        end
                        OP_JAL, OP_JALR: begin
                            if (!phase) begin  // target computed: keep it, then link = pc + 4
                                mem_addr <= {A[31:1], 1'b0};
                                jump <= 1'b1;
                                A <= pc;
                                phase <= 1'b1;
                                st <= S_PASS;
                            end else st <= S_WB;
                        end
                        OP_BR: begin
                            if (!phase && br_take) begin
                                A <= pc;
                                phase <= 1'b1;
                                st <= S_PASS;
                            end else begin
                                mem_addr <= phase ? A : pc4;
                                mem_valid <= 1'b1;
                                st <= S_FETCH;
                            end
                        end
                        OP_LD: begin
                            mem_addr <= A;
                            mem_wstrb <= 4'd0;
                            mem_valid <= 1'b1;
                            st <= S_MEM;
                        end
                        OP_ST: begin  // address done; rs2 is read again for the data
                            mem_addr <= A;
                            st <= S_LOADA;
                        end
                        default: st <= S_WB;  // LUI, AUIPC
                    endcase
                end
                S_LOADA: begin  // store: A = rs2, then shift it to its byte lane
                    A <= (ir[24:20] == 5'd0) ? 32'd0 : rf_rdata;
                    cnt <= {off, 3'b000};
                    sh_left <= 1'b1;
                    sh_more <= 1'b0;
                    st <= S_SHIFT;
                end
                S_STD: begin
                    mem_wdata <= A;
                    case (f3[1:0])
                        2'b00: mem_wstrb <= 4'b0001 << off;
                        2'b01: mem_wstrb <= off[1] ? 4'b1100 : 4'b0011;
                        default: mem_wstrb <= 4'b1111;
                    endcase
                    mem_valid <= 1'b1;
                    st <= S_MEM;
                end
                S_MEM: if (mem_ready) begin
                    mem_valid <= 1'b0;
                    if (mem_wstrb != 4'd0) begin  // store done
                        mem_wstrb <= 4'd0;
                        mem_addr <= pc4;
                        mem_valid <= 1'b1;
                        st <= S_FETCH;
                    end else begin  // load: align with a left then a right shift
                        A <= mem_rdata;
                        sh_left <= 1'b1;
                        sh_arith <= !f3[2];
                        case (f3[1:0])
                            2'b00: begin cnt <= {~off, 3'b000}; sh_more <= 1'b1; end
                            2'b01: begin cnt <= {~off[1], 4'b0000}; sh_more <= 1'b1; end
                            default: begin cnt <= 5'd0; sh_more <= 1'b0; end
                        endcase
                        st <= S_SHIFT;
                    end
                end
                S_SHIFT: begin
                    if (cnt == 5'd0) begin
                        if (sh_more) begin  // load extension: right shift by 24 / 16
                            sh_left <= 1'b0;
                            sh_more <= 1'b0;
                            cnt <= f3[0] ? 5'd16 : 5'd24;
                        end else st <= (opc == OP_ST) ? S_STD : S_WB;
                    end else begin
                        A <= sh_left ? {A[30:0], 1'b0} : {sh_arith & A[31], A[31:1]};
                        cnt <= cnt - 5'd1;
                    end
                end
                S_WB: begin
                    rf_we <= 1'b1;
                    if (!jump) mem_addr <= pc4;
                    mem_valid <= 1'b1;
                    st <= S_FETCH;
                end
                default: ;  // S_TRAP: halted
            endcase
        end
    end
endmodule
`default_nettype wire
