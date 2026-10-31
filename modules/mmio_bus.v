// ============================================================================
// mmio_bus.v
// MEM-stage address decoder and read-return multiplexer.
//
//   0x0000_0000 - 0x0000_3FFF  Instruction BRAM (read-only, port B)
//   0x1000_0000 - 0x1000_3FFF  Data BRAM (R/W, port A, byte enables)
//   0x4000_0000 / 04 / 08      UART  TX_DATA (W) / STATUS (R) / RX_DATA (R)
//   0x4000_1000 / 04           GPIO  LED (R/W) / SW (R)
//   0x4000_1008 / 0C           SEG7  LO digits 3..0 / HI digits 7..4 (R/W)
//   0x4000_1010 / 14           KBD   DATA (R, pops FIFO) / STATUS (R)
//   0x4000_2000 .. 2014        PERF  counters (R), 0x4000_2018 PERF_CLEAR (W),
//                                    0x4000_201C PERF_FP_OPS (R)
//   0x4000_3000 .. 3014        MAC   CTRL (W) / A_BASE / B_BASE / LEN (R/W) /
//                                    RESULT (R) / STATUS (R)
//
// Writes to the instruction BRAM or to unmapped addresses are dropped.
// MMIO registers are word registers: they decode addr[31:2] and take
// wdata as written (store_align already replicates SB/SH data to lane 0).
// Unmapped reads return 0.
//
// Read alignment: both BRAMs have 1-cycle synchronous reads, so their data
// arrives in WB. The decoded target select and the (combinational) MMIO read
// mux are registered at the MEM->WB edge, and the final read-return mux
// operates in WB. Every load therefore returns its data in WB with identical
// timing, regardless of the target.
// ============================================================================
`timescale 1ns / 1ps

module mmio_bus #(
    parameter AW = 12                    // BRAM word-address width (16 KiB)
) (
    input  wire          clk,
    input  wire          reset,

    // CPU MEM stage
    input  wire [31:0]   addr,
    input  wire [31:0]   wdata,
    input  wire [3:0]    wstrb,
    input  wire          we,
    input  wire          re,
    output wire [31:0]   rdata_wb,       // valid in WB

    // Instruction BRAM port B
    output wire [AW-1:0] ibram_addr,
    input  wire [31:0]   ibram_rdata,

    // Data BRAM port A
    output wire [AW-1:0] dbram_addr,
    output wire [3:0]    dbram_we,
    output wire [31:0]   dbram_wdata,
    input  wire [31:0]   dbram_rdata,

    // UART
    output wire          uart_tx_we,
    output wire          uart_rx_re,
    input  wire [31:0]   uart_status,
    input  wire [31:0]   uart_rx_data,

    // GPIO
    output wire          gpio_led_we,
    input  wire [31:0]   gpio_led,
    input  wire [31:0]   gpio_sw,

    // 7-segment display
    output wire          seg7_lo_we,
    output wire          seg7_hi_we,
    input  wire [31:0]   seg7_lo,
    input  wire [31:0]   seg7_hi,

    // PS/2 keyboard
    output wire          kbd_re,
    input  wire [31:0]   kbd_data,
    input  wire [31:0]   kbd_status,

    // Performance counters
    output wire          perf_clear_we,
    input  wire [31:0]   perf_cycles,
    input  wire [31:0]   perf_instret,
    input  wire [31:0]   perf_branches,
    input  wire [31:0]   perf_mispreds,
    input  wire [31:0]   perf_stall_div,
    input  wire [31:0]   perf_stall_lu,
    input  wire [31:0]   perf_fp_ops,

    // MAC accelerator
    output wire          mac_ctrl_we,
    output wire          mac_a_base_we,
    output wire          mac_b_base_we,
    output wire          mac_len_we,
    input  wire [31:0]   mac_a_base,
    input  wire [31:0]   mac_b_base,
    input  wire [31:0]   mac_len,
    input  wire [31:0]   mac_result,
    input  wire [31:0]   mac_status,

    // Shared MMIO write data
    output wire [31:0]   mmio_wdata
);

    // ---- Region decode -----------------------------------------------------
    wire sel_ibram = (addr[31:14] == 18'h00000);     // 0x0000_0000 - 0x0000_3FFF
    wire sel_dbram = (addr[31:14] == 18'h04000);     // 0x1000_0000 - 0x1000_3FFF
    wire sel_mmio  = (addr[31:16] == 16'h4000);      // 0x4000_xxxx

    // ---- MMIO register decode (word addresses) -----------------------------
    wire [15:0] off = {addr[15:2], 2'b00};

    wire a_uart_tx    = sel_mmio && (off == 16'h0000);
    wire a_uart_stat  = sel_mmio && (off == 16'h0004);
    wire a_uart_rx    = sel_mmio && (off == 16'h0008);
    wire a_gpio_led   = sel_mmio && (off == 16'h1000);
    wire a_gpio_sw    = sel_mmio && (off == 16'h1004);
    wire a_seg7_lo    = sel_mmio && (off == 16'h1008);
    wire a_seg7_hi    = sel_mmio && (off == 16'h100C);
    wire a_kbd_data   = sel_mmio && (off == 16'h1010);
    wire a_kbd_stat   = sel_mmio && (off == 16'h1014);
    wire a_perf_cyc   = sel_mmio && (off == 16'h2000);
    wire a_perf_ret   = sel_mmio && (off == 16'h2004);
    wire a_perf_br    = sel_mmio && (off == 16'h2008);
    wire a_perf_mp    = sel_mmio && (off == 16'h200C);
    wire a_perf_sdiv  = sel_mmio && (off == 16'h2010);
    wire a_perf_slu   = sel_mmio && (off == 16'h2014);
    wire a_perf_clr   = sel_mmio && (off == 16'h2018);
    wire a_perf_fp    = sel_mmio && (off == 16'h201C);
    wire a_mac_ctrl   = sel_mmio && (off == 16'h3000);
    wire a_mac_a      = sel_mmio && (off == 16'h3004);
    wire a_mac_b      = sel_mmio && (off == 16'h3008);
    wire a_mac_len    = sel_mmio && (off == 16'h300C);
    wire a_mac_res    = sel_mmio && (off == 16'h3010);
    wire a_mac_stat   = sel_mmio && (off == 16'h3014);

    // ---- Write routing -------------------------------------------------------
    assign ibram_addr    = addr[AW+1:2];
    assign dbram_addr    = addr[AW+1:2];
    assign dbram_we      = (we && sel_dbram) ? wstrb : 4'b0000;
    assign dbram_wdata   = wdata;

    assign mmio_wdata    = wdata;
    assign uart_tx_we    = we && a_uart_tx;
    assign gpio_led_we   = we && a_gpio_led;
    assign seg7_lo_we    = we && a_seg7_lo;
    assign seg7_hi_we    = we && a_seg7_hi;
    assign perf_clear_we = we && a_perf_clr;
    assign mac_ctrl_we   = we && a_mac_ctrl;
    assign mac_a_base_we = we && a_mac_a;
    assign mac_b_base_we = we && a_mac_b;
    assign mac_len_we    = we && a_mac_len;

    // Read side effects (fire once: MEM-stage instructions are never replayed)
    assign uart_rx_re    = re && a_uart_rx;
    assign kbd_re        = re && a_kbd_data;

    // ---- MMIO read mux (MEM stage, combinational) ------------------------------
    reg [31:0] mmio_rdata;
    always @(*) begin
        mmio_rdata = 32'd0;
        if (a_uart_stat) mmio_rdata = uart_status;
        if (a_uart_rx)   mmio_rdata = uart_rx_data;
        if (a_gpio_led)  mmio_rdata = gpio_led;
        if (a_gpio_sw)   mmio_rdata = gpio_sw;
        if (a_seg7_lo)   mmio_rdata = seg7_lo;
        if (a_seg7_hi)   mmio_rdata = seg7_hi;
        if (a_kbd_data)  mmio_rdata = kbd_data;
        if (a_kbd_stat)  mmio_rdata = kbd_status;
        if (a_perf_cyc)  mmio_rdata = perf_cycles;
        if (a_perf_ret)  mmio_rdata = perf_instret;
        if (a_perf_br)   mmio_rdata = perf_branches;
        if (a_perf_mp)   mmio_rdata = perf_mispreds;
        if (a_perf_sdiv) mmio_rdata = perf_stall_div;
        if (a_perf_slu)  mmio_rdata = perf_stall_lu;
        if (a_perf_fp)   mmio_rdata = perf_fp_ops;
        if (a_mac_a)     mmio_rdata = mac_a_base;
        if (a_mac_b)     mmio_rdata = mac_b_base;
        if (a_mac_len)   mmio_rdata = mac_len;
        if (a_mac_res)   mmio_rdata = mac_result;
        if (a_mac_stat)  mmio_rdata = mac_status;
    end

    // ---- MEM -> WB alignment registers -----------------------------------------
    reg        wb_sel_ibram, wb_sel_dbram;
    reg [31:0] wb_mmio_rdata;

    always @(posedge clk) begin
        if (reset) begin
            wb_sel_ibram  <= 1'b0;
            wb_sel_dbram  <= 1'b0;
            wb_mmio_rdata <= 32'd0;
        end else begin
            wb_sel_ibram  <= sel_ibram;
            wb_sel_dbram  <= sel_dbram;
            wb_mmio_rdata <= mmio_rdata;
        end
    end

    // ---- WB read-return mux ---------------------------------------------------
    assign rdata_wb = wb_sel_dbram ? dbram_rdata :
                      wb_sel_ibram ? ibram_rdata :
                                     wb_mmio_rdata;

endmodule
