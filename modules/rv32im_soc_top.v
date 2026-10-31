// ============================================================================
// rv32im_soc_top.v
// RV32IM + Zfinx FP32 System-on-Chip for the Digilent Nexys A7 (Artix-7,
// 100 MHz).
//
//   rv32im_core ── IF ──► i_bram (port A)
//        │
//        └─ MEM ──► mmio_bus ─┬─► i_bram (port B, read-only)
//                             ├─► data_bram_dp (port A) ◄── port B ── mac_accel
//                             ├─► uart_ctrl  (uart_rx / uart_tx pins)
//                             ├─► gpio_ctrl  (sw[15:0] / led[15:0])
//                             ├─► seg7_ctrl  (8-digit 7-segment display)
//                             ├─► ps2_kbd    (USB keyboard via the HID host)
//                             ├─► perf_counters ◄── core perf events
//                             └─► mac_accel registers
//
// Reset: active-low push button (CPU_RESETN), asynchronously asserted and
// synchronously released through a 2-FF synchronizer.
//
// Parameters:
//   USE_RADIX4   : divider engines (1 = radix-4: DIV 16 / FDIV.S 13 iterations,
//                                   0 = radix-2: DIV 32 / FDIV.S 26 iterations)
//   USE_BPRED    : dynamic branch prediction enable
//   CLKS_PER_BIT : UART baud divider (868 = 115200 baud @ 100 MHz)
//   IMEM_INIT    : $readmemh image for the instruction BRAM (program)
//   DMEM_INIT    : optional $readmemh image for the data BRAM
//   SEG7_REFRESH : 7-segment digit time = 2^SEG7_REFRESH cycles
// ============================================================================
`timescale 1ns / 1ps

module rv32im_soc_top #(
    parameter USE_RADIX4   = 1,
    parameter USE_BPRED    = 1,
    parameter CLKS_PER_BIT = 868,
    parameter IMEM_INIT    = "",
    parameter DMEM_INIT    = "",
    parameter SEG7_REFRESH = 17
) (
    input  wire        clk,        // 100 MHz
    input  wire        rst_n,      // CPU_RESETN (active low)
    input  wire        uart_rx,    // UART_TXD_IN  (from USB-UART bridge)
    output wire        uart_tx,    // UART_RXD_OUT (to USB-UART bridge)
    input  wire [15:0] sw,
    output wire [15:0] led,
    input  wire        ps2_clk,    // PS2_CLK  (USB HID host, pulled up)
    input  wire        ps2_data,   // PS2_DATA (USB HID host, pulled up)
    output wire [6:0]  seg,        // CA..CG, active low
    output wire        dp,         // DP, active low
    output wire [7:0]  an          // AN[7:0], active low
);

    localparam AW = 12;            // 4096 words = 16 KiB per BRAM

    // ------------------------------------------------------------------------
    // Reset synchronizer
    // ------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [1:0] rst_sync;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            rst_sync <= 2'b11;
        else
            rst_sync <= {rst_sync[0], 1'b0};
    end
    wire reset = rst_sync[1];

    // ------------------------------------------------------------------------
    // Core
    // ------------------------------------------------------------------------
    wire [31:0] imem_addr, imem_rdata;
    wire [31:0] dmem_addr, dmem_wdata, dmem_rdata;
    wire [3:0]  dmem_wstrb;
    wire        dmem_we, dmem_re;
    wire        retire_valid;
    wire [31:0] retire_pc;
    wire        ev_branch, ev_mispred, ev_stall_div, ev_stall_lu, ev_fp_op;

    rv32im_core #(
        .RESET_PC   (32'h0000_0000),
        .USE_RADIX4 (USE_RADIX4),
        .USE_BPRED  (USE_BPRED)
    ) u_core (
        .clk            (clk),
        .reset          (reset),
        .imem_addr      (imem_addr),
        .imem_rdata     (imem_rdata),
        .dmem_addr      (dmem_addr),
        .dmem_wdata     (dmem_wdata),
        .dmem_wstrb     (dmem_wstrb),
        .dmem_we        (dmem_we),
        .dmem_re        (dmem_re),
        .dmem_rdata     (dmem_rdata),
        .retire_valid   (retire_valid),
        .retire_pc      (retire_pc),
        .perf_branch    (ev_branch),
        .perf_mispred   (ev_mispred),
        .perf_stall_div (ev_stall_div),
        .perf_stall_lu  (ev_stall_lu),
        .perf_fp_op     (ev_fp_op)
    );

    // ------------------------------------------------------------------------
    // Memories
    // ------------------------------------------------------------------------
    wire [AW-1:0] ibram_b_addr, dbram_a_addr, mac_bram_addr;
    wire [31:0]   ibram_b_rdata, dbram_a_rdata, dbram_a_wdata, mac_bram_rdata;
    wire [3:0]    dbram_a_we;

    i_bram #(
        .DEPTH     (1 << AW),
        .AW        (AW),
        .INIT_FILE (IMEM_INIT)
    ) u_ibram (
        .clk     (clk),
        .addr_a  (imem_addr[AW+1:2]),
        .rdata_a (imem_rdata),
        .addr_b  (ibram_b_addr),
        .rdata_b (ibram_b_rdata)
    );

    data_bram_dp #(
        .DEPTH     (1 << AW),
        .AW        (AW),
        .INIT_FILE (DMEM_INIT)
    ) u_dbram (
        .clk     (clk),
        .addr_a  (dbram_a_addr),
        .we_a    (dbram_a_we),
        .wdata_a (dbram_a_wdata),
        .rdata_a (dbram_a_rdata),
        .addr_b  (mac_bram_addr),
        .rdata_b (mac_bram_rdata)
    );

    // ------------------------------------------------------------------------
    // Peripherals
    // ------------------------------------------------------------------------
    wire [31:0] mmio_wdata;
    wire        uart_tx_we, uart_rx_re, gpio_led_we, perf_clear_we;
    wire        seg7_lo_we, seg7_hi_we, kbd_re;
    wire [31:0] seg7_lo_rdata, seg7_hi_rdata, kbd_data, kbd_status;
    wire        mac_ctrl_we, mac_a_base_we, mac_b_base_we, mac_len_we;
    wire [31:0] uart_status, uart_rx_data, gpio_led_rdata, gpio_sw_rdata;
    wire [31:0] perf_cycles, perf_instret, perf_branches, perf_mispreds;
    wire [31:0] perf_stall_div, perf_stall_lu, perf_fp_ops;
    wire [31:0] mac_a_base, mac_b_base, mac_len, mac_result, mac_status;
    wire        mac_busy;

    uart_ctrl #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_uart (
        .clk      (clk),
        .reset    (reset),
        .tx_we    (uart_tx_we),
        .tx_wdata (mmio_wdata[7:0]),
        .rx_re    (uart_rx_re),
        .status   (uart_status),
        .rx_data  (uart_rx_data),
        .uart_rx  (uart_rx),
        .uart_tx  (uart_tx)
    );

    gpio_ctrl u_gpio (
        .clk       (clk),
        .reset     (reset),
        .led_we    (gpio_led_we),
        .wdata     (mmio_wdata),
        .led_rdata (gpio_led_rdata),
        .sw_rdata  (gpio_sw_rdata),
        .sw        (sw),
        .led       (led)
    );

    seg7_ctrl #(.REFRESH_BITS(SEG7_REFRESH)) u_seg7 (
        .clk      (clk),
        .reset    (reset),
        .lo_we    (seg7_lo_we),
        .hi_we    (seg7_hi_we),
        .wdata    (mmio_wdata),
        .lo_rdata (seg7_lo_rdata),
        .hi_rdata (seg7_hi_rdata),
        .seg      (seg),
        .dp       (dp),
        .an       (an)
    );

    ps2_kbd u_kbd (
        .clk          (clk),
        .reset        (reset),
        .rd_pop       (kbd_re),
        .data_rdata   (kbd_data),
        .status_rdata (kbd_status),
        .ps2_clk      (ps2_clk),
        .ps2_data     (ps2_data)
    );

    perf_counters u_perf (
        .clk          (clk),
        .reset        (reset),
        .clear_we     (perf_clear_we),
        .wdata        (mmio_wdata),
        .ev_instret   (retire_valid),
        .ev_branch    (ev_branch),
        .ev_mispred   (ev_mispred),
        .ev_stall_div (ev_stall_div),
        .ev_stall_lu  (ev_stall_lu),
        .ev_fp_op     (ev_fp_op),
        .cycles       (perf_cycles),
        .instret      (perf_instret),
        .branches     (perf_branches),
        .mispreds     (perf_mispreds),
        .stall_div    (perf_stall_div),
        .stall_lu     (perf_stall_lu),
        .fp_ops       (perf_fp_ops)
    );

    mac_accel #(.AW(AW)) u_mac (
        .clk          (clk),
        .reset        (reset),
        .ctrl_we      (mac_ctrl_we),
        .a_base_we    (mac_a_base_we),
        .b_base_we    (mac_b_base_we),
        .len_we       (mac_len_we),
        .wdata        (mmio_wdata),
        .a_base_rdata (mac_a_base),
        .b_base_rdata (mac_b_base),
        .len_rdata    (mac_len),
        .result_rdata (mac_result),
        .status_rdata (mac_status),
        .mac_busy     (mac_busy),
        .bram_addr    (mac_bram_addr),
        .bram_rdata   (mac_bram_rdata)
    );

    // ------------------------------------------------------------------------
    // Interconnect
    // ------------------------------------------------------------------------
    mmio_bus #(.AW(AW)) u_bus (
        .clk            (clk),
        .reset          (reset),
        .addr           (dmem_addr),
        .wdata          (dmem_wdata),
        .wstrb          (dmem_wstrb),
        .we             (dmem_we),
        .re             (dmem_re),
        .rdata_wb       (dmem_rdata),
        .ibram_addr     (ibram_b_addr),
        .ibram_rdata    (ibram_b_rdata),
        .dbram_addr     (dbram_a_addr),
        .dbram_we       (dbram_a_we),
        .dbram_wdata    (dbram_a_wdata),
        .dbram_rdata    (dbram_a_rdata),
        .uart_tx_we     (uart_tx_we),
        .uart_rx_re     (uart_rx_re),
        .uart_status    (uart_status),
        .uart_rx_data   (uart_rx_data),
        .gpio_led_we    (gpio_led_we),
        .gpio_led       (gpio_led_rdata),
        .gpio_sw        (gpio_sw_rdata),
        .seg7_lo_we     (seg7_lo_we),
        .seg7_hi_we     (seg7_hi_we),
        .seg7_lo        (seg7_lo_rdata),
        .seg7_hi        (seg7_hi_rdata),
        .kbd_re         (kbd_re),
        .kbd_data       (kbd_data),
        .kbd_status     (kbd_status),
        .perf_clear_we  (perf_clear_we),
        .perf_cycles    (perf_cycles),
        .perf_instret   (perf_instret),
        .perf_branches  (perf_branches),
        .perf_mispreds  (perf_mispreds),
        .perf_stall_div (perf_stall_div),
        .perf_stall_lu  (perf_stall_lu),
        .perf_fp_ops    (perf_fp_ops),
        .mac_ctrl_we    (mac_ctrl_we),
        .mac_a_base_we  (mac_a_base_we),
        .mac_b_base_we  (mac_b_base_we),
        .mac_len_we     (mac_len_we),
        .mac_a_base     (mac_a_base),
        .mac_b_base     (mac_b_base),
        .mac_len        (mac_len),
        .mac_result     (mac_result),
        .mac_status     (mac_status),
        .mmio_wdata     (mmio_wdata)
    );

endmodule
