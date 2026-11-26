// Testbench-only DVI monitor: decodes the three TMDS symbol streams back into
// pixels and syncs, rebuilds frames into fb[], and checks the sync timing.
// After each complete frame it pulses `frame_ready` for one clock with
// `frames` = number of complete frames so far.
`timescale 1ns / 1ps
`default_nettype none
module tb_dvi_capture #(
    parameter W = 640, parameter H = 480,
    parameter H_TOTAL = 800, parameter V_TOTAL = 525,
    parameter H_SYNC = 96, parameter V_SYNC = 2,
    parameter H_POL = 0, parameter V_POL = 0
) (
    input  wire       clk,
    input  wire [9:0] s0,  // blue  + {vs, hs}
    input  wire [9:0] s1,  // green
    input  wire [9:0] s2,  // red
    output reg        frame_ready = 1'b0
);
    reg [23:0] fb [0:W*H-1];
    integer frames = 0, timing_errors = 0, data_errors = 0;
    integer cx = 0, cy = 0, clk_n = 0, line_n = 0;
    integer last_hs_edge = -1, hs_start = 0, last_vs_line = -1, vs_start_line = 0;
    reg in_data = 0, hs_prev = 1, vs_prev = 1, synced = 0;

    task automatic decode(input [9:0] s, output ctrl, output [1:0] c, output [7:0] d);
        reg [7:0] q;
        integer k;
        begin
            ctrl = 1;
            case (s)
                10'b1101010100: c = 2'b00;
                10'b0010101011: c = 2'b01;
                10'b0101010100: c = 2'b10;
                10'b1010101011: c = 2'b11;
                default: begin ctrl = 0; c = 2'b00; end
            endcase
            q = s[9] ? ~s[7:0] : s[7:0];
            d[0] = q[0];
            for (k = 1; k < 8; k = k + 1) d[k] = s[8] ? (q[k] ^ q[k-1]) : ~(q[k] ^ q[k-1]);
        end
    endtask

    reg ct0, ct1, ct2;
    reg [1:0] c0, c1, c2;
    reg [7:0] b, g, r;
    reg hs_act, vs_act;
    always @(posedge clk) begin
        frame_ready <= 1'b0;
        clk_n = clk_n + 1;
        decode(s0, ct0, c0, b);
        decode(s1, ct1, c1, g);
        decode(s2, ct2, c2, r);
        if (ct0 !== ct1 || ct0 !== ct2) begin
            data_errors = data_errors + 1;
            if (data_errors < 5) $display("ERROR dvi: channels disagree on data/control at clk %0d", clk_n);
        end
        if (!ct0) begin
            if (cx < W && cy < H) fb[cy * W + cx] = {r, g, b};
            cx = cx + 1;
            in_data = 1;
        end else begin
            if (in_data) begin
                if (synced && cx != W) begin
                    timing_errors = timing_errors + 1;
                    $display("ERROR dvi: line %0d has %0d active pixels", cy, cx);
                end
                cy = cy + 1;
                cx = 0;
            end
            in_data = 0;
            hs_act = (c0[0] == H_POL[0]);
            vs_act = (c0[1] == V_POL[0]);
            // horizontal sync: period and width
            if (hs_act && !hs_prev) begin
                if (last_hs_edge >= 0 && clk_n - last_hs_edge != H_TOTAL) begin
                    timing_errors = timing_errors + 1;
                    $display("ERROR dvi: hsync period %0d", clk_n - last_hs_edge);
                end
                last_hs_edge = clk_n;
                hs_start = clk_n;
                line_n = line_n + 1;
            end
            if (!hs_act && hs_prev && last_hs_edge >= 0 && clk_n - hs_start != H_SYNC) begin
                timing_errors = timing_errors + 1;
                $display("ERROR dvi: hsync width %0d", clk_n - hs_start);
            end
            // vertical sync: period (in lines) and width
            if (vs_act && !vs_prev) begin
                if (last_vs_line >= 0 && line_n - last_vs_line != V_TOTAL) begin
                    timing_errors = timing_errors + 1;
                    $display("ERROR dvi: vsync period %0d lines", line_n - last_vs_line);
                end
                last_vs_line = line_n;
                vs_start_line = line_n;
                if (synced) begin
                    if (cy != H) begin
                        timing_errors = timing_errors + 1;
                        $display("ERROR dvi: frame had %0d active lines", cy);
                    end else begin
                        frames = frames + 1;
                        frame_ready <= 1'b1;
                    end
                end
                synced = 1;
                cy = 0;
            end
            if (!vs_act && vs_prev && last_vs_line >= 0 && line_n - vs_start_line != V_SYNC) begin
                timing_errors = timing_errors + 1;
                $display("ERROR dvi: vsync width %0d lines", line_n - vs_start_line);
            end
            hs_prev = hs_act;
            vs_prev = vs_act;
        end
    end

    // Write the last captured frame as text ("W H" then RRGGBB per pixel).
    task dump(input [8*256-1:0] path);
        integer fd, i;
        begin
            fd = $fopen(path, "w");
            $fwrite(fd, "%0d %0d\n", W, H);
            for (i = 0; i < W * H; i = i + 1) $fwrite(fd, "%06x\n", fb[i]);
            $fclose(fd);
        end
    endtask
endmodule
`default_nettype wire
