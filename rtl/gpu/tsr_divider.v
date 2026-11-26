// Iterative unsigned restoring divider: quo = num / den, one quotient bit per
// clock (NW cycles). den must be non-zero (the setup engine guarantees it).
`default_nettype none
module tsr_divider #(
    parameter NW = 54,  // dividend / quotient width
    parameter DW = 34   // divisor width
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          start,
    input  wire [NW-1:0] num,
    input  wire [DW-1:0] den,
    output reg           busy,
    output reg           done,
    output reg  [NW-1:0] quo
);
    reg [DW:0]   rem;
    reg [NW-1:0] q;
    reg [DW-1:0] d;
    reg [6:0]    cnt;
    wire [DW+1:0] trial = {rem, q[NW-1]};
    wire [DW+2:0] tdiff = {1'b0, trial} - {3'b000, d};  // one subtractor: borrow = compare
    wire          ge = ~tdiff[DW+2];
    wire [DW+1:0] diff = tdiff[DW+1:0];

    always @(posedge clk) begin
        done <= 1'b0;
        if (rst) begin
            busy <= 1'b0;
        end else if (start) begin
            rem <= {(DW + 1){1'b0}};
            q <= num;
            d <= den;
            cnt <= NW[6:0];
            busy <= 1'b1;
        end else if (busy) begin
            rem <= ge ? diff[DW:0] : trial[DW:0];
            q <= {q[NW-2:0], ge};
            cnt <= cnt - 7'd1;
            if (cnt == 7'd1) begin
                busy <= 1'b0;
                done <= 1'b1;
                quo <= {q[NW-2:0], ge};
            end
        end
    end
endmodule
`default_nettype wire
