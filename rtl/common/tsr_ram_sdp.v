// Simple dual-port RAM: one write port, one registered read port, independent
// clocks. Written so Yosys (Gowin SDPB / Xilinx RAMB) and vendor tools infer
// block RAM. Read latency is one rclk cycle. Contents start at zero (or INIT).
`default_nettype none
module tsr_ram_sdp #(
    parameter W     = 16,
    parameter DEPTH = 1024,
    parameter AW    = $clog2(DEPTH),
    parameter INIT  = ""
) (
    input  wire          wclk,
    input  wire          we,
    input  wire [AW-1:0] waddr,
    input  wire [W-1:0]  wdata,
    input  wire          rclk,
    input  wire          re,
    input  wire [AW-1:0] raddr,
    output reg  [W-1:0]  rdata
);
    reg [W-1:0] mem [0:DEPTH-1];
    integer i;
    initial begin
        rdata = {W{1'b0}};
        if (INIT != "") $readmemh(INIT, mem);
        else for (i = 0; i < DEPTH; i = i + 1) mem[i] = {W{1'b0}};
    end
    always @(posedge wclk) if (we) mem[waddr] <= wdata;
    always @(posedge rclk) if (re) rdata <= mem[raddr];
endmodule
`default_nettype wire
