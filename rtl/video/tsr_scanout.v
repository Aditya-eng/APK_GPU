// Strip scanout. Reads the ping-pong colour strip buffers (RGB565) with
// 2^SCALE_LOG2 pixel replication and produces aligned RGB888 + syncs.
// Emits two events (one clk cycle each, pixel domain):
//   strip_done  - the last display line of a strip has been fetched; the buffer
//                 holding it may now be reused by the rasterizer
//   frame_start - first line of vertical blanking
`default_nettype none
module tsr_scanout #(
    parameter RT_W = 320,
    parameter RT_H = 240,
    parameter STRIP_LOG2 = 3,
    parameter SCALE_LOG2 = 1,
    parameter H_ACTIVE = 640, parameter H_FP = 16, parameter H_SYNC = 96, parameter H_BP = 48,
    parameter V_ACTIVE = 480, parameter V_FP = 10, parameter V_SYNC = 2,  parameter V_BP = 33,
    parameter H_POL = 0, parameter V_POL = 0,
    parameter STRIP_PIX = RT_W << STRIP_LOG2,
    parameter AW = $clog2(2 * STRIP_PIX)
) (
    input  wire          clk,
    input  wire          rst,
    output wire [AW-1:0] buf_raddr,
    output wire          buf_re,
    input  wire [15:0]   buf_rdata,
    output reg  [7:0]    r,
    output reg  [7:0]    g,
    output reg  [7:0]    b,
    output reg           de,
    output reg           hs,
    output reg           vs,
    output reg           strip_done,
    output reg           frame_start
);
    wire [11:0] h, v;
    wire de0, hs0, vs0;
    tsr_video_timing #(
        .H_ACTIVE(H_ACTIVE), .H_FP(H_FP), .H_SYNC(H_SYNC), .H_BP(H_BP),
        .V_ACTIVE(V_ACTIVE), .V_FP(V_FP), .V_SYNC(V_SYNC), .V_BP(V_BP),
        .H_POL(H_POL), .V_POL(V_POL)
    ) u_timing (
        .clk(clk), .rst(rst), .h(h), .v(v), .de(de0), .hs(hs0), .vs(vs0)
    );

    // ---------------------------------------------------------------- stage 0: address
    wire [11:0] fx = h >> SCALE_LOG2;
    wire [11:0] fy = v >> SCALE_LOG2;
    wire [STRIP_LOG2-1:0] row = fy[STRIP_LOG2-1:0];
    wire        bufsel = fy[STRIP_LOG2];
    localparam [AW-1:0] BUF1_BASE = STRIP_PIX;
    wire [AW-1:0] row_base = row * RT_W;
    wire [AW-1:0] fx_a = fx;  // zero-extend / truncate to the address width
    assign buf_raddr = (bufsel ? BUF1_BASE : {AW{1'b0}}) + row_base + fx_a;
    assign buf_re = de0;

    localparam LINE_LSBS = STRIP_LOG2 + SCALE_LOG2;
    wire last_line_of_strip = (v < V_ACTIVE) && (&v[LINE_LSBS-1:0]);

    // ---------------------------------------------------------------- stage 1/2
    reg de1, hs1, vs1;
    always @(posedge clk) begin
        if (rst) begin
            de1 <= 1'b0; hs1 <= ~H_POL[0]; vs1 <= ~V_POL[0];
            de <= 1'b0;  hs <= ~H_POL[0];  vs <= ~V_POL[0];
            r <= 8'd0; g <= 8'd0; b <= 8'd0;
            strip_done <= 1'b0;
            frame_start <= 1'b0;
        end else begin
            de1 <= de0; hs1 <= hs0; vs1 <= vs0;
            de <= de1;  hs <= hs1;  vs <= vs1;
            r <= de1 ? {buf_rdata[15:11], buf_rdata[15:13]} : 8'd0;
            g <= de1 ? {buf_rdata[10:5],  buf_rdata[10:9]}  : 8'd0;
            b <= de1 ? {buf_rdata[4:0],   buf_rdata[4:2]}   : 8'd0;
            strip_done  <= last_line_of_strip && (h == H_ACTIVE);
            frame_start <= (v == V_ACTIVE) && (h == 12'd0);
        end
    end
endmodule
`default_nettype wire
