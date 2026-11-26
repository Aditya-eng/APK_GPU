// tsr_rv32 — Tessera's small RV32IM core.
// Multi-cycle (FETCH -> RS1 -> EXEC [-> MEM | MULDIV]), ~4-6 clocks per
// instruction, synchronous-read register file (maps to block RAM or LUT RAM),
// one barrel shifter (left shifts via bit reversal), iterative mul/div.
// No CSRs, interrupts or misaligned accesses: ECALL/EBREAK/illegal halt with
// `trap` set.
//
// Bus: mem_valid is held with a stable address until mem_ready (one cycle);
// mem_wstrb == 0 means read, and read data is valid with mem_ready.
`default_nettype none
module tsr_rv32 #(
    parameter [31:0] RESET_PC = 32'h0000_0000,
    parameter HAS_M = 1  // 0: RV32I only (M opcodes trap); saves ~900 LUTs on the 9K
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
    localparam S_FETCH = 3'd0, S_RS1 = 3'd1, S_EXEC = 3'd2, S_MEM = 3'd3, S_MD = 3'd4, S_TRAP = 3'd5,
               S_SHIFT = 3'd6;
    reg [2:0]  st;
    reg [31:0] pc, ir, rs1v;

    // ------------------------------------------------------------ register file
    reg  [31:0] rf [0:31];
    reg  [31:0] rf_rdata;
    reg  [4:0]  rf_raddr;
    reg         rf_we;
    reg  [4:0]  rf_waddr;
    reg  [31:0] rf_wdata;
    integer i;
    initial for (i = 0; i < 32; i = i + 1) rf[i] = 32'd0;
    always @(posedge clk) begin
        if (rf_we && rf_waddr != 5'd0) rf[rf_waddr] <= rf_wdata;
        rf_rdata <= rf[rf_raddr];
    end
    always @(*) begin
        if (st == S_FETCH) rf_raddr = mem_rdata[19:15];  // rs1 of the instruction arriving now
        else rf_raddr = ir[24:20];                       // rs2
    end

    // ------------------------------------------------------------ decode
    wire [6:0] opc  = ir[6:0];
    wire [4:0] rd   = ir[11:7];
    wire [2:0] f3   = ir[14:12];
    wire [6:0] f7   = ir[31:25];
    wire [31:0] imm_i = {{20{ir[31]}}, ir[31:20]};
    wire [31:0] imm_s = {{20{ir[31]}}, ir[31:25], ir[11:7]};
    wire [31:0] imm_b = {{19{ir[31]}}, ir[31], ir[7], ir[30:25], ir[11:8], 1'b0};
    wire [31:0] imm_u = {ir[31:12], 12'd0};
    wire [31:0] imm_j = {{11{ir[31]}}, ir[31], ir[19:12], ir[20], ir[30:21], 1'b0};
    wire [31:0] rs2v  = (ir[24:20] == 5'd0) ? 32'd0 : rf_rdata;

    localparam OP_LUI = 7'b0110111, OP_AUIPC = 7'b0010111, OP_JAL = 7'b1101111, OP_JALR = 7'b1100111,
               OP_BR = 7'b1100011, OP_LD = 7'b0000011, OP_ST = 7'b0100011, OP_IMM = 7'b0010011,
               OP_OP = 7'b0110011, OP_FENCE = 7'b0001111;

    // ------------------------------------------------------------ ALU
    wire        is_imm = (opc == OP_IMM);
    wire [31:0] opb = is_imm ? imm_i : rs2v;
    // One adder serves ADD/SUB, SLT(U)(I) and all branch comparisons.
    wire        use_sub = (opc == OP_BR) || (f3 == 3'b010) || (f3 == 3'b011) ||
                          ((opc == OP_OP) && f7[5]);
    wire [32:0] addsub = {1'b0, rs1v} + {1'b0, use_sub ? ~opb : opb} + {32'd0, use_sub};
    wire [31:0] sum = addsub[31:0];
    wire        ltu = ~addsub[32];                                   // borrow
    wire        lt  = (rs1v[31] ^ opb[31]) ? rs1v[31] : addsub[31];
    wire        eq  = (addsub[31:0] == 32'd0);
    // Shifts are serial (1 bit per clock in S_SHIFT, operating in place on rs1v):
    // far smaller than a 32-bit barrel shifter on a LUT4 FPGA.
    wire        is_shift = (f3 == 3'b001) || (f3 == 3'b101);
    wire        sh_left  = (f3 == 3'b001);
    wire        sh_arith = f7[5];
    reg  [4:0]  sh_cnt;
    reg  [31:0] alu;
    always @(*) begin
        case (f3)
            3'b000: alu = sum;
            3'b010: alu = {31'd0, lt};
            3'b011: alu = {31'd0, ltu};
            3'b100: alu = rs1v ^ opb;
            3'b110: alu = rs1v | opb;
            default: alu = rs1v & opb;  // 3'b111 (shifts go through S_SHIFT)
        endcase
    end
    wire op_legal = (f7 == 7'b0000000) || (f7 == 7'b0100000 && (f3 == 3'b000 || f3 == 3'b101));
    wire imm_legal = (f3 != 3'b001 && f3 != 3'b101) || f7 == 7'b0000000 || (f3 == 3'b101 && f7 == 7'b0100000);
    wire is_mul = (opc == OP_OP) && (f7 == 7'b0000001);

    reg br_take;  // branches compare rs1 with rs2 (opb == rs2v for OP_BR)
    always @(*) begin
        case (f3)
            3'b000: br_take = eq;
            3'b001: br_take = ~eq;
            3'b100: br_take = lt;
            3'b101: br_take = ~lt;
            3'b110: br_take = ltu;
            default: br_take = ~ltu;  // 3'b111 (010/011 rejected as illegal)
        endcase
    end

    // ------------------------------------------------------------ mul/div
    reg  md_start;
    wire md_busy, md_done;
    wire [31:0] md_result;
    generate
        if (HAS_M) begin : g_m
            tsr_rv32_muldiv u_md (.clk(clk), .rst(rst), .start(md_start), .funct3(f3), .a(rs1v),
                                  .b(rs2v), .busy(md_busy), .done(md_done), .result(md_result));
        end else begin : g_no_m
            assign md_busy = 1'b0;
            assign md_done = 1'b0;
            assign md_result = 32'd0;
        end
    endgenerate

    // ------------------------------------------------------------ load/store
    wire [31:0] ls_addr = rs1v + ((opc == OP_ST) ? imm_s : imm_i);
    wire [1:0]  boff = mem_addr[1:0];
    wire [31:0] ld_sh = mem_rdata >> {boff, 3'b000};
    reg  [31:0] ld_val;
    always @(*) begin
        case (f3)
            3'b000: ld_val = {{24{ld_sh[7]}}, ld_sh[7:0]};
            3'b001: ld_val = {{16{ld_sh[15]}}, ld_sh[15:0]};
            3'b100: ld_val = {24'd0, ld_sh[7:0]};
            3'b101: ld_val = {16'd0, ld_sh[15:0]};
            default: ld_val = mem_rdata;
        endcase
    end

    wire [31:0] pc4 = pc + 32'd4;
    // one PC-relative adder for JAL, branches and AUIPC
    wire [31:0] pc_rel = pc + ((opc == OP_JAL) ? imm_j : (opc == OP_BR) ? imm_b : imm_u);

    task fetch(input [31:0] npc);
        begin
            pc <= npc;
            mem_valid <= 1'b1;
            mem_addr <= npc;
            mem_wstrb <= 4'd0;
            st <= S_FETCH;
        end
    endtask
    task wb(input [31:0] v);
        begin
            rf_we <= 1'b1; rf_waddr <= rd; rf_wdata <= v;
        end
    endtask

    always @(posedge clk) begin
        rf_we <= 1'b0;
        md_start <= 1'b0;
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
                    mem_valid <= 1'b0;
                    st <= S_RS1;
                end
                S_RS1: begin
                    rs1v <= (ir[19:15] == 5'd0) ? 32'd0 : rf_rdata;
                    st <= S_EXEC;
                end
                S_EXEC: begin
                    case (opc)
                        OP_LUI:   begin wb(imm_u); fetch(pc4); end
                        OP_AUIPC: begin wb(pc_rel); fetch(pc4); end
                        OP_JAL:   begin wb(pc4); fetch(pc_rel); end
                        OP_JALR:  if (f3 == 3'b000) begin wb(pc4); fetch(ls_addr & ~32'd1); end
                                  else begin trap <= 1'b1; st <= S_TRAP; end
                        OP_BR:    if (f3 == 3'b010 || f3 == 3'b011) begin trap <= 1'b1; st <= S_TRAP; end
                                  else fetch(br_take ? pc_rel : pc4);
                        OP_IMM:   if (!imm_legal) begin trap <= 1'b1; st <= S_TRAP; end
                                  else if (is_shift) begin sh_cnt <= opb[4:0]; st <= S_SHIFT; end
                                  else begin wb(alu); fetch(pc4); end
                        OP_OP: begin
                            if (is_mul && HAS_M) begin md_start <= 1'b1; st <= S_MD; end
                            else if (op_legal && is_shift) begin sh_cnt <= opb[4:0]; st <= S_SHIFT; end
                            else if (op_legal) begin wb(alu); fetch(pc4); end
                            else begin trap <= 1'b1; st <= S_TRAP; end
                        end
                        OP_LD: begin
                            if (f3 == 3'b011 || f3 == 3'b110 || f3 == 3'b111) begin trap <= 1'b1; st <= S_TRAP; end
                            else begin
                                mem_valid <= 1'b1;
                                mem_addr <= ls_addr;
                                mem_wstrb <= 4'd0;
                                st <= S_MEM;
                            end
                        end
                        OP_ST: begin
                            if (f3[2] || f3 == 3'b011) begin trap <= 1'b1; st <= S_TRAP; end
                            else begin
                                mem_valid <= 1'b1;
                                mem_addr <= ls_addr;
                                case (f3)
                                    3'b000: begin
                                        mem_wdata <= {4{rs2v[7:0]}};
                                        mem_wstrb <= 4'b0001 << ls_addr[1:0];
                                    end
                                    3'b001: begin
                                        mem_wdata <= {2{rs2v[15:0]}};
                                        mem_wstrb <= ls_addr[1] ? 4'b1100 : 4'b0011;
                                    end
                                    default: begin
                                        mem_wdata <= rs2v;
                                        mem_wstrb <= 4'b1111;
                                    end
                                endcase
                                st <= S_MEM;
                            end
                        end
                        OP_FENCE: fetch(pc4);
                        default: begin trap <= 1'b1; st <= S_TRAP; end  // SYSTEM, illegal
                    endcase
                end
                S_MEM: if (mem_ready) begin
                    if (mem_wstrb == 4'd0) wb(ld_val);
                    fetch(pc4);
                end
                S_SHIFT: begin
                    if (sh_cnt == 5'd0) begin
                        wb(rs1v);
                        fetch(pc4);
                    end else begin
                        rs1v <= sh_left ? {rs1v[30:0], 1'b0} : {sh_arith & rs1v[31], rs1v[31:1]};
                        sh_cnt <= sh_cnt - 5'd1;
                    end
                end
                S_MD: if (md_done) begin
                    wb(md_result);
                    fetch(pc4);
                end
                default: ;  // S_TRAP: halted
            endcase
        end
    end
endmodule
`default_nettype wire
