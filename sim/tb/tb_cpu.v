// CPU test: tsr_rv32 + 8 KB RAM + UART/SIM_EXIT device. Runs a firmware image
// (fw.hex, 32-bit words) until it writes SIM_EXIT; UART bytes are echoed to the
// console. The runner compares the printed checksum with a host build.
`timescale 1ns / 1ps
`default_nettype none
module tb_cpu;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1;

    wire        mem_valid, trap;
    wire [31:0] mem_addr, mem_wdata;
    wire [3:0]  mem_wstrb;
    reg         mem_ready = 0;
    reg  [31:0] mem_rdata = 0;
`ifndef HAS_M
`define HAS_M 1
`endif
`ifdef SERIAL
    tsr_rv32s u_cpu (.clk(clk), .rst(rst), .mem_valid(mem_valid), .mem_addr(mem_addr),
                    .mem_wdata(mem_wdata), .mem_wstrb(mem_wstrb), .mem_ready(mem_ready),
                    .mem_rdata(mem_rdata), .trap(trap));
`else
    tsr_rv32 #(.HAS_M(`HAS_M)) u_cpu (.clk(clk), .rst(rst), .mem_valid(mem_valid), .mem_addr(mem_addr),
                    .mem_wdata(mem_wdata), .mem_wstrb(mem_wstrb), .mem_ready(mem_ready),
                    .mem_rdata(mem_rdata), .trap(trap));
`endif

    reg [31:0] ram [0:2047];
    initial $readmemh("fw.hex", ram);

    integer cycles = 0, instret = 0;
    reg [8*80-1:0] line;
    always @(posedge clk) begin
        cycles = cycles + 1;
        if (u_cpu.st == 3'd2) instret = instret + 1;  // S_EXEC once per instruction
        mem_ready <= 1'b0;
        if (!rst && mem_valid && !mem_ready) begin
            mem_ready <= 1'b1;
            if (mem_addr[31:28] == 4'h0) begin
                if (mem_wstrb[0]) ram[mem_addr[12:2]][7:0]   <= mem_wdata[7:0];
                if (mem_wstrb[1]) ram[mem_addr[12:2]][15:8]  <= mem_wdata[15:8];
                if (mem_wstrb[2]) ram[mem_addr[12:2]][23:16] <= mem_wdata[23:16];
                if (mem_wstrb[3]) ram[mem_addr[12:2]][31:24] <= mem_wdata[31:24];
                mem_rdata <= ram[mem_addr[12:2]];
            end else if (mem_addr == 32'h2000_0004) begin
                mem_rdata <= 32'd0;  // UART never busy
                if (|mem_wstrb) $write("%c", mem_wdata[7:0]);
            end else if (mem_addr == 32'h2000_0010 && |mem_wstrb) begin
                $display("");
                $display("cpu: SIM_EXIT %08x after %0d cycles, %0d instructions (CPI %0d.%02d)", mem_wdata,
                         cycles, instret, cycles / instret, (cycles * 100 / instret) % 100);
                $display("PASS");
                $finish;
            end else begin
                mem_rdata <= 32'd0;
            end
        end
        if (trap) begin
            $display("FAIL: trap at pc %08x, ir %08x", u_cpu.pc, u_cpu.ir);
            $finish;
        end
    end

    initial begin
        repeat (3) @(posedge clk);
        rst = 0;
        #(400_000_000);
        $display("FAIL: timeout");
        $finish;
    end
endmodule
`default_nettype wire
