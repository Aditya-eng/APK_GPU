// Command processor (architecture.md section 6).
// Consumes 32-bit words from a ring in shared memory between RING_RPTR (owned
// here) and RING_WPTR (written by the host) and decodes packets. Render state
// and TRI vertex words are written straight into the SPU register file
// (r0..r5 vertex words, r6 flags, r7/r8 scissor with the high bounds clamped to
// the render target); the clear colour stays here. END_FRAME blocks until the
// GPU top has swapped the finished frame to the front.
`default_nettype none
module tsr_cmdproc #(
    parameter RT_W = 320,
    parameter RT_H = 240,
    parameter MAW = 16  // ring memory word-address width
) (
    input  wire           clk,
    input  wire           rst,
    input  wire           enable,
    input  wire [MAW-1:0] ring_base,
    input  wire [MAW-1:0] ring_mask,
    input  wire [MAW-1:0] wptr,
    output reg  [MAW-1:0] rptr,
    output wire [MAW-1:0] mem_raddr,
    output wire           mem_re,
    input  wire [31:0]    mem_rdata,
    // SPU register writes and control
    output reg            rf_we,
    output reg  [4:0]     rf_waddr,
    output reg  [31:0]    rf_wdata,
    output reg            su_start,
    input  wire           su_done,
    input  wire           su_accepted,
    output reg            tri_accepted,  // pulse: setup produced a record
    // frame handshake with the GPU top
    output reg            end_frame,     // pulse: back frame complete
    output wire [15:0]    clear_color,
    input  wire           back_ready,    // high until the back frame has been swapped
    output reg  [23:0]    fence,
    output wire           busy
);
    reg [15:0] r_clear;
    assign clear_color = r_clear;

    // scissor word as stored for the SPU: {min(hi, limit), 4'b0, lo}
    function [31:0] scissor(input [31:0] v, input [11:0] limit);
        scissor = {4'd0, (v[27:16] > limit) ? limit : v[27:16], 4'd0, v[11:0]};
    endfunction
    localparam [11:0] XLIM = RT_W - 1, YLIM = RT_H - 1;

    localparam S_IDLE = 3'd0, S_READ = 3'd1, S_DATA = 3'd2, S_SETUP = 3'd3, S_FRAME = 3'd4,
               S_INIT = 3'd5;
    reg [2:0]  st;
    reg [1:0]  init_i;
    reg [7:0]  op;
    reg [7:0]  reg_idx;
    reg [7:0]  remaining;  // payload words still to read
    reg [2:0]  vi;         // vertex word index for TRI

    wire have_word = (rptr != wptr) && enable;
    assign mem_raddr = ring_base + rptr;
    assign mem_re = (st == S_IDLE || st == S_READ) && have_word;
    assign busy = (st != S_IDLE) || have_word;

    always @(posedge clk) begin
        su_start <= 1'b0;
        tri_accepted <= 1'b0;
        end_frame <= 1'b0;
        rf_we <= 1'b0;
        if (rst) begin
            st <= S_INIT;
            init_i <= 2'd0;
            rptr <= {MAW{1'b0}};
            r_clear <= 16'd0;
            fence <= 24'd0;
            remaining <= 8'd0;
            op <= 8'd0;
        end else begin
            case (st)
                S_INIT: begin  // reset render state: flags 0, full-target scissor
                    rf_we <= 1'b1;
                    rf_waddr <= 5'd6 + init_i;
                    case (init_i)
                        2'd0: rf_wdata <= 32'd0;
                        2'd1: rf_wdata <= {4'd0, XLIM, 16'd0};
                        default: rf_wdata <= {4'd0, YLIM, 16'd0};
                    endcase
                    init_i <= init_i + 2'd1;
                    if (init_i == 2'd2) st <= S_IDLE;
                end
                S_IDLE, S_READ: begin
                    // issue a read of the next word (header or payload)
                    if (have_word) begin
                        st <= S_DATA;
                        rptr <= (rptr + 1'b1) & ring_mask;
                    end else if (st == S_IDLE && remaining != 0) begin
                        st <= S_READ;  // mid-packet: wait for the host to write more
                    end
                end
                S_DATA: begin
                    if (remaining == 0) begin  // header word
                        op <= mem_rdata[31:24];
                        case (mem_rdata[31:24])
                            8'h01: begin  // SET_REG
                                reg_idx <= mem_rdata[7:0];
                                remaining <= mem_rdata[15:8];
                                st <= (mem_rdata[15:8] != 0) ? S_READ : S_IDLE;
                            end
                            8'h02: begin  // TRI
                                remaining <= 8'd6;
                                vi <= 3'd0;
                                st <= S_READ;
                            end
                            8'h03: begin  // END_FRAME
                                end_frame <= 1'b1;
                                st <= S_FRAME;
                            end
                            8'h04: begin  // FENCE
                                fence <= mem_rdata[23:0];
                                st <= S_IDLE;
                            end
                            default: st <= S_IDLE;  // NOP / unknown
                        endcase
                    end else begin  // payload word
                        remaining <= remaining - 8'd1;
                        if (op == 8'h01) begin
                            case (reg_idx)
                                8'd0: begin rf_we <= 1'b1; rf_waddr <= 5'd6; rf_wdata <= {24'd0, mem_rdata[7:0]}; end
                                8'd1: r_clear <= mem_rdata[15:0];
                                8'd2: begin rf_we <= 1'b1; rf_waddr <= 5'd7; rf_wdata <= scissor(mem_rdata, XLIM); end
                                8'd3: begin rf_we <= 1'b1; rf_waddr <= 5'd8; rf_wdata <= scissor(mem_rdata, YLIM); end
                                default: ;
                            endcase
                            reg_idx <= reg_idx + 8'd1;
                            st <= (remaining == 8'd1) ? S_IDLE : S_READ;
                        end else begin  // TRI vertex words -> SPU r0..r5
                            rf_we <= 1'b1;
                            rf_waddr <= {2'd0, vi};
                            rf_wdata <= mem_rdata;
                            vi <= vi + 3'd1;
                            if (remaining == 8'd1) begin
                                su_start <= 1'b1;
                                st <= S_SETUP;
                            end else st <= S_READ;
                        end
                    end
                end
                S_SETUP: if (su_done) begin
                    tri_accepted <= su_accepted;
                    st <= S_IDLE;
                end
                S_FRAME: begin
                    // end_frame was pulsed when entering; wait for the swap at vblank
                    if (!back_ready && !end_frame) st <= S_IDLE;
                end
                default: st <= S_IDLE;
            endcase
        end
    end
endmodule
`default_nettype wire
