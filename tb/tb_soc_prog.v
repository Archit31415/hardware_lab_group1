// ============================================================================
// tb_soc_prog.v
// Program testbench: runs a compiled mem_generator program on rv32im_soc_top
// exactly as the FPGA does - the instruction and data BRAMs are initialised
// from imem.hex / dmem.hex through the SoC's IMEM_INIT / DMEM_INIT
// parameters ($readmemh at time 0, the same mechanism Vivado uses to build
// the BRAM contents of the bitstream).
//
// Parameters (xelab -generic_top "NAME=value"):
//   USE_RADIX4   : 1 = radix-4 dividers (DIV 16 / FDIV.S 13 iterations), 0 = radix-2
//   USE_BPRED    : 1 = dynamic branch prediction, 0 = static not-taken
//   CLKS_PER_BIT : UART bit time in clocks (4 in simulation, 868 on the board)
//   SW_VALUE     : value on the slide switches sw[15:0] (demo_suite: SW[2:0]
//                  selects the test, SW[15] = 1 single-shot)
//   MAX_CYCLES   : timeout
// Plusargs (xsim -testplusarg): SW=<hex> overrides SW_VALUE,
//   MAX_CYCLES=<n> overrides MAX_CYCLES, TRACE prints every retired PC.
//
// Everything the program prints over the UART is decoded (8N1) and echoed.
// The program ends by storing (code << 1) | 1 to the unmapped address
// 0xFFFF_FFF0 (crt0.S soc_exit); code 0 => "*** PASS ***", else FAIL.
// ============================================================================
`timescale 1ns / 1ps

module tb_soc_prog #(
    parameter USE_RADIX4   = 1,
    parameter USE_BPRED    = 1,
    parameter CLKS_PER_BIT = 4,
    parameter SW_VALUE     = 32'h8000,
    parameter MAX_CYCLES   = 5000000,
    parameter IMEM_FILE    = "imem.hex",
    parameter DMEM_FILE    = "dmem.hex"
);

    localparam [31:0] TOHOST = 32'hFFFF_FFF0;

    reg         clk   = 1'b0;
    reg         rst_n = 1'b0;
    reg  [15:0] sw    = SW_VALUE;
    wire        uart_tx;
    wire [15:0] led;

    always #5 clk = ~clk;                       // 100 MHz

    rv32im_soc_top #(
        .USE_RADIX4   (USE_RADIX4),
        .USE_BPRED    (USE_BPRED),
        .CLKS_PER_BIT (CLKS_PER_BIT),
        .IMEM_INIT    (IMEM_FILE),
        .DMEM_INIT    (DMEM_FILE)
    ) dut (
        .clk     (clk),
        .rst_n   (rst_n),
        .uart_rx (1'b1),
        .uart_tx (uart_tx),
        .sw      (sw),
        .led     (led),
        .ps2_clk (1'b1),
        .ps2_data(1'b1),
        .seg     (),
        .dp      (),
        .an      ()
    );

    // ------------------------------------------------------------------------
    // UART console decoder (8N1): sample each bit in its middle
    // ------------------------------------------------------------------------
    integer    uart_chars = 0;
    integer    ub;
    reg  [7:0] uart_byte;

    initial begin
        forever begin
            @(negedge uart_tx);
            repeat (CLKS_PER_BIT / 2) @(posedge clk);
            if (uart_tx == 1'b0) begin
                for (ub = 0; ub < 8; ub = ub + 1) begin
                    repeat (CLKS_PER_BIT) @(posedge clk);
                    uart_byte[ub] = uart_tx;
                end
                repeat (CLKS_PER_BIT) @(posedge clk);      // stop bit
                if (uart_byte != 8'h0D)
                    $write("%c", uart_byte);
                uart_chars = uart_chars + 1;
            end
        end
    end

    // ------------------------------------------------------------------------
    // Run control, completion snoop, timeout
    // ------------------------------------------------------------------------
    integer    cycle = 0;
    integer    max_cycles;
    reg        done  = 1'b0;
    reg [31:0] tohost;
    reg [31:0] sw_arg;
    reg        trace = 1'b0;

    always @(posedge clk) begin
        if (rst_n) begin
            cycle <= cycle + 1;
            if (trace && dut.u_core.retire_valid)
                $display("[%0d] retire pc=0x%08h", cycle, dut.u_core.retire_pc);
            if (!done && dut.u_core.dmem_we && dut.u_core.dmem_addr == TOHOST) begin
                done   <= 1'b1;
                tohost <= dut.u_core.dmem_wdata;
            end
        end
    end

    // x.yy ratio printer
    task print_ratio;
        input [8*40-1:0] label; input integer num, den;
        integer r;
        begin
            r = (den == 0) ? 0 : (num * 100) / den;
            $display("  %0s %0d.%02d", label, r / 100, r % 100);
        end
    endtask

    initial begin
        max_cycles = MAX_CYCLES;
        if ($value$plusargs("MAX_CYCLES=%d", max_cycles)) ;
        if ($value$plusargs("SW=%h", sw_arg))
            sw = sw_arg[15:0];
        trace = $test$plusargs("TRACE");

        $display("==============================================================");
        $display("tb_soc_prog: %0s / %0s", IMEM_FILE, DMEM_FILE);
        $display("Config: USE_RADIX4=%0d USE_BPRED=%0d CLKS_PER_BIT=%0d SW=0x%04h",
                 USE_RADIX4, USE_BPRED, CLKS_PER_BIT, sw);
        $display("==============================================================");

        repeat (5) @(posedge clk);
        rst_n = 1'b1;

        while (!done && cycle < max_cycles)
            @(posedge clk);
        // crt0 drains the UART before signalling; allow the last frame to settle
        repeat (12 * CLKS_PER_BIT) @(posedge clk);

        $display("");
        $display("--------------------------------------------------------------");
        $display("Cycles: %0d  Instret: %0d  LEDs: 0x%04h  UART chars: %0d",
                 dut.u_perf.cycles, dut.u_perf.instret, led, uart_chars);
        print_ratio("CPI (since last PERF_CLEAR):", dut.u_perf.cycles, dut.u_perf.instret);
        $display("Perf (since last PERF_CLEAR): branches %0d, mispredicts %0d, div stalls %0d, load-use stalls %0d, FP ops %0d",
                 dut.u_perf.branches, dut.u_perf.mispreds, dut.u_perf.stall_div,
                 dut.u_perf.stall_lu, dut.u_perf.fp_ops);
        if (!done)
            $display("*** TIMEOUT after %0d cycles (PC = 0x%08h) ***", cycle, dut.u_core.pc);
        else if (tohost == 32'd1)
            $display("*** PASS *** (%0d cycles from reset)", cycle);
        else
            $display("*** FAIL *** (exit code %0d, %0d cycles from reset)", tohost >> 1, cycle);
        $display("--------------------------------------------------------------");
        $finish;
    end

endmodule
