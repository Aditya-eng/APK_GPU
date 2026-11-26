// Dual-port RAM: port A read/write, port B read-only, independent clocks,
// one-cycle registered reads. Infers Gowin DPB / Xilinx RAMB TDP.
`default_nettype none
module tsr_ram_dp #(
    parameter W     = 8,
    parameter DEPTH = 2048,
    parameter AW    = $clog2(DEPTH),
    parameter INIT  = ""
) (
    input  wire          clka,
    input  wire          ena,
    input  wire          wea,
    input  wire [AW-1:0] addra,
    input  wire [W-1:0]  dina,
    output reg  [W-1:0]  douta,
    input  wire          clkb,
    input  wire          enb,
    input  wire [AW-1:0] addrb,
    output reg  [W-1:0]  doutb
);
    reg [W-1:0] mem [0:DEPTH-1];
    integer i;
    initial begin
        douta = {W{1'b0}};
        doutb = {W{1'b0}};
        if (INIT != "") $readmemh(INIT, mem);
        else for (i = 0; i < DEPTH; i = i + 1) mem[i] = {W{1'b0}};
    end
    // "no change" on port A: a write does not update douta. Read-first semantics
    // would not map to Gowin BSRAM (Yosys falls back to ~3.8k LUTs of LUT-RAM).
    always @(posedge clka)
        if (ena) begin
            if (wea) mem[addra] <= dina;
            else douta <= mem[addra];
        end
    always @(posedge clkb)
        if (enb) doutb <= mem[addrb];
endmodule
`default_nettype wire
