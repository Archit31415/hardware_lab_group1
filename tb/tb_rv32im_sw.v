// ============================================================================
// tb_rv32im_sw.v
// Program-image testbench: runs compiled C / assembly on rv32im_soc_top.
//
// Plusargs:
//   +HEX=<file>        $readmemh image for the instruction BRAM (base 0x0)
//   +MAX_CYCLES=<n>    timeout (default 2,000,000)
//   +TRACE             print every retired instruction
//   +VCD               dump waves to tb_rv32im_sw.vcd
//   +SW=<hex>          value driven on the board switches (default 0)
//
// Compile-time options: -DTB_RADIX2 (radix-2 divider), -DTB_NO_BPRED
// (branch prediction off) for benchmarking.
//
// The SoC runs with CLKS_PER_BIT = 4. Everything the program sends over
// the UART is decoded here and printed. The program ends by storing
// (code << 1) | 1 to the unmapped address 0xFFFF_FFF0, which is snooped:
// 1 => PASS, anything else => FAIL with exit code = value >> 1.
// ============================================================================
`timescale 1ns / 1ps

module tb_rv32im_sw;

`ifdef TB_RADIX2
    localparam USE_RADIX4 = 0;
`else
    localparam USE_RADIX4 = 1;
`endif
`ifdef TB_NO_BPRED
    localparam USE_BPRED  = 0;
`else
    localparam USE_BPRED  = 1;
`endif
    localparam CPB        = 4;
    localparam MEM_WORDS  = 4096;
    localparam [31:0] TOHOST = 32'hFFFF_FFF0;

    reg         clk   = 1'b0;
    reg         rst_n = 1'b0;
    reg  [15:0] sw    = 16'd0;
    wire        uart_tx;
    wire [15:0] led;

    always #5 clk = ~clk;

    rv32im_soc_top #(
        .USE_RADIX4   (USE_RADIX4),
        .USE_BPRED    (USE_BPRED),
        .CLKS_PER_BIT (CPB)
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
    // UART console decoder (8N1)
    // ------------------------------------------------------------------------
    reg [7:0] rx_byte;
    integer   rx_i;
    initial begin
        forever begin
            @(negedge uart_tx);
            repeat (CPB / 2) @(posedge clk);
            if (uart_tx == 1'b0) begin
                for (rx_i = 0; rx_i < 8; rx_i = rx_i + 1) begin
                    repeat (CPB) @(posedge clk);
                    rx_byte[rx_i] = uart_tx;
                end
                repeat (CPB) @(posedge clk);
                $write("%c", rx_byte);
            end
        end
    end

    // ------------------------------------------------------------------------
    // Monitors
    // ------------------------------------------------------------------------
    integer    cycle   = 0;
    integer    retired = 0;
    reg        done    = 1'b0;
    reg [31:0] tohost  = 32'd0;
    reg        trace   = 1'b0;

    // Metrics captured at the end-of-test store (before the UART drain and the
    // halt loop in exit() add cycles that are not part of the program)
    integer    end_cycle, end_retired;
    reg [31:0] end_br, end_mp, end_sdiv, end_slu;

    always @(posedge clk) begin
        if (rst_n) begin
            cycle <= cycle + 1;
            if (dut.u_core.retire_valid) begin
                retired <= retired + 1;
                if (trace)
                    $display("[%0d] retire pc=0x%08h inst=0x%08h", cycle, dut.u_core.retire_pc,
                             dut.u_ibram.mem[dut.u_core.retire_pc[13:2]]);
            end
            if (dut.u_core.dmem_we) begin
                if (dut.u_core.dmem_addr == TOHOST && !done) begin
                    tohost      <= dut.u_core.dmem_wdata;
                    done        <= 1'b1;
                    end_cycle   <= cycle;
                    end_retired <= retired;
                    end_br      <= dut.u_perf.branches;
                    end_mp      <= dut.u_perf.mispreds;
                    end_sdiv    <= dut.u_perf.stall_div;
                    end_slu     <= dut.u_perf.stall_lu;
                end else if (!(dut.u_core.dmem_addr[31:14] == 18'h04000) &&
                             !(dut.u_core.dmem_addr[31:16] == 16'h4000)) begin
                    $display("\n[TB] WARNING: store to non-writable address 0x%08h ignored",
                             dut.u_core.dmem_addr);
                end
            end
        end
    end

    // ------------------------------------------------------------------------
    // Main sequence
    // ------------------------------------------------------------------------
    reg [1023:0] hex_file;
    reg [15:0]   sw_val;
    integer      max_cycles;
    integer      k;

    initial begin
        if (!$value$plusargs("HEX=%s", hex_file)) begin
            $display("[TB] ERROR: no program image, use +HEX=<file>");
            $finish;
        end
        if (!$value$plusargs("MAX_CYCLES=%d", max_cycles))
            max_cycles = 2000000;
        if ($value$plusargs("SW=%h", sw_val))
            sw = sw_val;
        trace = $test$plusargs("TRACE");
        if ($test$plusargs("VCD")) begin
            $dumpfile("tb_rv32im_sw.vcd");
            $dumpvars(0, tb_rv32im_sw);
        end

        #1;
        $readmemh(hex_file, dut.u_ibram.mem);

        repeat (4) @(posedge clk);
        rst_n = 1'b1;

        while (!done && cycle < max_cycles)
            @(posedge clk);
        repeat (4 * 10 * CPB) @(posedge clk);       // let the last UART frame drain

        $display("");
        $display("--------------------------------------------------------------");
        $display("Config: USE_RADIX4=%0d USE_BPRED=%0d", USE_RADIX4, USE_BPRED);
        if (!done) begin
            end_cycle = cycle;   end_retired = retired;
            end_br    = dut.u_perf.branches;  end_mp  = dut.u_perf.mispreds;
            end_sdiv  = dut.u_perf.stall_div; end_slu = dut.u_perf.stall_lu;
        end
        $display("Cycles: %0d  Retired: %0d  CPI: %0d.%02d   LEDs: 0x%04h", end_cycle, end_retired,
                 end_retired ? (end_cycle * 100 / end_retired) / 100 : 0,
                 end_retired ? (end_cycle * 100 / end_retired) % 100 : 0, led);
        $display("Perf  : branches %0d, mispredicts %0d, div stalls %0d, load-use stalls %0d",
                 end_br, end_mp, end_sdiv, end_slu);
        if (!done)
            $display("*** TIMEOUT after %0d cycles (PC = 0x%08h) ***", cycle, dut.u_core.pc);
        else if (tohost == 32'd1)
            $display("*** PASS ***");
        else
            $display("*** FAIL (exit code %0d) ***", tohost >> 1);
        $display("--------------------------------------------------------------");
        $finish;
    end

endmodule
