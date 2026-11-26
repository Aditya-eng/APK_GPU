// Command processor (architecture.md section 6).
// Consumes 32-bit words from a ring in shared memory between RING_RPTR (owned
// here) and RING_WPTR (written by the host), decodes packets, holds render
// state, drives the setup engine, and blocks on END_FRAME until the GPU top
// has swapped the finished frame to the front.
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
    // setup engine
    output reg            su_start,
    output reg  [31:0]    v0xy, v0zc, v1xy, v1zc, v2xy, v2zc,
    output wire [7:0]     su_flags,
    output wire [31:0]    su_scx,
    output wire [31:0]    su_scy,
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
    reg [7:0]  r_flags;
    reg [15:0] r_clear;
    reg [27:0] r_scx, r_scy;
    assign su_flags = r_flags;
    assign su_scx = {4'd0, r_scx};
    assign su_scy = {4'd0, r_scy};
    assign clear_color = r_clear;

    localparam S_IDLE = 3'd0, S_READ = 3'd1, S_DATA = 3'd2, S_SETUP = 3'd3, S_FRAME = 3'd4;
    reg [2:0]  st;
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
        if (rst) begin
            st <= S_IDLE;
            rptr <= {MAW{1'b0}};
            r_flags <= 8'd0;
            r_clear <= 16'd0;
            r_scx <= (RT_W - 1) << 16;
            r_scy <= (RT_H - 1) << 16;
            fence <= 24'd0;
            remaining <= 8'd0;
            op <= 8'd0;
        end else begin
            case (st)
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
                                8'd0: r_flags <= mem_rdata[7:0];
                                8'd1: r_clear <= mem_rdata[15:0];
                                8'd2: r_scx <= {mem_rdata[27:16], 4'd0, mem_rdata[11:0]};
                                8'd3: r_scy <= {mem_rdata[27:16], 4'd0, mem_rdata[11:0]};
                                default: ;
                            endcase
                            reg_idx <= reg_idx + 8'd1;
                            st <= (remaining == 8'd1) ? S_IDLE : S_READ;
                        end else begin  // TRI vertex words
                            case (vi)
                                3'd0: v0xy <= mem_rdata;
                                3'd1: v0zc <= mem_rdata;
                                3'd2: v1xy <= mem_rdata;
                                3'd3: v1zc <= mem_rdata;
                                3'd4: v2xy <= mem_rdata;
                                default: v2zc <= mem_rdata;
                            endcase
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
