// Video path test: strip scanout + CDC events + TMDS, with a behavioural
// "fake rasterizer" in an unrelated core clock that copies strips of two
// model-rendered frames into the ping-pong buffers using the real strip
// scheduling rule. The decoded DVI output must equal the model images
// (alternating per frame), pixel-exact, with correct sync timing.
`timescale 1ns / 1ps
`default_nettype none
module tb_video;
    localparam RT_W = 320, RT_H = 240, STRIP_LOG2 = 3, STRIP_H = 8;
    localparam STRIP_PIX = RT_W * STRIP_H, NSTRIPS = RT_H / STRIP_H;
    localparam NFRAMES = 3;

    reg clk_pix = 0, clk_core = 0;
    always #20 clk_pix = ~clk_pix;      // 25 MHz
    always #7.65 clk_core = ~clk_core;  // ~65 MHz, asynchronous to the pixel clock
    reg rst_pix = 1, rst_core = 1;

    wire [12:0] raddr;
    wire        re;
    wire [15:0] rdata;
    reg         we = 0;
    reg  [12:0] waddr = 0;
    reg  [15:0] wdata = 0;
    tsr_ram_sdp #(.W(16), .DEPTH(8192)) u_strips (  // {bank, 12-bit offset}
        .wclk(clk_core), .we(we), .waddr(waddr), .wdata(wdata),
        .rclk(clk_pix), .re(re), .raddr(raddr), .rdata(rdata));

    wire [7:0] r, g, b;
    wire de, hs, vs, strip_done, frame_start;
    tsr_scanout #(.RT_W(RT_W), .RT_H(RT_H), .STRIP_LOG2(STRIP_LOG2), .SCALE_LOG2(1)) u_scan (
        .clk(clk_pix), .rst(rst_pix), .buf_raddr(raddr), .buf_re(re), .buf_rdata(rdata),
        .r(r), .g(g), .b(b), .de(de), .hs(hs), .vs(vs),
        .strip_done(strip_done), .frame_start(frame_start));

    wire [9:0] s0, s1, s2;
    tsr_tmds_enc u_enc_b (.clk(clk_pix), .rst(rst_pix), .d(b), .c0(hs), .c1(vs), .de(de), .sym(s0));
    tsr_tmds_enc u_enc_g (.clk(clk_pix), .rst(rst_pix), .d(g), .c0(1'b0), .c1(1'b0), .de(de), .sym(s1));
    tsr_tmds_enc u_enc_r (.clk(clk_pix), .rst(rst_pix), .d(r), .c0(1'b0), .c1(1'b0), .de(de), .sym(s2));

    wire sd_core, fs_core;
    tsr_sync_pulse u_sd (.src_clk(clk_pix), .src_rst(rst_pix), .src_pulse(strip_done),
                         .dst_clk(clk_core), .dst_rst(rst_core), .dst_pulse(sd_core));
    tsr_sync_pulse u_fs (.src_clk(clk_pix), .src_rst(rst_pix), .src_pulse(frame_start),
                         .dst_clk(clk_core), .dst_rst(rst_core), .dst_pulse(fs_core));

    // ------------------------------------------------------------ fake rasterizer
    reg [15:0] img0 [0:RT_W*RT_H-1];
    reg [15:0] img1 [0:RT_W*RT_H-1];
    initial begin
        $readmemh(`IMG0, img0);
        $readmemh(`IMG1, img1);
    end
    integer frame_id = -1;
    reg [5:0]  n = 0, disp_done = 0;
    reg        busy = 0;
    reg [12:0] k = 0;
    always @(posedge clk_core) begin
        if (rst_core) begin
            busy <= 0; we <= 0; n <= 0; disp_done <= 0;
        end else if (fs_core) begin
            frame_id <= frame_id + 1;
            n <= 0; disp_done <= 0; busy <= 0; we <= 0;
        end else begin
            if (sd_core) disp_done <= disp_done + 1;
            if (!busy) begin
                we <= 0;
                if (frame_id >= 0 && n < NSTRIPS && (n < 2 || disp_done >= n - 1)) begin
                    busy <= 1;
                    k <= 0;
                end
            end else begin
                we <= 1;
                waddr <= {n[0], k[11:0]};
                wdata <= frame_id[0] ? img1[n * STRIP_PIX + k] : img0[n * STRIP_PIX + k];
                k <= k + 1;
                if (k == STRIP_PIX - 1) begin
                    busy <= 0;
                    n <= n + 1;
                end
            end
        end
    end

    // ------------------------------------------------------------ capture + compare
    wire frame_ready;
    tb_dvi_capture u_cap (.clk(clk_pix), .s0(s0), .s1(s1), .s2(s2), .frame_ready(frame_ready));

    integer errors = 0, x, y, f;
    reg [15:0] c;
    reg [23:0] expv;
    always @(posedge clk_pix) begin
        if (frame_ready) begin
            f = u_cap.frames - 1;
            for (y = 0; y < 480; y = y + 1)
                for (x = 0; x < 640; x = x + 1) begin
                    c = f[0] ? img1[(y >> 1) * RT_W + (x >> 1)] : img0[(y >> 1) * RT_W + (x >> 1)];
                    expv = {c[15:11], c[15:13], c[10:5], c[10:9], c[4:0], c[4:2]};
                    if (u_cap.fb[y * 640 + x] !== expv) begin
                        errors = errors + 1;
                        if (errors < 8)
                            $display("ERROR frame %0d pixel (%0d,%0d) got %06x exp %06x", f, x, y,
                                     u_cap.fb[y * 640 + x], expv);
                    end
                end
            $display("frame %0d captured, cumulative pixel errors %0d", f, errors);
            if (f < 2) u_cap.dump(f == 0 ? "frame_0.txt" : "frame_1.txt");
            if (u_cap.frames == NFRAMES) begin
                $display("video: %0d frames, pixel errors %0d, timing errors %0d, data errors %0d",
                         u_cap.frames, errors, u_cap.timing_errors, u_cap.data_errors);
                if (errors == 0 && u_cap.timing_errors == 0 && u_cap.data_errors == 0) $display("PASS");
                else $display("FAIL");
                $finish;
            end
        end
    end

    initial begin
        repeat (10) @(posedge clk_core);
        rst_core = 0;
        repeat (3) @(posedge clk_pix);
        rst_pix = 0;
        #(70_000_000);
        $display("FAIL: timeout");
        $finish;
    end
endmodule
`default_nettype wire
