// Clock-domain-crossing helpers.
`default_nettype none

// One-cycle pulse in the source domain -> one-cycle pulse in the destination
// domain. Toggle + 2-flop synchroniser + edge detect. Pulses must be spaced
// at least ~3 destination cycles apart (Tessera's events are thousands apart).
module tsr_sync_pulse (
    input  wire src_clk,
    input  wire src_rst,
    input  wire src_pulse,
    input  wire dst_clk,
    input  wire dst_rst,
    output wire dst_pulse
);
    reg tog = 1'b0;
    always @(posedge src_clk)
        if (src_rst) tog <= 1'b0;
        else if (src_pulse) tog <= ~tog;

    (* ASYNC_REG = "TRUE" *) reg [2:0] s = 3'b000;
    always @(posedge dst_clk)
        if (dst_rst) s <= 3'b000;
        else s <= {s[1:0], tog};
    assign dst_pulse = s[2] ^ s[1];
endmodule

// Plain 2-flop synchroniser for slow or quasi-static levels.
module tsr_sync_bit #(
    parameter W = 1
) (
    input  wire         clk,
    input  wire [W-1:0] d,
    output wire [W-1:0] q
);
    (* ASYNC_REG = "TRUE" *) reg [W-1:0] s0 = {W{1'b0}}, s1 = {W{1'b0}};
    always @(posedge clk) begin
        s0 <= d;
        s1 <= s0;
    end
    assign q = s1;
endmodule

`default_nettype wire
