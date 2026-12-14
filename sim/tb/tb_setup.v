// Setup test: random triangles (from tsr_ref setupvec) through the SPU running
// the setup microcode. Each vector is loaded the way the command processor does
// it (vertex words to r0..r5, flags to r6, scissor with clamped highs to r7/r8);
// every accept flag and all 20 record words must match the model.
`timescale 1ns / 1ps
`default_nettype none
module tb_setup;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1, start = 0;
    reg        host_we = 0;
    reg [5:0]  host_waddr = 0;
    reg [31:0] host_wdata = 0;
    wire busy, done, accepted, we;
    wire [6:0]  wslot;
    wire [4:0]  widx;
    wire [35:0] wdata;
    tsr_spu #(.SW(7), .UCODE("spu_setup.hex")) dut (
        .clk(clk), .rst(rst), .host_we(host_we), .host_waddr(host_waddr), .host_wdata(host_wdata),
        .start(start), .entry(2'd0), .slot(7'd42), .busy(busy), .done(done), .accepted(accepted),
        .we(we), .wslot(wslot), .widx(widx), .wdata(wdata));

    reg [35:0] got [0:19];
    reg [19:0] written;
    always @(posedge clk)
        if (we) begin
            if (wslot != 7'd42 || widx >= 20) $display("ERROR write outside record: slot %0d word %0d", wslot, widx);
            else begin
                got[widx] <= wdata;
                written[widx] <= 1'b1;
            end
        end

    task host_write(input [5:0] a, input [31:0] d);
        begin
            @(posedge clk); #1;
            host_we = 1; host_waddr = a; host_wdata = d;
            @(posedge clk); #1;
            host_we = 0;
        end
    endtask
    function [31:0] clamp_sc(input [31:0] v, input [11:0] lim);  // as the CP stores it
        clamp_sc = {4'd0, (v[27:16] > lim) ? lim : v[27:16], 4'd0, v[11:0]};
    endfunction

    reg [31:0] vin  [0:9*`NVEC-1];
    reg [35:0] vexp [0:21*`NVEC-1];
    integer n, k, errors, accepted_n, t0, cycles, worst;
    initial begin
        $readmemh("setup_in.hex", vin);
        $readmemh("setup_exp.hex", vexp);
        errors = 0; accepted_n = 0; cycles = 0; worst = 0;
        repeat (4) @(posedge clk);
        rst = 0;
        for (n = 0; n < `NVEC; n = n + 1) begin
            for (k = 0; k < 6; k = k + 1) host_write(k, vin[9*n + k]);
            host_write(6, {24'd0, vin[9*n + 6][7:0]});
            host_write(7, clamp_sc(vin[9*n + 7], 12'd319));
            host_write(8, clamp_sc(vin[9*n + 8], 12'd239));
            written = 20'd0;
            @(posedge clk); #1 start = 1;
            t0 = $time;
            @(posedge clk); #1 start = 0;
            @(posedge done); @(negedge clk);
            cycles = cycles + ($time - t0) / 10;
            if (($time - t0) / 10 > worst) worst = ($time - t0) / 10;
            if (accepted !== vexp[21*n][0]) begin
                errors = errors + 1;
                if (errors < 10) $display("ERROR vec %0d: accepted=%b exp %b", n, accepted, vexp[21*n][0]);
            end else if (accepted) begin
                accepted_n = accepted_n + 1;
                if (written !== 20'hFFFFF) begin
                    errors = errors + 1;
                    $display("ERROR vec %0d: words written mask %h", n, written);
                end
                for (k = 0; k < 20; k = k + 1)
                    if (got[k] !== vexp[21*n+1+k]) begin
                        errors = errors + 1;
                        if (errors < 10)
                            $display("ERROR vec %0d word %0d: got %09h exp %09h", n, k, got[k], vexp[21*n+1+k]);
                    end
            end
        end
        $display("setup: %0d vectors, %0d accepted, %0d errors, avg %0d / worst %0d cycles per triangle",
                 `NVEC, accepted_n, errors, cycles / `NVEC, worst);
        if (errors == 0) $display("PASS");
        else $display("FAIL");
        $finish;
    end
endmodule
`default_nettype wire
