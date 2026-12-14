// Tessera Setup/Geometry Processing Unit (SPU v2): a small microcoded engine
// that runs triangle setup, the vertex transform and indexed primitive
// assembly (rtl/gpu/spu_setup.spu, assembled by scripts/spuasm.py).
//
// Register file and microcode share two 512x36 block RAMs (written together,
// port A of the first also fetches microcode), so operand selection costs no
// logic. Map: r0..r63 registers (r63 reads as zero), microcode from 64 with a
// 3-entry jump table at 64..66, the post-transform vertex cache at 384..511
// (reached with LDX/STX). Datapath: one 36-bit ALU, a signed 18x18
// multiply-accumulator with a 40-bit accumulator, the 54-bit iterative divider.
// Two clocks per microinstruction (operand read, execute + prefetch), three
// for LDX, plus divider stalls.
//
// Word: [35:31] op [30:25] d [24:19] a [18:13] b [12:0] imm   (ISA: scripts/spuasm.py)
`default_nettype none
module tsr_spu #(
    parameter SW = 7,                    // triangle-store slot width
    parameter UCODE = "spu_setup.hex",   // assembled image (registers + microcode)
    parameter [8:0] ENTRY = 9'd64
) (
    input  wire          clk,
    input  wire          rst,
    // host (command processor) register writes; only while idle
    input  wire          host_we,
    input  wire [5:0]    host_waddr,
    input  wire [31:0]   host_wdata,
    input  wire          start,
    input  wire [1:0]    entry,          // 0 setup (TRI), 1 vertex transform, 2 indexed triangle
    input  wire [SW-1:0] slot,
    output reg           busy,
    output reg           done,
    output reg           accepted,
    // triangle store write port
    output reg           we,
    output reg  [SW-1:0] wslot,
    output reg  [4:0]    widx,
    output reg  [35:0]   wdata
);
    localparam OP_ADD = 5'd1, OP_SUB = 5'd2, OP_ADDI = 5'd3, OP_MIN = 5'd4, OP_MAX = 5'd5,
               OP_SRA4 = 5'd6, OP_SLL4 = 5'd7, OP_UNPK = 5'd8, OP_TLB = 5'd9, OP_MOVA = 5'd10,
               OP_MAC = 5'd11, OP_OUT = 5'd12, OP_DIV = 5'd13, OP_BRZ = 5'd14, OP_BRNEG = 5'd15,
               OP_BRPOS = 5'd16, OP_BRBC = 5'd17, OP_JMP = 5'd18, OP_ACCEPT = 5'd19,
               OP_REJECT = 5'd20, OP_PACK = 5'd21, OP_LDX = 5'd22, OP_STX = 5'd23,
               OP_BROV = 5'd24;
    localparam S_IDLE = 3'd0, S_LDX = 3'd1, S_READ = 3'd2, S_EXEC = 3'd3, S_FETCH = 3'd4;

    reg [2:0]  st;
    reg [8:0]  pc;
    reg [35:0] uop;
    reg [7:0]  flags8;     // copy of r6 for the record header
    reg [39:0] acc;
    reg [37:0] q;          // last quotient, two's complement mod 2^38
    reg        ovf;        // last quotient magnitude >= 2^34
    reg        div_wait, div_neg;

    // ------------------------------------------------------------------ RF + microcode
    wire [35:0] qa, qb;
    reg  [8:0]  ra;
    reg  [5:0]  rb;
    wire [4:0]  u_op = uop[35:31];
    wire [5:0]  u_d = uop[30:25];
    wire [12:0] imm = uop[12:0];
    reg         x_we;      // result write in EXEC (or S_LDX)
    reg  [35:0] result;
    wire [35:0] sum;
    wire        is_stx = (u_op == OP_STX);
    wire        rf_we = host_we || x_we;
    wire [8:0]  rf_wa = host_we ? {3'd0, host_waddr} : is_stx ? sum[8:0] : {3'd0, u_d};
    wire [35:0] rf_wd = host_we ? {{4{host_wdata[31]}}, host_wdata} : result;
    wire        rf_wen = rf_we && (rf_wa != 9'd63);  // r63 stays zero

    tsr_ram_sdp #(.W(36), .DEPTH(512), .INIT(UCODE)) u_rfa (
        .wclk(clk), .we(rf_wen), .waddr(rf_wa), .wdata(rf_wd),
        .rclk(clk), .re(1'b1), .raddr(ra), .rdata(qa));
    tsr_ram_sdp #(.W(36), .DEPTH(512), .INIT(UCODE)) u_rfb (
        .wclk(clk), .we(rf_wen), .waddr(rf_wa), .wdata(rf_wd),
        .rclk(clk), .re(1'b1), .raddr({3'd0, rb}), .rdata(qb));

    // ------------------------------------------------------------------ ALU
    wire [35:0] A = qa, B = qb;
    wire        imm_op = (u_op == OP_ADDI) || (u_op == OP_LDX) || is_stx;
    wire        do_sub = (u_op == OP_SUB) || (u_op == OP_MIN) || (u_op == OP_MAX);
    wire [35:0] opb = imm_op ? {{23{imm[12]}}, imm} : B;
    assign      sum = A + (do_sub ? ~opb : opb) + {35'd0, do_sub};
    wire        lt = sum[35];  // A < B for MIN/MAX (operands are far from overflow)
    reg  [35:0] field;
    always @(*) begin
        case (imm[3:0])
            4'd0: field = {{20{A[15]}}, A[15:0]};                    // x / low half, signed
            4'd1: field = {{20{A[31]}}, A[31:16]};                   // y / high half, signed
            4'd2: field = {20'd0, A[31:16]};                         // z
            4'd3: field = {28'd0, A[15:11], A[15:13]};               // r8
            4'd4: field = {28'd0, A[10:5], A[10:9]};                 // g8
            4'd5: field = {28'd0, A[4:0], A[4:2]};                   // b8
            4'd6: field = {24'd0, A[11:0]};                          // scissor low
            4'd7: field = {24'd0, A[27:16]};                         // scissor high
            4'd8: field = {29'd0, A[5:0], 1'b0};                     // 2 * index 0
            4'd9: field = {29'd0, A[13:8], 1'b0};                    // 2 * index 1
            default: field = {29'd0, A[21:16], 1'b0};                // 2 * index 2
        endcase
    end
    // top-left rule: bias = !(By < 0 || (By == 0 && Bx > 0)), Bx = A, By = B
    wire        b_zero = (B == 36'd0), a_pos = !A[35] && (A != 36'd0);
    wire        bias = !(B[35] || (b_zero && a_pos));
    // MOVA: acc (imm[2] = 0) or the quotient, arithmetic shift right by 0 / 14 / 20
    wire [39:0] mv_src = imm[2] ? {{2{q[37]}}, q} : acc;
    reg  [35:0] mv;
    always @(*) begin
        case (imm[1:0])
            2'd1: mv = {{10{mv_src[39]}}, mv_src[39:14]};
            2'd2: mv = {{16{mv_src[39]}}, mv_src[39:20]};
            default: mv = mv_src[35:0];
        endcase
    end
    always @(*) begin
        case (u_op)
            OP_MIN:  result = lt ? A : B;
            OP_MAX:  result = lt ? B : A;
            OP_SRA4: result = {{4{A[35]}}, A[35:4]};
            OP_SLL4: result = {A[31:0], 4'd0};
            OP_UNPK: result = field;
            OP_TLB:  result = {35'd0, bias};
            OP_MOVA: result = mv;
            OP_PACK: result = {4'd0, B[15:0], A[15:0]};
            OP_LDX:  result = qa;   // in S_LDX: the word read from RF[A + imm]
            OP_STX:  result = B;
            default: result = sum;  // ADD, SUB, ADDI
        endcase
    end

    // ------------------------------------------------------------------ MAC
    reg  [17:0] mac_a;
    always @(*) begin
        case (imm[1:0])
            2'd0: mac_a = A[17:0];
            2'd1: mac_a = {1'b0, q[16:0]};
            2'd2: mac_a = {1'b0, q[33:17]};
            default: mac_a = {14'd0, q[37:34]};
        endcase
    end
    wire [17:0] mac_b = imm[2] ? {13'd0, imm[11:7]} : B[17:0];
    wire signed [35:0] prod = $signed(mac_a) * $signed(mac_b);
    wire [39:0] prod_x = {{4{prod[35]}}, prod};
    wire [39:0] prod_sh = (imm[4:3] == 2'd1) ? {prod_x[22:0], 17'd0} :
                          (imm[4:3] == 2'd2) ? {prod_x[5:0], 34'd0} : prod_x;
    wire        msub = (imm[6:5] == 2'd2);
    wire [39:0] acc_in = (imm[6:5] == 2'd0) ? 40'd0 : acc;
    wire [39:0] acc_sum = acc_in + (msub ? ~prod_sh : prod_sh) + {39'd0, msub};

    // ------------------------------------------------------------------ divider
    reg         div_start;
    reg  [53:0] div_num;
    reg  [33:0] div_den;
    wire        div_busy, div_done;
    wire [53:0] div_quo;
    tsr_divider #(.NW(54), .DW(34)) u_div (
        .clk(clk), .rst(rst), .start(div_start), .num(div_num), .den(div_den),
        .busy(div_busy), .done(div_done), .quo(div_quo));
    wire [33:0] a_mag = A[35] ? -A[33:0] : A[33:0];

    // ------------------------------------------------------------------ control
    reg  taken;
    always @(*) begin
        case (u_op)
            OP_BRZ:   taken = (A == 36'd0);
            OP_BRNEG: taken = A[35];
            OP_BRPOS: taken = !A[35] && (A != 36'd0);
            OP_BRBC:  taken = !A[imm[11:9]];
            OP_BROV:  taken = ovf;
            OP_JMP:   taken = 1'b1;
            default:  taken = 1'b0;
        endcase
    end
    wire [8:0] next_pc = taken ? imm[8:0] : pc + 9'd1;
    wire       stall = (u_op == OP_DIV) && !(div_wait && div_done);

    always @(*) begin
        case (st)
            S_READ:  begin ra = {3'd0, qa[24:19]}; rb = qa[18:13]; end  // operands of the fetched word
            S_EXEC:  begin ra = (u_op == OP_LDX) ? sum[8:0] : next_pc; rb = 6'd0; end
            S_LDX:   begin ra = pc + 9'd1; rb = 6'd0; end              // prefetch after the load
            S_FETCH: begin ra = pc; rb = 6'd0; end
            default: begin ra = pc; rb = 6'd0; end                      // first fetch
        endcase
    end

    always @(*) begin
        x_we = 1'b0;
        if (st == S_LDX) x_we = 1'b1;
        else if (st == S_EXEC)
            case (u_op)
                OP_ADD, OP_SUB, OP_ADDI, OP_MIN, OP_MAX, OP_SRA4, OP_SLL4,
                OP_UNPK, OP_TLB, OP_MOVA, OP_PACK, OP_STX: x_we = 1'b1;
                default: x_we = 1'b0;
            endcase
    end

    always @(posedge clk) begin
        done <= 1'b0;
        we <= 1'b0;
        div_start <= 1'b0;
        if (host_we && host_waddr == 6'd6) flags8 <= host_wdata[7:0];
        if (rst) begin
            st <= S_IDLE;
            busy <= 1'b0;
            accepted <= 1'b0;
            div_wait <= 1'b0;
            flags8 <= 8'd0;
            ovf <= 1'b0;
        end else begin
            case (st)
                S_IDLE: if (start) begin
                    pc <= ENTRY + {7'd0, entry};
                    wslot <= slot;
                    busy <= 1'b1;
                    st <= S_FETCH;
                end
                S_FETCH: st <= S_READ;
                S_LDX: begin
                    pc <= pc + 9'd1;
                    st <= S_READ;
                end
                S_READ: begin
                    uop <= qa;
                    st <= S_EXEC;
                end
                default: begin  // S_EXEC
                    case (u_op)
                        OP_MAC: acc <= acc_sum;
                        OP_OUT: begin
                            we <= 1'b1;
                            widx <= imm[4:0];
                            case (imm[7:5])
                                3'd0: wdata <= acc[35:0];
                                3'd1: wdata <= {2'b00, acc[37:4]};
                                3'd2: wdata <= {2'b00, q[33:0]};
                                3'd3: wdata <= {flags8, 4'd0, B[11:0], A[11:0]};
                                3'd4: wdata <= {12'd0, B[11:0], A[11:0]};
                                3'd5: wdata <= {2'b00, B[16:0], A[16:0]};
                                default: wdata <= 36'd0;
                            endcase
                        end
                        OP_DIV: begin
                            if (!div_wait) begin
                                div_num <= {a_mag, 20'd0};
                                div_den <= B[33:0];
                                div_neg <= A[35];
                                div_start <= 1'b1;
                                div_wait <= 1'b1;
                            end else if (div_done) begin
                                q <= div_neg ? (38'd0 - div_quo[37:0]) : div_quo[37:0];
                                ovf <= (div_quo[53:34] != 20'd0);
                                div_wait <= 1'b0;
                            end
                        end
                        OP_ACCEPT, OP_REJECT: begin
                            done <= 1'b1;
                            accepted <= (u_op == OP_ACCEPT);
                            busy <= 1'b0;
                        end
                        default: ;
                    endcase
                    if (u_op == OP_ACCEPT || u_op == OP_REJECT) st <= S_IDLE;
                    else if (u_op == OP_LDX) st <= S_LDX;  // the load lands next cycle
                    else if (!stall) begin
                        pc <= next_pc;
                        st <= S_READ;
                    end
                end
            endcase
        end
    end
endmodule
`default_nettype wire
