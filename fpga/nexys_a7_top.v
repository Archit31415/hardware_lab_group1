// ============================================================================
// nexys_a7_top.v
// FPGA top level for the Nexys A7-100T: derives the SoC clock from the
// 100 MHz board oscillator with an MMCM and instantiates rv32im_soc_top.
//
// Implementation at 100 MHz fails timing (critical path ~27 ns, through the
// single-cycle EX stage), so the SoC runs at SYS_MHZ = 25 MHz:
//   MMCM: VCO = 100 MHz x 10 = 1000 MHz, CLKOUT0 = 1000 / 40 = 25 MHz
//   UART: CLKS_PER_BIT = 25 MHz / 115200 = 217 (115207 baud, 0.006 % error)
//   7-segment: 2^15 cycles per digit = 1.31 ms (95 Hz refresh, as at 100 MHz)
// The SoC is held in reset until the MMCM reports LOCKED.
//
// Board-only (Xilinx MMCME2_BASE primitive): not part of the Icarus
// simulations, which instantiate rv32im_soc_top directly.
// ============================================================================
`timescale 1ns / 1ps

module nexys_a7_top #(
    parameter USE_RADIX4 = 1,
    parameter USE_BPRED  = 1,
    parameter IMEM_INIT  = "",
    parameter DMEM_INIT  = ""
) (
    input  wire        clk,        // 100 MHz oscillator (E3)
    input  wire        rst_n,      // CPU_RESETN (active low)
    input  wire        uart_rx,
    output wire        uart_tx,
    input  wire [15:0] sw,
    output wire [15:0] led,
    input  wire        ps2_clk,
    input  wire        ps2_data,
    output wire [6:0]  seg,
    output wire        dp,
    output wire [7:0]  an
);

    wire clk_fb, clk_sys_unbuf, clk_sys, locked;

    MMCME2_BASE #(
        .CLKIN1_PERIOD   (10.0),
        .DIVCLK_DIVIDE   (1),
        .CLKFBOUT_MULT_F (10.0),
        .CLKOUT0_DIVIDE_F(40.0)
    ) u_mmcm (
        .CLKIN1   (clk),
        .CLKFBIN  (clk_fb),
        .CLKFBOUT (clk_fb),
        .CLKOUT0  (clk_sys_unbuf),
        .LOCKED   (locked),
        .PWRDWN   (1'b0),
        .RST      (1'b0),
        .CLKFBOUTB(),
        .CLKOUT0B (),
        .CLKOUT1  (), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
        .CLKOUT3  (), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6()
    );

    BUFG u_bufg (.I(clk_sys_unbuf), .O(clk_sys));

    rv32im_soc_top #(
        .USE_RADIX4   (USE_RADIX4),
        .USE_BPRED    (USE_BPRED),
        .CLKS_PER_BIT (217),
        .IMEM_INIT    (IMEM_INIT),
        .DMEM_INIT    (DMEM_INIT),
        .SEG7_REFRESH (15)
    ) u_soc (
        .clk      (clk_sys),
        .rst_n    (rst_n & locked),
        .uart_rx  (uart_rx),
        .uart_tx  (uart_tx),
        .sw       (sw),
        .led      (led),
        .ps2_clk  (ps2_clk),
        .ps2_data (ps2_data),
        .seg      (seg),
        .dp       (dp),
        .an       (an)
    );

endmodule
