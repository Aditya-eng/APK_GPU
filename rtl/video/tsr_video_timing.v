// Video timing generator. Defaults: VESA 640x480@60 (800x525, 25.175 MHz;
// Tessera runs it at 25.2 MHz). Counters reset to the first line of vertical
// blanking so the GPU gets a full blanking period to render strip 0 and 1
// before the first visible line.
`default_nettype none
module tsr_video_timing #(
    parameter H_ACTIVE = 640, parameter H_FP = 16, parameter H_SYNC = 96, parameter H_BP = 48,
    parameter V_ACTIVE = 480, parameter V_FP = 10, parameter V_SYNC = 2,  parameter V_BP = 33,
    parameter H_POL = 0,  // sync pulse level (0 = negative)
    parameter V_POL = 0
) (
    input  wire        clk,
    input  wire        rst,
    output reg  [11:0] h,
    output reg  [11:0] v,
    output wire        de,
    output wire        hs,
    output wire        vs
);
    localparam H_TOTAL = H_ACTIVE + H_FP + H_SYNC + H_BP;
    localparam V_TOTAL = V_ACTIVE + V_FP + V_SYNC + V_BP;

    always @(posedge clk) begin
        if (rst) begin
            h <= 12'd0;
            v <= V_ACTIVE;
        end else if (h == H_TOTAL - 1) begin
            h <= 12'd0;
            v <= (v == V_TOTAL - 1) ? 12'd0 : v + 12'd1;
        end else begin
            h <= h + 12'd1;
        end
    end

    assign de = (h < H_ACTIVE) && (v < V_ACTIVE);
    wire hs_on = (h >= H_ACTIVE + H_FP) && (h < H_ACTIVE + H_FP + H_SYNC);
    wire vs_on = (v >= V_ACTIVE + V_FP) && (v < V_ACTIVE + V_FP + V_SYNC);
    assign hs = hs_on ? H_POL[0] : ~H_POL[0];
    assign vs = vs_on ? V_POL[0] : ~V_POL[0];
endmodule
`default_nettype wire
