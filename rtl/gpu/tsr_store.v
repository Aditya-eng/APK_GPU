// Triangle store: 2 x MAX_TRIS records of 20 words (36 bits). Word w of a record
// lives in memory w % 5 at row {slot, w / 5}, so the five memories are read in
// parallel (a record arrives in 4 clocks) and each memory is exactly one
// 512x36 block RAM for MAX_TRIS = 64 -- no block-RAM read multiplexers.
`default_nettype none
module tsr_store #(
    parameter MAX_TRIS = 64,
    parameter SW = $clog2(2 * MAX_TRIS),  // slot width
    parameter AW = SW + 2
) (
    input  wire          clk,
    input  wire          we,
    input  wire [SW-1:0] wslot,
    input  wire [4:0]    widx,   // word index 0..19
    input  wire [35:0]   wdata,
    input  wire          re,
    input  wire [AW-1:0] raddr,  // {slot, row 0..3}
    output wire [35:0]   q0, q1, q2, q3, q4
);
    wire [1:0] wrow = (widx >= 5'd15) ? 2'd3 : (widx >= 5'd10) ? 2'd2 : (widx >= 5'd5) ? 2'd1 : 2'd0;
    wire [2:0] wmem = widx - {wrow, 2'b00} - {3'd0, wrow};  // widx - 5*wrow
    wire [AW-1:0] waddr = {wslot, wrow};
    wire [35:0] q [0:4];
    genvar m;
    generate
        for (m = 0; m < 5; m = m + 1) begin : g_mem
            tsr_ram_sdp #(.W(36), .DEPTH(1 << AW)) u_ram (
                .wclk(clk), .we(we && wmem == m), .waddr(waddr), .wdata(wdata),
                .rclk(clk), .re(re), .raddr(raddr), .rdata(q[m]));
        end
    endgenerate
    assign q0 = q[0];
    assign q1 = q[1];
    assign q2 = q[2];
    assign q3 = q[3];
    assign q4 = q[4];
endmodule
`default_nettype wire
