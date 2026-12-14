// Tang Nano 9K (GW1NR-9) top: 27 MHz -> rPLL 126 MHz (TMDS 5x clock) -> CLKDIV /5
// -> 25.2 MHz pixel clock, which also clocks the CPU and GPU core in v0.1.
// DVI output through OSER10 10:1 serializers and emulated-LVDS buffers, the
// same arrangement as Sipeed's own TangNano-9K HDMI example.
`default_nettype none
module tangnano9k_top (
    input  wire       clk27,       // pin 52
    input  wire       btn_rst_n,   // S1, pin 4 (active low): reset
    input  wire       btn_user_n,  // S2, pin 3 (active low): SYS_BUTTONS[0]
    output wire [5:0] led_n,       // pins 10 11 13 14 15 16 (active low)
    output wire       uart_tx,     // pin 17, on-board BL702 USB-UART
    output wire       tmds_clk_p,
    output wire       tmds_clk_n,
    output wire [2:0] tmds_d_p,
    output wire [2:0] tmds_d_n
);
    // ------------------------------------------------------------------ I/O buffers
    // Synthesised with -noiopads so the emulated-LVDS buffers drive the TMDS
    // pins directly; every other pin gets an explicit IBUF/OBUF here.
    wire clk27_i, btn_rst_i, btn_user_i, uart_tx_o;
    wire [5:0] led_o;
    IBUF u_ib_clk (.I(clk27), .O(clk27_i));
    IBUF u_ib_rst (.I(btn_rst_n), .O(btn_rst_i));
    IBUF u_ib_usr (.I(btn_user_n), .O(btn_user_i));
    OBUF u_ob_tx (.I(uart_tx_o), .O(uart_tx));
    genvar k;
    generate
        for (k = 0; k < 6; k = k + 1) begin : g_led
            OBUF u_ob_led (.I(led_o[k]), .O(led_n[k]));
        end
    endgenerate

    // ------------------------------------------------------------------ clocks
    wire clk_tmds, pll_lock, clk_pix;
    rPLL #(
        .FCLKIN("27.0"),
        .IDIV_SEL(2),    // PFD 9 MHz
        .FBDIV_SEL(13),  // CLKOUT 126 MHz
        .ODIV_SEL(4)     // VCO 504 MHz
    ) u_pll (
        .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(), .RESET(1'b0), .RESET_P(1'b0), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0), .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0),
        .CLKIN(clk27_i), .CLKOUT(clk_tmds), .LOCK(pll_lock));

    CLKDIV #(.DIV_MODE("5")) u_div (
        .HCLKIN(clk_tmds), .RESETN(pll_lock), .CALIB(1'b0), .CLKOUT(clk_pix));

    // ------------------------------------------------------------------ reset
    reg [1:0] btn_s = 2'b00;
    reg [7:0] rst_cnt = 8'd0;
    reg       rst = 1'b1;
    always @(posedge clk_pix) begin
        btn_s <= {btn_s[0], btn_rst_i};
        if (!pll_lock || !btn_s[1]) begin
            rst_cnt <= 8'd0;
            rst <= 1'b1;
        end else if (rst_cnt != 8'hFF) begin
            rst_cnt <= rst_cnt + 8'd1;
        end else begin
            rst <= 1'b0;
        end
    end

    // ------------------------------------------------------------------ SoC
    wire [9:0] tmds0, tmds1, tmds2;
    wire [5:0] leds;
    wire       trap, sim_exit, uart_wr;
    wire [31:0] sim_code;
    wire [7:0] uart_char;
`ifndef TSR_CPU_SERIAL
`define TSR_CPU_SERIAL 1
`endif
    tsr_soc #(
        // RV32I (libgcc mul/div); v2 default: the bit-serial core (build.py --cpu mc: multi-cycle)
        .CLK_HZ(25_200_000), .BAUD(115_200), .HAS_M(0), .CPU_SERIAL(`TSR_CPU_SERIAL),
        .FW_B0("fw_b0.hex"), .FW_B1("fw_b1.hex"), .FW_B2("fw_b2.hex"), .FW_B3("fw_b3.hex")
    ) u_soc (
        .clk_core(clk_pix), .rst_core(rst), .clk_pix(clk_pix), .rst_pix(rst),
        .tmds0(tmds0), .tmds1(tmds1), .tmds2(tmds2),
        .leds(leds), .buttons({1'b0, ~btn_user_i}), .uart_txd(uart_tx_o), .cpu_trap(trap),
        .sim_exit(sim_exit), .sim_exit_code(sim_code), .uart_wr(uart_wr), .uart_wr_char(uart_char));

    // LED5 shows a CPU trap; LED0-4 are driven by firmware
    assign led_o = ~{trap | leds[5], leds[4:0]};

    // ------------------------------------------------------------------ DVI out
    wire [9:0] sym [0:2];
    assign sym[0] = tmds0;
    assign sym[1] = tmds1;
    assign sym[2] = tmds2;
    wire [2:0] ser;
    genvar i;
    generate
        for (i = 0; i < 3; i = i + 1) begin : g_lane
            OSER10 u_ser (
                .Q(ser[i]),
                .D0(sym[i][0]), .D1(sym[i][1]), .D2(sym[i][2]), .D3(sym[i][3]), .D4(sym[i][4]),
                .D5(sym[i][5]), .D6(sym[i][6]), .D7(sym[i][7]), .D8(sym[i][8]), .D9(sym[i][9]),
                .PCLK(clk_pix), .FCLK(clk_tmds), .RESET(rst));
            ELVDS_OBUF u_obuf (.I(ser[i]), .O(tmds_d_p[i]), .OB(tmds_d_n[i]));
        end
    endgenerate
    ELVDS_OBUF u_clk_obuf (.I(clk_pix), .O(tmds_clk_p), .OB(tmds_clk_n));
endmodule
`default_nettype wire
