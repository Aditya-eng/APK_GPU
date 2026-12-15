// System test: the demo firmware runs on tsr_rv32 inside tsr_soc and drives
// the GPU through the command ring, everything on one 25 MHz clock (the
// Tang Nano 9K v0.1 configuration). Each decoded DVI frame must equal the model
// image of cube_scene_frame(swap-1); the UART banner must appear; no underruns.
`timescale 1ns / 1ps
`default_nettype none
module tb_soc;
    localparam RT_W = 320, RT_H = 240, NPIX = RT_W * RT_H;
    reg clk = 0;
    always #20 clk = ~clk;
    reg rst = 1;

    wire [9:0] t0, t1, t2;
    wire [5:0] leds;
    wire uart_txd, trap, sim_exit, uart_wr;
    wire [31:0] sim_exit_code;
    wire [7:0] uart_char;
`ifndef CPU_SERIAL
`define CPU_SERIAL 0
`endif
    tsr_soc #(.CLK_HZ(25_000_000), .HAS_M(0), .CPU_SERIAL(`CPU_SERIAL), .FW_B0("fw_b0.hex"), .FW_B1("fw_b1.hex"),
              .FW_B2("fw_b2.hex"), .FW_B3("fw_b3.hex")) u_soc (
        .clk_core(clk), .rst_core(rst), .clk_pix(clk), .rst_pix(rst),
        .tmds0(t0), .tmds1(t1), .tmds2(t2), .leds(leds), .buttons(2'b00), .uart_txd(uart_txd),
        .cpu_trap(trap), .sim_exit(sim_exit), .sim_exit_code(sim_exit_code),
        .uart_wr(uart_wr), .uart_wr_char(uart_char));

    reg [15:0] expimg [0:`NEXP*NPIX-1];
    integer i;
    reg [8*64-1:0] fname;
    initial
        for (i = 0; i < `NEXP; i = i + 1) begin
            $sformat(fname, "exp_%0d.565.hex", i);
            $readmemh(fname, expimg, i * NPIX, i * NPIX + NPIX - 1);
        end

    // UART text (written by firmware) collected for the banner check
    reg [8*128-1:0] uart_text = 0;
    integer uart_n = 0;
    always @(posedge clk)
        if (uart_wr) begin
            $write("%c", uart_char);
            if (uart_n < 128) uart_text = {uart_text[8*127-1:0], uart_char};
            uart_n = uart_n + 1;
        end

    // CPU cost per frame: clocks between successive END_FRAME words written to the ring
    integer last_ef = -1, ef_n = 0, clk_n = 0;
    always @(posedge clk) begin
        clk_n = clk_n + 1;
        if (u_soc.mem_valid && !u_soc.mem_ready && u_soc.mem_wstrb == 4'hF &&
            u_soc.mem_addr[31:13] == 0 && u_soc.mem_addr[12:11] == 2'b11 &&
            u_soc.mem_wdata == 32'h03000000) begin
            if (last_ef >= 0) $display("cpu: frame %0d built in %0d clocks", ef_n, clk_n - last_ef);
            last_ef = clk_n;
            ef_n = ef_n + 1;
        end
    end

    integer disp_swap = 0;
    always @(posedge clk)
        if (u_soc.u_gpu.u_scan.u_timing.h == 0 && u_soc.u_gpu.u_scan.u_timing.v == 0)
            disp_swap = u_soc.u_gpu.swap_count;

    wire frame_ready;
    tb_dvi_capture u_cap (.clk(clk), .s0(t0), .s1(t1), .s2(t2), .frame_ready(frame_ready));

    integer errors = 0, fe, x, y, shown;
    reg [15:0] c;
    reg [23:0] expv;
    always @(posedge clk) begin
        if (trap) begin
            $display("FAIL: CPU trap at pc %08x", u_soc.g_cpu.u_cpu.pc);
            $finish;
        end
        if (frame_ready) begin
            shown = disp_swap;
            fe = 0;
            for (y = 0; y < 480; y = y + 1)
                for (x = 0; x < 640; x = x + 1) begin
                    c = (shown == 0) ? 16'd0 : expimg[(shown - 1) * NPIX + (y >> 1) * RT_W + (x >> 1)];
                    expv = {c[15:11], c[15:13], c[10:5], c[10:9], c[4:0], c[4:2]};
                    if (u_cap.fb[y * 640 + x] !== expv) fe = fe + 1;
                end
            errors = errors + fe;
            $display("");
            $display("display %0d: cube frame %0d, %0d pixel errors, underruns %0d, leds %b",
                     u_cap.frames - 1, shown - 1, fe, u_soc.u_gpu.underrun_count, leds);
            if (shown == 2) u_cap.dump("soc_frame.txt");
            if (shown == `NEXP) begin
                $display("soc: pixel errors %0d, underruns %0d, uart bytes %0d", errors,
                         u_soc.u_gpu.underrun_count, uart_n);
                if (errors == 0 && u_soc.u_gpu.underrun_count == 0 && uart_n >= 25 &&
                    u_cap.timing_errors == 0)
                    $display("PASS");
                else $display("FAIL");
                $finish;
            end
        end
    end

    initial begin
        repeat (4) @(posedge clk);
        rst = 0;
        #(200_000_000);
        $display("FAIL: timeout");
        $finish;
    end
endmodule
`default_nettype wire
