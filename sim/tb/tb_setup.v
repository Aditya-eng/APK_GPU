// Setup engine test: random triangles (from tsr_ref setupvec) through tsr_setup;
// every accept flag and all 20 record words must match the model.
`timescale 1ns / 1ps
`default_nettype none
module tb_setup;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1, start = 0;
    reg [31:0] v0xy, v0zc, v1xy, v1zc, v2xy, v2zc, scx, scy;
    reg [7:0]  flags;
    wire busy, done, accepted, we;
    wire [6:0]  wslot;
    wire [4:0]  widx;
    wire [35:0] wdata;
    tsr_setup #(.RT_W(320), .RT_H(240), .SW(7)) dut (
        .clk(clk), .rst(rst), .start(start), .v0xy(v0xy), .v0zc(v0zc), .v1xy(v1xy), .v1zc(v1zc),
        .v2xy(v2xy), .v2zc(v2zc), .flags(flags), .scx(scx), .scy(scy), .slot(7'd42),
        .busy(busy), .done(done), .accepted(accepted), .we(we), .wslot(wslot), .widx(widx), .wdata(wdata));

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
            @(posedge clk);
            #1;
            v0xy = vin[9*n]; v0zc = vin[9*n+1]; v1xy = vin[9*n+2]; v1zc = vin[9*n+3];
            v2xy = vin[9*n+4]; v2zc = vin[9*n+5]; flags = vin[9*n+6][7:0];
            scx = vin[9*n+7]; scy = vin[9*n+8];
            written = 20'd0;
            start = 1;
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
