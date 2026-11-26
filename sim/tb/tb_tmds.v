// TMDS encoder test: compares every symbol with an independent behavioural
// encoder written straight from the DVI 1.0 flowchart, decodes it back, and
// checks the running DC balance stays bounded.
`timescale 1ns / 1ps
`default_nettype none
module tb_tmds;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1;
    reg [7:0] d = 0;
    reg c0 = 0, c1 = 0, de = 0;
    wire [9:0] sym;
    tsr_tmds_enc dut (.clk(clk), .rst(rst), .d(d), .c0(c0), .c1(c1), .de(de), .sym(sym));

    // ------------------------------------------------------------ reference encoder
    integer ref_cnt;
    function integer ones(input [7:0] x);
        integer k;
        begin
            ones = 0;
            for (k = 0; k < 8; k = k + 1) ones = ones + x[k];
        end
    endfunction

    reg [9:0] ref_sym;
    task ref_encode(input [7:0] D, input C0, input C1, input DE);
        reg [8:0] qm;
        integer k, n1, n0;
        begin
            if (!DE) begin
                ref_cnt = 0;
                case ({C1, C0})
                    2'b00: ref_sym = 10'b1101010100;
                    2'b01: ref_sym = 10'b0010101011;
                    2'b10: ref_sym = 10'b0101010100;
                    default: ref_sym = 10'b1010101011;
                endcase
            end else begin
                qm[0] = D[0];
                if (ones(D) > 4 || (ones(D) == 4 && D[0] == 0)) begin
                    for (k = 1; k < 8; k = k + 1) qm[k] = ~(qm[k-1] ^ D[k]);
                    qm[8] = 0;
                end else begin
                    for (k = 1; k < 8; k = k + 1) qm[k] = qm[k-1] ^ D[k];
                    qm[8] = 1;
                end
                n1 = ones(qm[7:0]);
                n0 = 8 - n1;
                if (ref_cnt == 0 || n1 == n0) begin
                    ref_sym = {~qm[8], qm[8], qm[8] ? qm[7:0] : ~qm[7:0]};
                    if (qm[8] == 0) ref_cnt = ref_cnt + (n0 - n1);
                    else ref_cnt = ref_cnt + (n1 - n0);
                end else if ((ref_cnt > 0 && n1 > n0) || (ref_cnt < 0 && n0 > n1)) begin
                    ref_sym = {1'b1, qm[8], ~qm[7:0]};
                    ref_cnt = ref_cnt + 2 * qm[8] + (n0 - n1);
                end else begin
                    ref_sym = {1'b0, qm[8], qm[7:0]};
                    ref_cnt = ref_cnt - 2 * (qm[8] ? 0 : 1) + (n1 - n0);
                end
            end
        end
    endtask

    // ------------------------------------------------------------ decoder
    reg       dec_ctrl, dec_c0, dec_c1;
    reg [7:0] dec_d;
    task decode(input [9:0] s);
        reg [7:0] q;
        integer k;
        begin
            dec_ctrl = 1;
            case (s)
                10'b1101010100: {dec_c1, dec_c0} = 2'b00;
                10'b0010101011: {dec_c1, dec_c0} = 2'b01;
                10'b0101010100: {dec_c1, dec_c0} = 2'b10;
                10'b1010101011: {dec_c1, dec_c0} = 2'b11;
                default: dec_ctrl = 0;
            endcase
            q = s[9] ? ~s[7:0] : s[7:0];
            dec_d[0] = q[0];
            for (k = 1; k < 8; k = k + 1) dec_d[k] = s[8] ? (q[k] ^ q[k-1]) : ~(q[k] ^ q[k-1]);
        end
    endtask

    // ------------------------------------------------------------ stimulus
    reg [9:0] exp_q [0:1];
    reg [7:0] in_d  [0:1];
    reg [2:0] in_c  [0:1];  // {de, c1, c0}
    integer n, errors, rd, max_rd, seed, run, mode, k;
    initial begin
        errors = 0; rd = 0; max_rd = 0; seed = 7; ref_cnt = 0; run = 0; mode = 0;
        for (k = 0; k < 2; k = k + 1) begin
            exp_q[k] = 10'b1101010100; in_d[k] = 0; in_c[k] = 0;
        end
        repeat (4) @(posedge clk);
        #1 rst = 0;
        for (n = 0; n < 300000; n = n + 1) begin
            // drive new inputs
            if (run == 0) begin
                run = 1 + ($random(seed) & 255);
                mode = $random(seed) & 7;
                de = mode != 0;
            end
            run = run - 1;
            case (mode)
                1: d = 8'h00;
                2: d = 8'hFF;
                3: d = (n & 1) ? 8'h55 : 8'hAA;
                4: d = n[7:0];
                default: d = $random(seed);
            endcase
            {c1, c0} = $random(seed);
            ref_encode(d, c0, c1, de);
            @(posedge clk);
            #1;
            // DUT latency is 2 cycles: compare against the input applied 2 edges ago
            if (n >= 2) begin
                if (sym !== exp_q[1]) begin
                    errors = errors + 1;
                    if (errors < 10) $display("ERROR n=%0d sym=%b exp=%b", n, sym, exp_q[1]);
                end
                decode(sym);
                if (in_c[1][2]) begin
                    if (dec_ctrl || dec_d !== in_d[1]) begin
                        errors = errors + 1;
                        if (errors < 10) $display("ERROR decode n=%0d got %h exp %h", n, dec_d, in_d[1]);
                    end
                    for (k = 0; k < 10; k = k + 1) rd = rd + (sym[k] ? 1 : -1);
                    if (rd > max_rd) max_rd = rd;
                    if (-rd > max_rd) max_rd = -rd;
                end else begin
                    rd = 0;
                    if (!dec_ctrl || {dec_c1, dec_c0} !== in_c[1][1:0]) begin
                        errors = errors + 1;
                        if (errors < 10) $display("ERROR ctrl n=%0d", n);
                    end
                end
            end
            exp_q[1] = exp_q[0]; exp_q[0] = ref_sym;
            in_d[1] = in_d[0];   in_d[0] = d;
            in_c[1] = in_c[0];   in_c[0] = {de, c1, c0};
        end
        $display("tmds: %0d symbols, max running disparity %0d bits, errors %0d", n, max_rd, errors);
        if (errors == 0 && max_rd <= 20) $display("PASS");
        else $display("FAIL");
        $finish;
    end
endmodule
`default_nettype wire
