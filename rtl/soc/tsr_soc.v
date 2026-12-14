// Tessera SoC for the Tang Nano 9K: tsr_rv32 (or bit-serial tsr_rv32s) host CPU, 8 KB RAM (4 byte lanes,
// second port read by the GPU command processor), Tessera GPU, SYS block.
// Memory map: docs/architecture.md section 8.
`default_nettype none
module tsr_soc #(
    parameter CLK_HZ = 25_200_000,
    parameter BAUD   = 115_200,
    parameter HAS_M  = 1,
    parameter CPU_SERIAL = 0,  // 1: bit-serial RV32I core (tsr_rv32s), HAS_M ignored
    parameter FW_B0  = "",
    parameter FW_B1  = "",
    parameter FW_B2  = "",
    parameter FW_B3  = ""
) (
    input  wire        clk_core,
    input  wire        rst_core,
    input  wire        clk_pix,
    input  wire        rst_pix,
    output wire [9:0]  tmds0,
    output wire [9:0]  tmds1,
    output wire [9:0]  tmds2,
    output reg  [5:0]  leds,
    input  wire [1:0]  buttons,
    output wire        uart_txd,
    output wire        cpu_trap,
    // simulation observability (unused in hardware)
    output reg         sim_exit,
    output reg  [31:0] sim_exit_code,
    output reg         uart_wr,
    output reg  [7:0]  uart_wr_char
);
    // ------------------------------------------------------------------ CPU
    wire        mem_valid;
    wire [31:0] mem_addr, mem_wdata;
    wire [3:0]  mem_wstrb;
    reg         mem_ready;
    reg  [31:0] mem_rdata;
    generate
        if (CPU_SERIAL) begin : g_cpu
            tsr_rv32s u_cpu (
                .clk(clk_core), .rst(rst_core), .mem_valid(mem_valid), .mem_addr(mem_addr),
                .mem_wdata(mem_wdata), .mem_wstrb(mem_wstrb), .mem_ready(mem_ready),
                .mem_rdata(mem_rdata), .trap(cpu_trap));
        end else begin : g_cpu
            tsr_rv32 #(.HAS_M(HAS_M)) u_cpu (
                .clk(clk_core), .rst(rst_core), .mem_valid(mem_valid), .mem_addr(mem_addr),
                .mem_wdata(mem_wdata), .mem_wstrb(mem_wstrb), .mem_ready(mem_ready),
                .mem_rdata(mem_rdata), .trap(cpu_trap));
        end
    endgenerate

    wire access  = mem_valid && !mem_ready;
    wire sel_ram = (mem_addr[31:28] == 4'h0);
    wire sel_gpu = (mem_addr[31:28] == 4'h1);
    wire sel_sys = (mem_addr[31:28] == 4'h2);
    reg  [1:0] dsel;  // device of the access being answered: 0 ram, 1 gpu, 2 sys, 3 none

    // ------------------------------------------------------------------ RAM (4 byte lanes)
    wire [31:0] ram_q, ring_q;
    wire [15:0] ring_raddr;
    wire        ring_re;
    tsr_ram_dp #(.W(8), .DEPTH(2048), .INIT(FW_B0)) u_ram0 (
        .clka(clk_core), .ena(access && sel_ram), .wea(mem_wstrb[0]), .addra(mem_addr[12:2]),
        .dina(mem_wdata[7:0]), .douta(ram_q[7:0]),
        .clkb(clk_core), .enb(ring_re), .addrb(ring_raddr[10:0]), .doutb(ring_q[7:0]));
    tsr_ram_dp #(.W(8), .DEPTH(2048), .INIT(FW_B1)) u_ram1 (
        .clka(clk_core), .ena(access && sel_ram), .wea(mem_wstrb[1]), .addra(mem_addr[12:2]),
        .dina(mem_wdata[15:8]), .douta(ram_q[15:8]),
        .clkb(clk_core), .enb(ring_re), .addrb(ring_raddr[10:0]), .doutb(ring_q[15:8]));
    tsr_ram_dp #(.W(8), .DEPTH(2048), .INIT(FW_B2)) u_ram2 (
        .clka(clk_core), .ena(access && sel_ram), .wea(mem_wstrb[2]), .addra(mem_addr[12:2]),
        .dina(mem_wdata[23:16]), .douta(ram_q[23:16]),
        .clkb(clk_core), .enb(ring_re), .addrb(ring_raddr[10:0]), .doutb(ring_q[23:16]));
    tsr_ram_dp #(.W(8), .DEPTH(2048), .INIT(FW_B3)) u_ram3 (
        .clka(clk_core), .ena(access && sel_ram), .wea(mem_wstrb[3]), .addra(mem_addr[12:2]),
        .dina(mem_wdata[31:24]), .douta(ram_q[31:24]),
        .clkb(clk_core), .enb(ring_re), .addrb(ring_raddr[10:0]), .doutb(ring_q[31:24]));

    // ------------------------------------------------------------------ GPU
    wire [31:0] gpu_q;
    wire        vsync;
    tsr_gpu u_gpu (
        .clk_core(clk_core), .rst_core(rst_core), .clk_pix(clk_pix), .rst_pix(rst_pix),
        .mmio_valid(access && sel_gpu), .mmio_we(|mem_wstrb), .mmio_addr(mem_addr[7:2]),
        .mmio_wdata(mem_wdata), .mmio_rdata(gpu_q),
        .ring_raddr(ring_raddr), .ring_re(ring_re), .ring_rdata(ring_q),
        .tmds0(tmds0), .tmds1(tmds1), .tmds2(tmds2), .vsync_pix(vsync));

    // ------------------------------------------------------------------ SYS
    reg  [31:0] cycles, sys_q;
    wire        uart_busy;
    reg         uart_send;
    reg  [7:0]  uart_data;
    wire [1:0]  btn_s;
    tsr_sync_bit #(.W(2)) u_btn (.clk(clk_core), .d(buttons), .q(btn_s));
    tsr_uart_tx #(.DIV(CLK_HZ / BAUD)) u_uart (
        .clk(clk_core), .rst(rst_core), .send(uart_send), .data(uart_data), .tx(uart_txd), .busy(uart_busy));

    always @(posedge clk_core) begin
        uart_send <= 1'b0;
        uart_wr <= 1'b0;
        sim_exit <= 1'b0;
        if (rst_core) begin
            mem_ready <= 1'b0;
            leds <= 6'd0;
            cycles <= 32'd0;
            dsel <= 2'd3;
        end else begin
            cycles <= cycles + 32'd1;
            mem_ready <= access;
            if (access) begin
                dsel <= sel_ram ? 2'd0 : sel_gpu ? 2'd1 : sel_sys ? 2'd2 : 2'd3;
                case (mem_addr[4:2])
                    3'd0: sys_q <= {26'd0, leds};
                    3'd1: sys_q <= {31'd0, uart_busy};
                    3'd2: sys_q <= {30'd0, btn_s};
                    3'd3: sys_q <= cycles;
                    default: sys_q <= 32'd0;
                endcase
                if (sel_sys && |mem_wstrb) begin
                    case (mem_addr[4:2])
                        3'd0: leds <= mem_wdata[5:0];
                        3'd1: begin
                            uart_send <= 1'b1;
                            uart_data <= mem_wdata[7:0];
                            uart_wr <= 1'b1;
                            uart_wr_char <= mem_wdata[7:0];
                        end
                        3'd4: begin
                            sim_exit <= 1'b1;
                            sim_exit_code <= mem_wdata;
                        end
                        default: ;
                    endcase
                end
            end
        end
    end

    always @(*) begin
        case (dsel)
            2'd0: mem_rdata = ram_q;
            2'd1: mem_rdata = gpu_q;
            2'd2: mem_rdata = sys_q;
            default: mem_rdata = 32'd0;
        endcase
    end
endmodule
`default_nettype wire
