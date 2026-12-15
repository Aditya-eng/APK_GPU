// Strip rasterizer (architecture.md section 5).
//
// For every strip of the displayed ("front") frame:
//   CLEAR  colour <- clear colour, Z <- 0xFFFF            (1 pixel / clock)
//   for each triangle record:
//     FETCH  read word 0; reject if its y-range misses the strip; else read all 20
//     START  Erow = E00 + dy*16*Bx, Prow = P00 + dy*gy  (one shared 18x18 multiplier)
//     WALK   1 pixel / clock over bbox rows in the strip, ending a row early once
//            it leaves the triangle; in_tri pixels go to the shading pipeline
//   shading: Z read -> Z test -> RGB565 (+ordered dither) -> colour/Z write
//
// Strip n renders into colour bank n&1 once the scanout has finished showing
// strip n-2 (strip_done events). frame_start (vertical blank) restarts at strip 0
// and lets the GPU top swap the triangle store (frame_begin pulse).
`default_nettype none
module tsr_raster #(
    parameter RT_W = 320,
    parameter RT_H = 240,
    parameter STRIP_LOG2 = 3,
    parameter MAX_TRIS = 64,
    parameter STRIP_PIX = RT_W << STRIP_LOG2,
    parameter NSTRIPS = RT_H >> STRIP_LOG2,
    parameter ZAW = $clog2(STRIP_PIX),
    parameter CAW = ZAW + 1,                 // colour address: {bank, offset}
    parameter SW = $clog2(2 * MAX_TRIS),     // triangle-store slot width
    parameter RAW = SW + 2,                  // store row address: {slot, row}
    parameter TW = $clog2(MAX_TRIS + 1)
) (
    input  wire           clk,
    input  wire           rst,
    input  wire           frame_start,  // core-domain pulses from the scanout
    input  wire           strip_done,
    output reg            frame_begin,  // pulse: GPU top may swap front/back now
    input  wire [TW-1:0]  front_count,
    input  wire [15:0]    front_clear,
    input  wire           front_sel,
    output wire [RAW-1:0] rec_raddr,
    output wire           rec_re,
    input  wire [35:0]    rec_q0, rec_q1, rec_q2, rec_q3, rec_q4,  // words 5j+0..5j+4
    output reg            col_we,
    output reg  [CAW-1:0] col_waddr,
    output reg  [15:0]    col_wdata,
    output wire           busy,
    output reg            underrun
);
    localparam [SW-1:0] FRONT1 = MAX_TRIS;

    localparam S_IDLE = 4'd0, S_FBEGIN = 4'd1, S_FLATCH = 4'd2, S_CLEAR = 4'd3, S_TRI = 4'd4,
               S_FETCH = 4'd5, S_START = 4'd6, S_WALK = 4'd7, S_NEXT = 4'd8, S_DRAIN = 4'd9,
               S_FWAIT = 4'd10;
    reg [3:0] state;

    // ---------------------------------------------------------------- frame / strip bookkeeping
    reg          frame_valid, pending_frame;
    reg [5:0]    n;          // strip being rendered / strips completed this frame
    reg [5:0]    disp_done;  // strips the scanout has finished showing this frame
    reg [TW-1:0] count;
    reg [15:0]   clear_col;
    reg          bank;       // colour bank of strip n
    reg [11:0]   y0, y1;     // rows of strip n
    reg [SW-1:0] tri_base, tri_slot;
    reg [TW-1:0] t;

    wire strip_ok = frame_valid && (n < NSTRIPS) && (n < 6'd2 || disp_done >= n - 6'd1);
    assign busy = (state != S_IDLE);

    // ---------------------------------------------------------------- record registers
    reg [11:0] xmin, xmax, ymin, ymax;
    reg [7:0]  flags;
    reg signed [35:0] E0, E1, E2, Er0, Er1, Er2;          // current pixel / row start
    reg signed [16:0] Bx0, Bx1, Bx2, By0, By1, By2;
    // z is kept modulo 2^34; r, g, b only modulo 2^26: a colour at a covered pixel
    // lies in (-2^17, 2^24), so the low 26 bits already give the exact value the
    // model computes modulo 2^34 (architecture.md section 3).
    reg [33:0] P0, Pr0, gx0, gy0;
    reg [25:0] P1, P2, P3, Pr1, Pr2, Pr3;
    reg [25:0] gx1, gx2, gx3, gy1, gy2, gy3;

    // dEx = -16*By is applied as a subtraction; dEy = 16*Bx
    wire signed [35:0] sBy0 = $signed({By0, 4'b0}), sBy1 = $signed({By1, 4'b0}), sBy2 = $signed({By2, 4'b0});
    wire signed [35:0] dEy0 = $signed({Bx0, 4'b0}), dEy1 = $signed({Bx1, 4'b0}), dEy2 = $signed({Bx2, 4'b0});

    // ---------------------------------------------------------------- record fetch
    reg [1:0] fetch_j, recv_j;
    reg       recv_v;
    assign rec_raddr = {tri_slot, fetch_j};
    assign rec_re = (state == S_FETCH);
    wire [11:0] w_ymin = rec_q0[11:0], w_ymax = rec_q0[23:12];

    // ---------------------------------------------------------------- strip-start multiplier
    reg [3:0]  mop;            // op being issued 0..10
    reg [3:0]  m1_tag, m2_tag;
    reg        m1_v, m2_v;
    reg [11:0] dy;
    reg signed [17:0] m1_a, m1_b;
    reg signed [35:0] m2_p;
    reg signed [17:0] mb;
    always @(*) begin
        case (mop)
            4'd0: mb = {Bx0[16], Bx0};
            4'd1: mb = {Bx1[16], Bx1};
            4'd2: mb = {Bx2[16], Bx2};
            4'd3: mb = {1'b0, gy0[16:0]};
            4'd4: mb = {1'b0, gy0[33:17]};
            4'd5: mb = {1'b0, gy1[16:0]};
            4'd6: mb = {9'd0, gy1[25:17]};
            4'd7: mb = {1'b0, gy2[16:0]};
            4'd8: mb = {9'd0, gy2[25:17]};
            4'd9: mb = {1'b0, gy3[16:0]};
            default: mb = {9'd0, gy3[25:17]};
        endcase
    end
    wire [33:0] m2_lo = m2_p[33:0];
    wire [33:0] m2_hi = {m2_p[16:0], 17'd0};
    wire signed [35:0] m2_e = $signed({m2_p[31:0], 4'b0});
    // one adder for all strip-start accumulations: Er += dy*16*Bx, Pr += dy*gy (lo, hi<<17)
    reg [35:0] st_acc;
    always @(*) begin
        case (m2_tag)
            4'd0: st_acc = Er0;
            4'd1: st_acc = Er1;
            4'd2: st_acc = Er2;
            4'd3, 4'd4: st_acc = {2'b00, Pr0};
            4'd5, 4'd6: st_acc = {10'd0, Pr1};
            4'd7, 4'd8: st_acc = {10'd0, Pr2};
            default:    st_acc = {10'd0, Pr3};
        endcase
    end
    wire [35:0] st_add = (m2_tag <= 4'd2) ? m2_e : m2_tag[0] ? {2'b00, m2_lo} : {2'b00, m2_hi};
    wire [35:0] st_sum = st_acc + st_add;

    // ---------------------------------------------------------------- walk
    reg [11:0] x, y, r1;
    reg [ZAW-1:0] pix_addr, row_addr;
    reg seen_in;
    wire in_tri = ~E0[35] & ~E1[35] & ~E2[35];
    wire row_end = (x == xmax) || (!in_tri && seen_in);
    wire last_row = (y == r1);
    wire signed [35:0] Ern0 = Er0 + dEy0, Ern1 = Er1 + dEy1, Ern2 = Er2 + dEy2;
    wire [33:0] Prn0 = Pr0 + gy0;
    wire [25:0] Prn1 = Pr1 + gy1, Prn2 = Pr2 + gy2, Prn3 = Pr3 + gy3;

    // ---------------------------------------------------------------- shading pipeline
    function [7:0] clamp8(input [25:0] p);  // 8.16 colour, mod 2^26
        clamp8 = p[25] ? 8'd0 : p[24] ? 8'd255 : p[23:16];
    endfunction
    function [15:0] clamp16(input [33:0] p);
        clamp16 = p[33] ? 16'd0 : (|p[32:32]) ? 16'hFFFF : p[31:16];
    endfunction

    wire pix_v = (state == S_WALK) && in_tri;
    reg  s0_v, s0_dither, s0_zwrite;
    reg  [1:0] s0_zf, s0_x, s0_y;
    reg  [ZAW-1:0] s0_addr;
    reg  [15:0] s0_z;
    reg  [7:0]  s0_r, s0_g, s0_b;
    wire [15:0] z_old;
    reg         z_we;
    reg  [ZAW-1:0] z_waddr;
    reg  [15:0] z_wdata;

    tsr_ram_sdp #(.W(16), .DEPTH(STRIP_PIX)) u_zbuf (
        .wclk(clk), .we(z_we), .waddr(z_waddr), .wdata(z_wdata),
        .rclk(clk), .re(state == S_WALK), .raddr(pix_addr), .rdata(z_old));

    wire z_pass = (s0_zf == 2'd0) ? 1'b1 :
                  (s0_zf == 2'd1) ? (s0_z < z_old) :
                  (s0_zf == 2'd2) ? (s0_z <= z_old) : (s0_z > z_old);
    reg [3:0] bayer;
    always @(*) begin
        case ({s0_y, s0_x})
            4'b00_00: bayer = 4'd0;  4'b00_01: bayer = 4'd8;  4'b00_10: bayer = 4'd2;  4'b00_11: bayer = 4'd10;
            4'b01_00: bayer = 4'd12; 4'b01_01: bayer = 4'd4;  4'b01_10: bayer = 4'd14; 4'b01_11: bayer = 4'd6;
            4'b10_00: bayer = 4'd3;  4'b10_01: bayer = 4'd11; 4'b10_10: bayer = 4'd1;  4'b10_11: bayer = 4'd9;
            4'b11_00: bayer = 4'd15; 4'b11_01: bayer = 4'd7;  4'b11_10: bayer = 4'd13; default: bayer = 4'd5;
        endcase
    end
    wire [8:0] r_d = s0_r + (s0_dither ? bayer[3:1] : 3'd0);
    wire [8:0] g_d = s0_g + (s0_dither ? bayer[3:2] : 2'd0);
    wire [8:0] b_d = s0_b + (s0_dither ? bayer[3:1] : 3'd0);
    wire [4:0] r5 = r_d[8] ? 5'd31 : r_d[7:3];
    wire [5:0] g6 = g_d[8] ? 6'd63 : g_d[7:2];
    wire [4:0] b5 = b_d[8] ? 5'd31 : b_d[7:3];

    // ---------------------------------------------------------------- main FSM
    reg [ZAW-1:0] clr_i;
    always @(posedge clk) begin
        frame_begin <= 1'b0;
        underrun <= 1'b0;
        if (rst) begin
            state <= S_IDLE;
            frame_valid <= 1'b0;
            pending_frame <= 1'b0;
            n <= 6'd0;
            disp_done <= 6'd0;
            count <= {TW{1'b0}};
            clear_col <= 16'd0;
            s0_v <= 1'b0;
            col_we <= 1'b0;
            z_we <= 1'b0;
            m1_v <= 1'b0;
            m2_v <= 1'b0;
            recv_v <= 1'b0;
        end else begin
            // ---- scanout events
            if (frame_start) begin
                pending_frame <= 1'b1;
                disp_done <= 6'd0;
            end else if (strip_done) begin
                if (disp_done < NSTRIPS) disp_done <= disp_done + 6'd1;
                if (pending_frame || disp_done >= n) underrun <= frame_valid;
            end

            // ---- shading pipeline (runs every cycle)
            s0_v <= pix_v;
            s0_addr <= pix_addr;
            s0_x <= x[1:0];
            s0_y <= y[1:0];
            s0_z <= clamp16(P0);
            s0_r <= clamp8(P1);
            s0_g <= clamp8(P2);
            s0_b <= clamp8(P3);
            s0_zf <= flags[3:2];
            s0_zwrite <= flags[4];
            s0_dither <= flags[6];
            if (state != S_CLEAR) begin
                col_we <= s0_v && z_pass;
                col_waddr <= {bank, s0_addr};
                col_wdata <= {r5, g6, b5};
                z_we <= s0_v && z_pass && s0_zwrite;
                z_waddr <= s0_addr;
                z_wdata <= s0_z;
            end

            // ---- multiplier pipeline (used in S_START)
            m1_v <= (state == S_START) && (mop <= 4'd10);
            m1_tag <= mop;
            m1_a <= {6'd0, dy};
            m1_b <= mb;
            m2_v <= m1_v;
            m2_tag <= m1_tag;
            m2_p <= m1_a * m1_b;
            if (m2_v) begin
                case (m2_tag)
                    4'd0: Er0 <= st_sum;
                    4'd1: Er1 <= st_sum;
                    4'd2: Er2 <= st_sum;
                    4'd3, 4'd4: Pr0 <= st_sum[33:0];
                    4'd5, 4'd6: Pr1 <= st_sum[25:0];
                    4'd7, 4'd8: Pr2 <= st_sum[25:0];
                    default:    Pr3 <= st_sum[25:0];
                endcase
            end

            // ---- record fetch receive side
            recv_v <= (state == S_FETCH);
            recv_j <= fetch_j;

            case (state)
                S_IDLE: begin
                    if (pending_frame) state <= S_FBEGIN;
                    else if (strip_ok) begin
                        bank <= n[0];
                        y0 <= {n, {STRIP_LOG2{1'b0}}};
                        y1 <= {n, {STRIP_LOG2{1'b1}}};
                        clr_i <= {ZAW{1'b0}};
                        state <= S_CLEAR;
                    end
                end
                S_FBEGIN: begin
                    frame_begin <= 1'b1;  // the GPU top swaps front/back on this pulse
                    pending_frame <= frame_start;
                    state <= S_FWAIT;
                end
                S_FWAIT: state <= S_FLATCH;  // swap registers update at the end of this cycle
                S_FLATCH: begin
                    count <= front_count;
                    clear_col <= front_clear;
                    tri_base <= front_sel ? FRONT1 : {SW{1'b0}};
                    frame_valid <= 1'b1;
                    n <= 6'd0;
                    state <= S_IDLE;
                end
                S_CLEAR: begin
                    col_we <= 1'b1;
                    col_waddr <= {bank, clr_i};
                    col_wdata <= clear_col;
                    z_we <= 1'b1;
                    z_waddr <= clr_i;
                    z_wdata <= 16'hFFFF;
                    clr_i <= clr_i + 1'b1;
                    if (clr_i == STRIP_PIX - 1) begin
                        t <= {TW{1'b0}};
                        tri_slot <= tri_base;
                        state <= S_TRI;
                    end
                end
                S_TRI: begin
                    if (t == count) begin
                        clr_i <= {ZAW{1'b0}};
                        state <= S_DRAIN;
                    end else begin
                        fetch_j <= 2'd0;
                        state <= S_FETCH;
                    end
                end
                S_FETCH: begin  // record = 4 rows of 5 words, read in parallel
                    if (fetch_j != 2'd3) fetch_j <= fetch_j + 2'd1;
                    if (recv_v) begin
                        case (recv_j)
                            2'd0: begin  // words 0-4: bbox, flags, E00
                                ymin <= w_ymin;
                                ymax <= w_ymax;
                                flags <= rec_q0[35:28];
                                xmin <= rec_q1[11:0];
                                xmax <= rec_q1[23:12];
                                Er0 <= rec_q2;
                                Er1 <= rec_q3;
                                Er2 <= rec_q4;
                                if (w_ymax < y0 || w_ymin > y1) state <= S_NEXT;  // misses strip
                            end
                            2'd1: begin  // words 5-9: edge vectors, z plane
                                Bx0 <= rec_q0[16:0]; By0 <= rec_q0[33:17];
                                Bx1 <= rec_q1[16:0]; By1 <= rec_q1[33:17];
                                Bx2 <= rec_q2[16:0]; By2 <= rec_q2[33:17];
                                Pr0 <= rec_q3[33:0];
                                gx0 <= rec_q4[33:0];  // z plane keeps 34 bits
                            end
                            2'd2: begin  // words 10-14
                                gy0 <= rec_q0[33:0];
                                Pr1 <= rec_q1[25:0];
                                gx1 <= rec_q2[25:0];
                                gy1 <= rec_q3[25:0];
                                Pr2 <= rec_q4[25:0];
                            end
                            default: begin  // words 15-19
                                gx2 <= rec_q0[25:0];
                                gy2 <= rec_q1[25:0];
                                Pr3 <= rec_q2[25:0];
                                gx3 <= rec_q3[25:0];
                                gy3 <= rec_q4[25:0];
                                // first row of this triangle within the strip
                                dy <= (ymin < y0) ? (y0 - ymin) : 12'd0;
                                y  <= (ymin < y0) ? y0 : ymin;
                                r1 <= (ymax > y1) ? y1 : ymax;
                                mop <= 4'd0;
                                state <= S_START;
                            end
                        endcase
                    end
                end
                S_START: begin
                    if (mop != 4'd15) mop <= mop + 4'd1;
                    // ops issued at mop 0..10 retire two cycles later; done after mop 13
                    if (mop == 4'd13) begin
                        // E/P start the first row; Er/Pr move on to the next row's start,
                        // so a row change only copies (E/P inputs stay 2-way)
                        E0 <= Er0; E1 <= Er1; E2 <= Er2;
                        P0 <= Pr0; P1 <= Pr1; P2 <= Pr2; P3 <= Pr3;
                        Er0 <= Ern0; Er1 <= Ern1; Er2 <= Ern2;
                        Pr0 <= Prn0; Pr1 <= Prn1; Pr2 <= Prn2; Pr3 <= Prn3;
                        x <= xmin;
                        row_addr <= (y - y0) * RT_W + xmin;
                        pix_addr <= (y - y0) * RT_W + xmin;
                        seen_in <= 1'b0;
                        state <= S_WALK;
                    end
                end
                S_WALK: begin
                    if (in_tri) seen_in <= 1'b1;
                    if (row_end) begin
                        if (last_row) state <= S_NEXT;
                        else begin
                            y <= y + 12'd1;
                            x <= xmin;
                            Er0 <= Ern0; Er1 <= Ern1; Er2 <= Ern2;
                            E0 <= Er0;   E1 <= Er1;   E2 <= Er2;
                            Pr0 <= Prn0; Pr1 <= Prn1; Pr2 <= Prn2; Pr3 <= Prn3;
                            P0 <= Pr0;   P1 <= Pr1;   P2 <= Pr2;   P3 <= Pr3;
                            row_addr <= row_addr + RT_W;
                            pix_addr <= row_addr + RT_W;
                            seen_in <= 1'b0;
                        end
                    end else begin
                        x <= x + 12'd1;
                        pix_addr <= pix_addr + 1'b1;
                        E0 <= E0 - sBy0; E1 <= E1 - sBy1; E2 <= E2 - sBy2;
                        P0 <= P0 + gx0;  P1 <= P1 + gx1;  P2 <= P2 + gx2;  P3 <= P3 + gx3;
                    end
                end
                S_NEXT: begin
                    t <= t + 1'b1;
                    tri_slot <= tri_slot + 1'b1;
                    state <= S_TRI;
                end
                S_DRAIN: begin  // let the last pixels retire
                    clr_i <= clr_i + 1'b1;
                    if (clr_i == 3) begin
                        n <= n + 6'd1;
                        state <= S_IDLE;
                    end
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
`default_nettype wire
