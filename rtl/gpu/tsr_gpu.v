// Tessera GPU top: MMIO registers, command processor, setup engine, double-
// buffered triangle store, strip rasterizer, colour strip buffers, scanout and
// TMDS encoders. Two clocks: clk_core (everything up to the strip buffers) and
// clk_pix (scanout + TMDS). They may be the same net.
`default_nettype none
module tsr_gpu #(
    parameter RT_W = 320,
    parameter RT_H = 240,
    parameter STRIP_LOG2 = 3,
    parameter SCALE_LOG2 = 1,
    parameter MAX_TRIS = 64,
    parameter MAW = 16,
    parameter STRIP_PIX = RT_W << STRIP_LOG2,
    parameter CAW = $clog2(2 * STRIP_PIX),
    parameter RAW = $clog2(2 * MAX_TRIS * 20),
    parameter TW = $clog2(MAX_TRIS + 1)
) (
    input  wire           clk_core,
    input  wire           rst_core,
    input  wire           clk_pix,
    input  wire           rst_pix,
    // MMIO (core domain): read data valid the cycle after mmio_valid
    input  wire           mmio_valid,
    input  wire           mmio_we,
    input  wire [5:0]     mmio_addr,   // word offset
    input  wire [31:0]    mmio_wdata,
    output reg  [31:0]    mmio_rdata,
    // ring memory read port (core domain, 1-cycle latency)
    output wire [MAW-1:0] ring_raddr,
    output wire           ring_re,
    input  wire [31:0]    ring_rdata,
    // video (pixel domain)
    output wire [9:0]     tmds0,  // blue + syncs
    output wire [9:0]     tmds1,  // green
    output wire [9:0]     tmds2,  // red
    output wire           vsync_pix
);
    // ------------------------------------------------------------------ MMIO registers
    reg [MAW-1:0] ring_base, ring_mask, wptr;
    reg           cp_enable;
    wire [MAW-1:0] rptr;
    wire [23:0]   fence;
    reg  [31:0]   vblank_count, swap_count, underrun_count;
    reg           overflow;

    // ------------------------------------------------------------------ frame state
    reg           front_sel;    // which half of the triangle store is displayed
    reg [TW-1:0]  front_count, back_count;
    reg [15:0]    front_clear, back_clear;
    reg           back_ready;
    reg [RAW-1:0] back_wptr;    // record address for the next accepted triangle
    localparam [RAW-1:0] HALF = MAX_TRIS * 20;

    wire cp_busy, raster_busy, frame_begin, underrun, end_frame, tri_accepted;
    wire [15:0] cp_clear;
    wire back_full = (back_count == MAX_TRIS);

    always @(posedge clk_core) begin
        if (rst_core) begin
            ring_base <= {MAW{1'b0}};
            ring_mask <= {MAW{1'b0}};
            wptr <= {MAW{1'b0}};
            cp_enable <= 1'b0;
            mmio_rdata <= 32'd0;
        end else begin
            if (mmio_valid && mmio_we) begin
                case (mmio_addr)
                    6'h02: ring_base <= mmio_wdata[MAW-1:0];
                    6'h03: ring_mask <= mmio_wdata[MAW-1:0];
                    6'h04: wptr <= mmio_wdata[MAW-1:0];
                    6'h06: cp_enable <= mmio_wdata[0];
                    default: ;
                endcase
            end
            case (mmio_addr)
                6'h00: mmio_rdata <= 32'h54535231;  // "TSR1"
                6'h01: mmio_rdata <= {28'd0, overflow, raster_busy, back_ready, cp_busy};
                6'h02: mmio_rdata <= ring_base;
                6'h03: mmio_rdata <= ring_mask;
                6'h04: mmio_rdata <= wptr;
                6'h05: mmio_rdata <= rptr;
                6'h06: mmio_rdata <= {31'd0, cp_enable};
                6'h07: mmio_rdata <= {8'd0, fence};
                6'h08: mmio_rdata <= vblank_count;
                6'h09: mmio_rdata <= swap_count;
                6'h0A: mmio_rdata <= underrun_count;
                6'h0B: mmio_rdata <= front_count;
                default: mmio_rdata <= 32'd0;
            endcase
        end
    end

    always @(posedge clk_core) begin
        if (rst_core) begin
            front_sel <= 1'b0;
            front_count <= {TW{1'b0}};
            front_clear <= 16'd0;
            back_count <= {TW{1'b0}};
            back_clear <= 16'd0;
            back_ready <= 1'b0;
            back_wptr <= HALF;  // back half = 1 while front_sel = 0
            vblank_count <= 32'd0;
            swap_count <= 32'd0;
            underrun_count <= 32'd0;
            overflow <= 1'b0;
        end else begin
            if (underrun) underrun_count <= underrun_count + 32'd1;
            if (tri_accepted) begin
                if (back_full) overflow <= 1'b1;
                else begin
                    back_count <= back_count + 1'b1;
                    back_wptr <= back_wptr + 5'd20;
                end
            end
            if (end_frame) begin
                back_ready <= 1'b1;
                back_clear <= cp_clear;
            end
            if (frame_begin) begin
                vblank_count <= vblank_count + 32'd1;
                if (back_ready) begin
                    front_sel <= ~front_sel;
                    front_count <= back_count;
                    front_clear <= back_clear;
                    back_count <= {TW{1'b0}};
                    back_ready <= 1'b0;
                    back_wptr <= front_sel ? HALF : {RAW{1'b0}};  // the old front becomes back
                    swap_count <= swap_count + 32'd1;
                end
            end
        end
    end

    // ------------------------------------------------------------------ CP + setup
    wire        su_start, su_done, su_accepted, su_busy, su_we;
    wire [31:0] v0xy, v0zc, v1xy, v1zc, v2xy, v2zc, su_scx, su_scy;
    wire [7:0]  su_flags;
    wire [RAW-1:0] su_waddr;
    wire [35:0] su_wdata;

    tsr_cmdproc #(.RT_W(RT_W), .RT_H(RT_H), .MAW(MAW)) u_cp (
        .clk(clk_core), .rst(rst_core), .enable(cp_enable),
        .ring_base(ring_base), .ring_mask(ring_mask), .wptr(wptr), .rptr(rptr),
        .mem_raddr(ring_raddr), .mem_re(ring_re), .mem_rdata(ring_rdata),
        .su_start(su_start), .v0xy(v0xy), .v0zc(v0zc), .v1xy(v1xy), .v1zc(v1zc),
        .v2xy(v2xy), .v2zc(v2zc), .su_flags(su_flags), .su_scx(su_scx), .su_scy(su_scy),
        .su_done(su_done), .su_accepted(su_accepted), .tri_accepted(tri_accepted),
        .end_frame(end_frame), .clear_color(cp_clear), .back_ready(back_ready),
        .fence(fence), .busy(cp_busy));

    tsr_setup #(.RT_W(RT_W), .RT_H(RT_H), .RAW(RAW)) u_setup (
        .clk(clk_core), .rst(rst_core), .start(su_start),
        .v0xy(v0xy), .v0zc(v0zc), .v1xy(v1xy), .v1zc(v1zc), .v2xy(v2xy), .v2zc(v2zc),
        .flags(su_flags), .scx(su_scx), .scy(su_scy), .wbase(back_wptr),
        .busy(su_busy), .done(su_done), .accepted(su_accepted),
        .we(su_we), .waddr(su_waddr), .wdata(su_wdata));

    // ------------------------------------------------------------------ triangle store
    wire [RAW-1:0] rec_raddr;
    wire           rec_re;
    wire [35:0]    rec_rdata;
    tsr_ram_sdp #(.W(36), .DEPTH(2 * MAX_TRIS * 20)) u_store (
        .wclk(clk_core), .we(su_we && !back_full), .waddr(su_waddr), .wdata(su_wdata),
        .rclk(clk_core), .re(rec_re), .raddr(rec_raddr), .rdata(rec_rdata));

    // ------------------------------------------------------------------ rasterizer
    wire strip_done_pix, frame_start_pix, strip_done_core, frame_start_core;
    wire           col_we;
    wire [CAW-1:0] col_waddr;
    wire [15:0]    col_wdata;
    tsr_raster #(.RT_W(RT_W), .RT_H(RT_H), .STRIP_LOG2(STRIP_LOG2), .MAX_TRIS(MAX_TRIS)) u_raster (
        .clk(clk_core), .rst(rst_core),
        .frame_start(frame_start_core), .strip_done(strip_done_core), .frame_begin(frame_begin),
        .front_count(front_count), .front_clear(front_clear), .front_sel(front_sel),
        .rec_raddr(rec_raddr), .rec_re(rec_re), .rec_rdata(rec_rdata),
        .col_we(col_we), .col_waddr(col_waddr), .col_wdata(col_wdata),
        .busy(raster_busy), .underrun(underrun));

    // ------------------------------------------------------------------ strip buffers + scanout
    wire [CAW-1:0] buf_raddr;
    wire           buf_re;
    wire [15:0]    buf_rdata;
    tsr_ram_sdp #(.W(16), .DEPTH(2 * STRIP_PIX)) u_strips (
        .wclk(clk_core), .we(col_we), .waddr(col_waddr), .wdata(col_wdata),
        .rclk(clk_pix), .re(buf_re), .raddr(buf_raddr), .rdata(buf_rdata));

    wire [7:0] r, g, b;
    wire de, hs, vs;
    tsr_scanout #(.RT_W(RT_W), .RT_H(RT_H), .STRIP_LOG2(STRIP_LOG2), .SCALE_LOG2(SCALE_LOG2)) u_scan (
        .clk(clk_pix), .rst(rst_pix), .buf_raddr(buf_raddr), .buf_re(buf_re), .buf_rdata(buf_rdata),
        .r(r), .g(g), .b(b), .de(de), .hs(hs), .vs(vs),
        .strip_done(strip_done_pix), .frame_start(frame_start_pix));
    assign vsync_pix = vs;

    tsr_sync_pulse u_sync_sd (.src_clk(clk_pix), .src_rst(rst_pix), .src_pulse(strip_done_pix),
                              .dst_clk(clk_core), .dst_rst(rst_core), .dst_pulse(strip_done_core));
    tsr_sync_pulse u_sync_fs (.src_clk(clk_pix), .src_rst(rst_pix), .src_pulse(frame_start_pix),
                              .dst_clk(clk_core), .dst_rst(rst_core), .dst_pulse(frame_start_core));

    tsr_tmds_enc u_enc0 (.clk(clk_pix), .rst(rst_pix), .d(b), .c0(hs), .c1(vs), .de(de), .sym(tmds0));
    tsr_tmds_enc u_enc1 (.clk(clk_pix), .rst(rst_pix), .d(g), .c0(1'b0), .c1(1'b0), .de(de), .sym(tmds1));
    tsr_tmds_enc u_enc2 (.clk(clk_pix), .rst(rst_pix), .d(r), .c0(1'b0), .c1(1'b0), .de(de), .sym(tmds2));
endmodule
`default_nettype wire
