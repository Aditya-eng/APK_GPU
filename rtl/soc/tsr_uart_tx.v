// 8N1 UART transmitter. DIV = clock frequency / baud rate.
`default_nettype none
module tsr_uart_tx #(
    parameter DIV = 219  // 25.2 MHz / 115200
) (
    input  wire       clk,
    input  wire       rst,
    input  wire       send,
    input  wire [7:0] data,
    output reg        tx,
    output wire       busy
);
    reg [9:0]  shift;  // {stop, data[7:0], start}, sent LSB first
    reg [3:0]  bits;
    reg [15:0] cnt;
    assign busy = (bits != 4'd0) || send;
    always @(posedge clk) begin
        if (rst) begin
            tx <= 1'b1;
            bits <= 4'd0;
            cnt <= 16'd0;
        end else if (bits == 4'd0) begin
            tx <= 1'b1;
            if (send) begin
                shift <= {1'b1, data, 1'b0};
                bits <= 4'd10;
                cnt <= 16'd0;
            end
        end else begin
            tx <= shift[0];
            if (cnt == DIV - 1) begin
                cnt <= 16'd0;
                shift <= {1'b1, shift[9:1]};
                bits <= bits - 4'd1;
            end else begin
                cnt <= cnt + 16'd1;
            end
        end
    end
endmodule
`default_nettype wire
