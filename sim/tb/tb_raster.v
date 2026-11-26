// Rasterizer test: loads model-generated triangle records (front bank alternates
// per frame), emulates the scanout's strip_done/frame_start protocol, and checks
// every finished strip against the model image. Also reports cycles per strip
// against the 9K deadline (16 display lines x 800 clocks = 12800).
//
// frames.txt: one "<records.hex> <image.565.hex>" pair per line.
`timescale 1ns / 1ps
`default_nettype none
module tb_raster;
    localparam RT_W = 320, RT_H = 240, STRIP_LOG2 = 3, STRIP_PIX = 2560, NSTRIPS = 30;
    localparam MAX_TRIS = 64, REC = 20;

    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1;
    reg frame_start = 0, strip_done = 0;
    reg [6:0]  front_count = 0;
    reg [15:0] front_clear = 0;
    reg        front_sel = 0;
    wire frame_begin, rec_re, col_we, busy, underrun;
    wire [8:0]  rec_raddr;
    wire [35:0] rq0, rq1, rq2, rq3, rq4;
    wire [12:0] col_waddr;
    wire [15:0] col_wdata, unused_rd;

    tsr_store #(.MAX_TRIS(MAX_TRIS)) u_store (
        .clk(clk), .we(1'b0), .wslot(7'd0), .widx(5'd0), .wdata(36'd0),
        .re(rec_re), .raddr(rec_raddr), .q0(rq0), .q1(rq1), .q2(rq2), .q3(rq3), .q4(rq4));
    task store_word(input integer slot, input integer w, input [35:0] v);
        begin
            case (w % 5)
                0: u_store.g_mem[0].u_ram.mem[slot * 4 + w / 5] = v;
                1: u_store.g_mem[1].u_ram.mem[slot * 4 + w / 5] = v;
                2: u_store.g_mem[2].u_ram.mem[slot * 4 + w / 5] = v;
                3: u_store.g_mem[3].u_ram.mem[slot * 4 + w / 5] = v;
                default: u_store.g_mem[4].u_ram.mem[slot * 4 + w / 5] = v;
            endcase
        end
    endtask
    tsr_ram_sdp #(.W(16), .DEPTH(8192)) u_col (
        .wclk(clk), .we(col_we), .waddr(col_waddr), .wdata(col_wdata),
        .rclk(clk), .re(1'b0), .raddr(13'd0), .rdata(unused_rd));

    tsr_raster #(.RT_W(RT_W), .RT_H(RT_H), .STRIP_LOG2(STRIP_LOG2), .MAX_TRIS(MAX_TRIS)) dut (
        .clk(clk), .rst(rst), .frame_start(frame_start), .strip_done(strip_done),
        .frame_begin(frame_begin), .front_count(front_count), .front_clear(front_clear),
        .front_sel(front_sel), .rec_raddr(rec_raddr), .rec_re(rec_re),
        .rec_q0(rq0), .rec_q1(rq1), .rec_q2(rq2), .rec_q3(rq3), .rec_q4(rq4),
        .col_we(col_we), .col_waddr(col_waddr), .col_wdata(col_wdata), .busy(busy),
        .underrun(underrun));

    reg [35:0] recbuf [0:2 + MAX_TRIS * REC - 1];
    reg [15:0] expimg [0:RT_W * RT_H - 1];
    reg [8*200-1:0] recf, imgf;
    integer fd, nf, k, i, x, y, errors, frame_err, cyc, strip_t0, worst_strip, total_cycles, frames_done;
    integer underruns = 0;
    always @(posedge clk) if (underrun) underruns = underruns + 1;
    always @(posedge clk) cyc = cyc + 1;

    initial begin
        errors = 0; cyc = 0; worst_strip = 0; total_cycles = 0; frames_done = 0;
        repeat (5) @(posedge clk);
        rst = 0;
        fd = $fopen("frames.txt", "r");
        while ($fscanf(fd, "%s %s\n", recf, imgf) == 2) begin
            for (i = 0; i < 2 + MAX_TRIS * REC; i = i + 1) recbuf[i] = 36'd0;
            $readmemh(recf, recbuf);
            $readmemh(imgf, expimg);
            front_sel = frames_done[0];
            front_count = recbuf[0][6:0];
            front_clear = recbuf[1][15:0];
            for (i = 0; i < MAX_TRIS * REC; i = i + 1)
                store_word((front_sel ? MAX_TRIS : 0) + i / REC, i % REC, recbuf[2 + i]);
            frame_err = 0;
            @(posedge clk); #1 frame_start = 1;
            @(posedge clk); #1 frame_start = 0;
            wait (frame_begin);
            repeat (3) @(posedge clk);  // FWAIT + FLATCH: n is reset to 0
            strip_t0 = cyc;
            nf = cyc;
            for (k = 0; k < NSTRIPS; k = k + 1) begin
                wait (dut.n > k && dut.frame_valid);
                if (cyc - strip_t0 > worst_strip) worst_strip = cyc - strip_t0;
                // compare strip k (bank k&1)
                for (y = 0; y < 8; y = y + 1)
                    for (x = 0; x < RT_W; x = x + 1)
                        if (u_col.mem[{k[0], 12'd0} + y * RT_W + x] !== expimg[(k * 8 + y) * RT_W + x]) begin
                            frame_err = frame_err + 1;
                            if (errors + frame_err < 10)
                                $display("ERROR %0s strip %0d pixel (%0d,%0d): got %04x exp %04x", imgf, k,
                                         x, k * 8 + y, u_col.mem[{k[0], 12'd0} + y * RT_W + x],
                                         expimg[(k * 8 + y) * RT_W + x]);
                        end
                @(posedge clk); #1 strip_done = 1;
                @(posedge clk); #1 strip_done = 0;
                strip_t0 = cyc;
            end
            total_cycles = total_cycles + (cyc - nf);
            $display("frame %0d (%0d tris): %0d pixel errors, %0d cycles", frames_done, front_count,
                     frame_err, cyc - nf);
            errors = errors + frame_err;
            frames_done = frames_done + 1;
        end
        $display("raster: %0d frames, %0d pixel errors, worst strip %0d cycles (budget 12800), underruns %0d",
                 frames_done, errors, worst_strip, underruns);
        if (errors == 0 && frames_done > 0 && underruns == 0) $display("PASS");
        else $display("FAIL");
        $finish;
    end

    initial begin
        #2_000_000_000;
        $display("FAIL: timeout");
        $finish;
    end
endmodule
`default_nettype wire
