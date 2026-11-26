// Triangle setup engine (architecture.md section 4).
//
// Micro-sequenced datapath: one signed 18x18 multiply-accumulator (64-bit
// accumulator, optional <<17 / <<34 for the mod-2^38 chunked products) and one
// 54-bit iterative divider. Record words are written to the triangle store as
// soon as they are known, so the record never sits in flip-flops. Rejections
// (zero area, culling, empty bbox) happen before the first write.
// About 520 clocks per Gouraud triangle (8 divisions dominate).
`default_nettype none
module tsr_setup #(
    parameter RT_W = 320,
    parameter RT_H = 240,
    parameter SW = 7  // triangle-store slot width
) (
    input  wire           clk,
    input  wire           rst,
    input  wire           start,
    input  wire [31:0]    v0xy, v0zc, v1xy, v1zc, v2xy, v2zc,
    input  wire [7:0]     flags,
    input  wire [31:0]    scx,
    input  wire [31:0]    scy,
    input  wire [SW-1:0]  slot,
    output reg            busy,
    output reg            done,
    output reg            accepted,
    output reg            we,
    output reg  [SW-1:0]  wslot,
    output reg  [4:0]     widx,
    output reg  [35:0]    wdata
);
    // ------------------------------------------------------------------ inputs
    reg signed [15:0] X0, Y0, X1, Y1, X2, Y2;
    reg [15:0] Z0, Z1, Z2, C0, C1, C2;
    reg [7:0]  fl;
    reg [11:0] sx_lo, sx_hi, sy_lo, sy_hi;
    reg [SW-1:0] base;

    // ------------------------------------------------------------------ MAC unit
    localparam M_SET = 2'd0, M_ADD = 2'd1, M_SUB = 2'd2;
    reg               mac_v;
    reg  [1:0]        mac_mode;
    reg  [5:0]        mac_sh;
    reg signed [17:0] mac_a, mac_b;
    // 40 bits hold every result exactly (area/E00/nx/ny < 2^35) or modulo 2^38 (t).
    reg signed [39:0] acc;
    wire signed [35:0] prod = mac_a * mac_b;
    wire signed [39:0] prod_sh = {{4{prod[35]}}, prod} <<< mac_sh;
    wire               msub = (mac_mode == M_SUB);
    wire [39:0]        acc_in = (mac_mode == M_SET) ? 40'd0 : acc;
    wire [39:0]        acc_sum = acc_in + (msub ? ~prod_sh : prod_sh) + {39'd0, msub};  // one adder
    always @(posedge clk) if (mac_v) acc <= acc_sum;

    // ------------------------------------------------------------------ divider
    reg         div_start;
    reg  [53:0] div_num;
    reg  [33:0] div_den;
    wire        div_busy, div_done;
    wire [53:0] div_quo;
    tsr_divider #(.NW(54), .DW(34)) u_div (
        .clk(clk), .rst(rst), .start(div_start), .num(div_num), .den(div_den),
        .busy(div_busy), .done(div_done), .quo(div_quo));

    // ------------------------------------------------------------------ working registers
    reg signed [16:0] dx1, dy1, dx2, dy2;
    reg signed [34:0] area;
    reg signed [13:0] bxmin, bxmax, bymin, bymax;
    reg signed [16:0] Bx0, By0, Bx1, By1, Bx2, By2;
    reg               bias0, bias1, bias2;
    reg signed [17:0] cx, cy;
    reg signed [16:0] dp1, dp2;
    reg signed [35:0] nx, ny;
    reg [37:0]        qx, qy;
    reg [1:0]         e, a;
    reg [3:0]         sub;

    // bounding box of the input vertices (order-independent, so valid after a swap)
    // three comparisons per axis give both min and max
    wire xl01 = X0 < X1, xl02 = X0 < X2, xl12 = X1 < X2;
    wire yl01 = Y0 < Y1, yl02 = Y0 < Y2, yl12 = Y1 < Y2;
    wire signed [15:0] minx = xl01 ? (xl02 ? X0 : X2) : (xl12 ? X1 : X2);
    wire signed [15:0] maxx = xl01 ? (xl12 ? X2 : X1) : (xl02 ? X2 : X0);
    wire signed [15:0] miny = yl01 ? (yl02 ? Y0 : Y2) : (yl12 ? Y1 : Y2);
    wire signed [15:0] maxy = yl01 ? (yl12 ? Y2 : Y1) : (yl02 ? Y2 : Y0);
    wire signed [16:0] minx7 = minx + 17'sd7, maxx8 = maxx - 17'sd8;
    wire signed [16:0] miny7 = miny + 17'sd7, maxy8 = maxy - 17'sd8;
    wire signed [13:0] px_lo = minx7 >>> 4, px_hi = maxx8 >>> 4;
    wire signed [13:0] py_lo = miny7 >>> 4, py_hi = maxy8 >>> 4;
    wire signed [13:0] s_xlo = {2'b00, sx_lo}, s_xhi = {2'b00, sx_hi};
    wire signed [13:0] s_ylo = {2'b00, sy_lo}, s_yhi = {2'b00, sy_hi};
    wire signed [13:0] rt_x = RT_W - 1, rt_y = RT_H - 1;

    // per-attribute vertex values: a=0 z, 1 r8, 2 g8, 3 b8
    function [15:0] attr(input [1:0] sel, input [15:0] z, input [15:0] c);
        case (sel)
            2'd0: attr = z;
            2'd1: attr = {8'd0, c[15:11], c[15:13]};
            2'd2: attr = {8'd0, c[10:5], c[10:9]};
            default: attr = {8'd0, c[4:0], c[4:2]};
        endcase
    endfunction
    wire [15:0] pa0 = attr(a, Z0, C0), pa1 = attr(a, Z1, C1), pa2 = attr(a, Z2, C2);

    // edge e: start vertex and edge vector
    wire signed [15:0] xa = (e == 2'd0) ? X0 : (e == 2'd1) ? X1 : X2;
    wire signed [15:0] ya = (e == 2'd0) ? Y0 : (e == 2'd1) ? Y1 : Y2;
    wire signed [16:0] Bxe = (e == 2'd0) ? Bx0 : (e == 2'd1) ? Bx1 : Bx2;
    wire signed [16:0] Bye = (e == 2'd0) ? By0 : (e == 2'd1) ? By1 : By2;
    wire               biase = (e == 2'd0) ? bias0 : (e == 2'd1) ? bias1 : bias2;
    wire signed [17:0] cy_ya = cy - ya, cx_xa = cx - xa;  // with e == 0 these are oy, ox

    function tl(input signed [16:0] bx, input signed [16:0] by);  // top-left edge
        tl = (by < 0) || (by == 0 && bx > 0);
    endfunction

    // ------------------------------------------------------------------ sequencer
    localparam ST_IDLE = 4'd0, ST_DELTA = 4'd1, ST_AREA = 4'd2, ST_CULL = 4'd3, ST_BBOX = 4'd4,
               ST_EDGES = 4'd5, ST_E00 = 4'd6, ST_ATTR = 4'd7, ST_DIVX = 4'd8, ST_DIVY = 4'd9,
               ST_P00 = 4'd10, ST_REJECT = 4'd11, ST_FINISH = 4'd12;
    reg [3:0] st;

    task issue(input signed [17:0] ta, input signed [17:0] tb, input [1:0] mode, input [5:0] sh);
        begin
            mac_v <= 1'b1; mac_a <= ta; mac_b <= tb; mac_mode <= mode; mac_sh <= sh;
        end
    endtask
    task write(input [4:0] idx, input [35:0] value);
        begin
            we <= 1'b1; wslot <= base; widx <= idx; wdata <= value;
        end
    endtask

    wire [33:0] p0_16 = {2'b00, pa0, 16'd0};
    wire [35:0] nsel = (st == ST_DIVX) ? ny : nx;           // one negator for |nx|, |ny|
    wire [33:0] nmag = nsel[35] ? -nsel[33:0] : nsel[33:0];
    wire [37:0] qneg = 38'd0 - div_quo[37:0];

    always @(posedge clk) begin
        mac_v <= 1'b0;
        we <= 1'b0;
        done <= 1'b0;
        div_start <= 1'b0;
        if (rst) begin
            st <= ST_IDLE;
            busy <= 1'b0;
            accepted <= 1'b0;
        end else begin
            case (st)
                ST_IDLE: if (start) begin
                    X0 <= v0xy[15:0]; Y0 <= v0xy[31:16]; Z0 <= v0zc[31:16]; C0 <= v0zc[15:0];
                    X1 <= v1xy[15:0]; Y1 <= v1xy[31:16]; Z1 <= v1zc[31:16]; C1 <= v1zc[15:0];
                    X2 <= v2xy[15:0]; Y2 <= v2xy[31:16]; Z2 <= v2zc[31:16]; C2 <= v2zc[15:0];
                    fl <= flags;
                    sx_lo <= scx[11:0]; sx_hi <= scx[27:16];
                    sy_lo <= scy[11:0]; sy_hi <= scy[27:16];
                    base <= slot;
                    busy <= 1'b1;
                    sub <= 4'd0;
                    st <= ST_DELTA;
                end
                ST_DELTA: begin
                    dx1 <= X1 - X0; dy1 <= Y1 - Y0;
                    dx2 <= X2 - X0; dy2 <= Y2 - Y0;
                    st <= ST_AREA;
                end
                ST_AREA: begin
                    sub <= sub + 4'd1;
                    case (sub)
                        4'd0: issue(dx1, dy2, M_SET, 6'd0);
                        4'd1: issue(dx2, dy1, M_SUB, 6'd0);
                        4'd3: begin area <= acc[34:0]; sub <= 4'd0; st <= ST_CULL; end
                        default: ;
                    endcase
                end
                ST_CULL: begin
                    if (area == 0 || (fl[0] && area > 0) || (fl[1] && area < 0)) st <= ST_REJECT;
                    else begin
                        if (area < 0) begin
                            X1 <= X2; Y1 <= Y2; Z1 <= Z2; C1 <= C2;
                            X2 <= X1; Y2 <= Y1; Z2 <= Z1; C2 <= C1;
                            dx1 <= dx2; dy1 <= dy2; dx2 <= dx1; dy2 <= dy1;
                            area <= -area;
                        end
                        st <= ST_BBOX;
                    end
                end
                ST_BBOX: begin
                    bxmin <= (px_lo > s_xlo) ? px_lo : s_xlo;
                    bymin <= (py_lo > s_ylo) ? py_lo : s_ylo;
                    bxmax <= (px_hi < s_xhi) ? ((px_hi < rt_x) ? px_hi : rt_x) : ((s_xhi < rt_x) ? s_xhi : rt_x);
                    bymax <= (py_hi < s_yhi) ? ((py_hi < rt_y) ? py_hi : rt_y) : ((s_yhi < rt_y) ? s_yhi : rt_y);
                    st <= ST_EDGES;
                end
                ST_EDGES: begin
                    if (bxmin > bxmax || bymin > bymax) st <= ST_REJECT;
                    else begin
                        cx <= {2'b00, bxmin[11:0], 4'b1000};
                        cy <= {2'b00, bymin[11:0], 4'b1000};
                        Bx0 <= dx1;       By0 <= dy1;
                        Bx1 <= dx2 - dx1; By1 <= dy2 - dy1;
                        Bx2 <= -dx2;      By2 <= -dy2;
                        bias0 <= ~tl(dx1, dy1);
                        bias1 <= ~tl(dx2 - dx1, dy2 - dy1);
                        bias2 <= ~tl(-dx2, -dy2);
                        write(5'd0, {fl, 4'd0, bymax[11:0], bymin[11:0]});
                        e <= 2'd0;
                        sub <= 4'd0;
                        st <= ST_E00;
                    end
                end
                ST_E00: begin  // E00[e] = (cy-ya)*Bx - (cx-xa)*By - bias  (bias as a MAC op)
                    sub <= sub + 4'd1;
                    case (sub)
                        4'd0: begin
                            issue(cy_ya, {Bxe[16], Bxe}, M_SET, 6'd0);
                            if (e == 2'd0) write(5'd1, {12'd0, bxmax[11:0], bxmin[11:0]});
                        end
                        4'd1: issue(cx_xa, {Bye[16], Bye}, M_SUB, 6'd0);
                        4'd2: begin
                            issue({17'd0, biase}, 18'sd1, M_SUB, 6'd0);
                            write(5'd5 + e, {2'b00, Bye, Bxe});
                        end
                        4'd4: begin
                            write(5'd2 + e, acc[35:0]);
                            sub <= 4'd0;
                            if (e == 2'd2) begin a <= 2'd0; e <= 2'd0; st <= ST_ATTR; end  // e = 0: ox, oy
                            else e <= e + 2'd1;
                        end
                        default: ;
                    endcase
                end
                ST_ATTR: begin
                    sub <= sub + 4'd1;
                    if (a != 2'd0 && !fl[5]) begin  // flat colour: provoking vertex v0
                        case (sub)
                            4'd0: write(5'd8 + 5'd3 * a, {2'b00, p0_16});
                            4'd1: write(5'd9 + 5'd3 * a, 36'd0);
                            default: begin
                                write(5'd10 + 5'd3 * a, 36'd0);
                                sub <= 4'd0;
                                if (a == 2'd3) st <= ST_FINISH;
                                else a <= a + 2'd1;
                            end
                        endcase
                    end else begin
                        case (sub)
                            4'd0: begin dp1 <= pa1 - pa0; dp2 <= pa2 - pa0; end
                            4'd1: issue({dp1[16], dp1}, {dy2[16], dy2}, M_SET, 6'd0);
                            4'd2: issue({dp2[16], dp2}, {dy1[16], dy1}, M_SUB, 6'd0);
                            4'd4: begin
                                nx <= acc[35:0];
                                issue({dp2[16], dp2}, {dx1[16], dx1}, M_SET, 6'd0);
                            end
                            4'd5: issue({dp1[16], dp1}, {dx2[16], dx2}, M_SUB, 6'd0);
                            4'd7: begin
                                ny <= acc[35:0];
                                div_num <= {nmag, 20'd0};
                                div_den <= area[33:0];
                                div_start <= 1'b1;
                                sub <= 4'd0;
                                st <= ST_DIVX;
                            end
                            default: ;
                        endcase
                    end
                end
                ST_DIVX: if (div_done) begin
                    qx <= nx[35] ? qneg : div_quo[37:0];
                    div_num <= {nmag, 20'd0};
                    div_start <= 1'b1;
                    st <= ST_DIVY;
                end
                ST_DIVY: if (div_done) begin
                    qy <= ny[35] ? qneg : div_quo[37:0];
                    sub <= 4'd0;
                    st <= ST_P00;
                end
                ST_P00: begin  // t = qx*ox + qy*oy (mod 2^38) from 17/17/4-bit chunks
                    sub <= sub + 4'd1;
                    case (sub)
                        4'd0: issue({1'b0, qx[16:0]}, cx_xa, M_SET, 6'd0);   // cx - x0
                        4'd1: issue({1'b0, qx[33:17]}, cx_xa, M_ADD, 6'd17);
                        4'd2: issue({14'd0, qx[37:34]}, cx_xa, M_ADD, 6'd34);
                        4'd3: issue({1'b0, qy[16:0]}, cy_ya, M_ADD, 6'd0);   // cy - y0
                        4'd4: issue({1'b0, qy[33:17]}, cy_ya, M_ADD, 6'd17);
                        4'd5: issue({14'd0, qy[37:34]}, cy_ya, M_ADD, 6'd34);
                        4'd7: write(5'd8 + 5'd3 * a, {2'b00, p0_16 + acc[37:4]});
                        4'd8: write(5'd9 + 5'd3 * a, {2'b00, qx[33:0]});
                        4'd9: begin
                            write(5'd10 + 5'd3 * a, {2'b00, qy[33:0]});
                            sub <= 4'd0;
                            if (a == 2'd3) st <= ST_FINISH;
                            else begin a <= a + 2'd1; st <= ST_ATTR; end
                        end
                        default: ;
                    endcase
                end
                ST_REJECT: begin
                    done <= 1'b1; accepted <= 1'b0; busy <= 1'b0; st <= ST_IDLE;
                end
                ST_FINISH: begin
                    done <= 1'b1; accepted <= 1'b1; busy <= 1'b0; st <= ST_IDLE;
                end
                default: st <= ST_IDLE;
            endcase
        end
    end
endmodule
`default_nettype wire
