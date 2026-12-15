// Full GPU test: command stream in ring memory -> CP -> setup -> triangle store
// -> strip rasterizer -> scanout -> TMDS. Each decoded DVI frame must equal the
// model image of the frame that was at the front when it was displayed
// (black before the first swap). Define SAME_CLK to run core == pixel clock
// (the Tang Nano 9K v0.1 configuration); otherwise the core runs asynchronously.
`timescale 1ns / 1ps
`default_nettype none
module tb_gpu;
    localparam RT_W = 320, RT_H = 240, NPIX = RT_W * RT_H;

    reg clk_pix = 0;
    always #20 clk_pix = ~clk_pix;  // 25 MHz
`ifdef SAME_CLK
    wire clk_core = clk_pix;
`else
    reg clk_core = 0;
    always #9.1 clk_core = ~clk_core;  // ~55 MHz, asynchronous
`endif
    reg rst_core = 1, rst_pix = 1;

    reg         mmio_valid = 0, mmio_we = 0;
    reg  [5:0]  mmio_addr = 0;
    reg  [31:0] mmio_wdata = 0;
    wire [31:0] mmio_rdata;
    wire [15:0] ring_raddr;
    wire        ring_re;
    reg  [31:0] ring_rdata;
    wire [9:0]  t0, t1, t2;
    wire        vsync;

    tsr_gpu u_gpu (
        .clk_core(clk_core), .rst_core(rst_core), .clk_pix(clk_pix), .rst_pix(rst_pix),
        .mmio_valid(mmio_valid), .mmio_we(mmio_we), .mmio_addr(mmio_addr),
        .mmio_wdata(mmio_wdata), .mmio_rdata(mmio_rdata),
        .ring_raddr(ring_raddr), .ring_re(ring_re), .ring_rdata(ring_rdata),
        .tmds0(t0), .tmds1(t1), .tmds2(t2), .vsync_pix(vsync));

    reg [31:0] ring [0:4095];
    always @(posedge clk_core) if (ring_re) ring_rdata <= ring[ring_raddr[11:0]];

    task mmio_write(input [5:0] a, input [31:0] d);
        begin
            @(posedge clk_core); #1;
            mmio_valid = 1; mmio_we = 1; mmio_addr = a; mmio_wdata = d;
            @(posedge clk_core); #1;
            mmio_valid = 0; mmio_we = 0;
        end
    endtask

    // expected frames from the model
    reg [15:0] expimg [0:`NEXP*NPIX-1];
    integer i, nwords;
    reg [8*64-1:0] fname;
    initial begin
        for (i = 0; i < 4096; i = i + 1) ring[i] = 32'd0;
        $readmemh("cmds.hex", ring);
        for (i = 0; i < `NEXP; i = i + 1) begin
            $sformat(fname, "exp_%0d.565.hex", i);
            $readmemh(fname, expimg, i * NPIX, i * NPIX + NPIX - 1);
        end
    end

    // SPU cost per job type (0 TRI setup, 1 vertex transform, 2 indexed triangle)
    integer spu_n [0:2], spu_clk [0:2], spu_worst [0:2], cur_t, k2;
    reg [1:0] cur_e;
    initial for (k2 = 0; k2 < 3; k2 = k2 + 1) begin spu_n[k2] = 0; spu_clk[k2] = 0; spu_worst[k2] = 0; end
    always @(posedge clk_core) begin
        if (u_gpu.su_start) begin cur_e = u_gpu.su_entry; cur_t = 0; end
        else if (u_gpu.u_spu.busy) cur_t = cur_t + 1;
        if (u_gpu.su_done) begin
            spu_n[cur_e] = spu_n[cur_e] + 1;
            spu_clk[cur_e] = spu_clk[cur_e] + cur_t + 1;
            if (cur_t + 1 > spu_worst[cur_e]) spu_worst[cur_e] = cur_t + 1;
        end
    end

    // which front frame is on screen: latch the swap count at the first active pixel
    integer disp_swap = 0, shown_swap = 0;
    always @(posedge clk_pix)
        if (u_gpu.u_scan.u_timing.h == 0 && u_gpu.u_scan.u_timing.v == 0) disp_swap = u_gpu.swap_count;

    wire frame_ready;
    tb_dvi_capture u_cap (.clk(clk_pix), .s0(t0), .s1(t1), .s2(t2), .frame_ready(frame_ready));

    integer errors = 0, fe, x, y, last_shown = -1, order_errors = 0;
    reg [15:0] c;
    reg [23:0] expv;
    always @(posedge clk_pix) begin
        if (frame_ready) begin
            shown_swap = disp_swap;
            fe = 0;
            for (y = 0; y < 480; y = y + 1)
                for (x = 0; x < 640; x = x + 1) begin
                    c = (shown_swap == 0) ? 16'd0 : expimg[(shown_swap - 1) * NPIX + (y >> 1) * RT_W + (x >> 1)];
                    expv = {c[15:11], c[15:13], c[10:5], c[10:9], c[4:0], c[4:2]};
                    if (u_cap.fb[y * 640 + x] !== expv) begin
                        fe = fe + 1;
                        if (errors + fe < 8)
                            $display("ERROR display %0d (front frame %0d) pixel (%0d,%0d) got %06x exp %06x",
                                     u_cap.frames - 1, shown_swap - 1, x, y, u_cap.fb[y * 640 + x], expv);
                    end
                end
            errors = errors + fe;
            if (shown_swap != last_shown && shown_swap != last_shown + 1) order_errors = order_errors + 1;
            last_shown = shown_swap;
            $display("display %0d: front frame %0d, %0d pixel errors, swaps %0d, underruns %0d, rptr %0d/%0d",
                     u_cap.frames - 1, shown_swap - 1, fe, u_gpu.swap_count, u_gpu.underrun_count,
                     u_gpu.rptr, nwords);
            if (shown_swap - 1 == 1) u_cap.dump("frame_a.txt");
            if (shown_swap == `NEXP) begin
                u_cap.dump("frame_last.txt");
                $display("gpu: %0d displays, %0d model frames, pixel errors %0d, order errors %0d, underruns %0d, fence %h",
                         u_cap.frames, `NEXP, errors, order_errors, u_gpu.underrun_count, u_gpu.fence);
                for (k2 = 0; k2 < 3; k2 = k2 + 1)
                    if (spu_n[k2] > 0)
                        $display("spu %s: %0d jobs, avg %0d / worst %0d core clocks",
                                 k2 == 0 ? "TRI setup      " : k2 == 1 ? "vertex xform   " : "indexed tri    ",
                                 spu_n[k2], spu_clk[k2] / spu_n[k2], spu_worst[k2]);
                if (errors == 0 && order_errors == 0 && u_gpu.underrun_count == 0 &&
                    u_gpu.fence == `EXP_FENCE && u_cap.timing_errors == 0)
                    $display("PASS");
                else $display("FAIL");
                $finish;
            end
        end
    end

    initial begin
        nwords = `NWORDS;
        repeat (5) @(posedge clk_core);
        rst_core = 0;
        repeat (2) @(posedge clk_pix);
        rst_pix = 0;
        mmio_write(6'h02, 32'd0);       // RING_BASE
        mmio_write(6'h03, 32'd4095);    // RING_MASK
        mmio_write(6'h04, nwords);      // RING_WPTR
        mmio_write(6'h06, 32'd1);       // CTRL: enable
        // read back ID and RPTR through MMIO
        @(posedge clk_core); #1 mmio_valid = 1; mmio_addr = 6'h00;
        @(posedge clk_core); #1 mmio_valid = 0;
        if (mmio_rdata !== 32'h54535232) $display("ERROR: ID register %h", mmio_rdata);
        #(400_000_000);
        $display("FAIL: timeout");
        $finish;
    end
endmodule
`default_nettype wire
