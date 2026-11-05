// ============================================================================
// tb_mac_accel.v
// Self-checking module-level testbench for mac_accel.v, driven through its
// register interface with the real dual-port Data BRAM on port B.
//
//   T1  7-element slice of an OCR neuron (real weights x real pixels), dumped
//       to VCD for the timing diagram
//   T2  all 16 layer-1 neurons x 10 test digits (64-element dot products),
//       latency must be exactly 2N + 3 cycles
//   T3  int16 corners; upper halves of the words must be ignored
//   T4  N = 0, accumulate across runs, start while busy, clear during a run
//   T5  FP32 mode: [1,2,3,4] . [0.5,1.5,-1,2] = 8.5
//   T6  500 random integer runs against a reference model
//
// mac_ocr_vectors.hex: words 0..1023 = mlp_w1, 1024..1663 = mlp_test_digits.
// Run with tb/ as the working directory. Prints ALL MAC TESTS PASSED.
// ============================================================================
`timescale 1ns / 1ps

module tb_mac_accel;

    localparam AW = 12, W1 = 0, DIG = 1024, SCR_A = 2048, SCR_B = 3072;
    localparam [31:0] DBASE = 32'h1000_0000;

    reg         clk = 1'b0, reset = 1'b1;
    reg         ctrl_we = 0, a_base_we = 0, b_base_we = 0, len_we = 0;
    reg  [31:0] wdata = 0;
    wire [31:0] a_base_rdata, b_base_rdata, len_rdata, result_rdata, status_rdata;
    wire        mac_busy;
    wire [AW-1:0] bram_addr;
    wire [31:0]   bram_rdata;

    mac_accel #(.AW(AW)) dut (
        .clk(clk), .reset(reset),
        .ctrl_we(ctrl_we), .a_base_we(a_base_we), .b_base_we(b_base_we), .len_we(len_we),
        .wdata(wdata),
        .a_base_rdata(a_base_rdata), .b_base_rdata(b_base_rdata), .len_rdata(len_rdata),
        .result_rdata(result_rdata), .status_rdata(status_rdata), .mac_busy(mac_busy),
        .bram_addr(bram_addr), .bram_rdata(bram_rdata)
    );

    // Port A is the CPU's; here it stays idle and the array is preloaded directly
    data_bram_dp #(.DEPTH(1 << AW), .AW(AW), .INIT_FILE("mac_ocr_vectors.hex")) u_ram (
        .clk(clk), .addr_a({AW{1'b0}}), .we_a(4'b0000), .wdata_a(32'd0), .rdata_a(),
        .addr_b(bram_addr), .rdata_b(bram_rdata)
    );

    always #20 clk = ~clk;                       // 25 MHz, the board clock

    integer errors = 0, checks = 0;
    task check(input [31:0] got, input [31:0] exp, input [8*40-1:0] name);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL %0s: got %0d (0x%08h), expected %0d (0x%08h)",
                         name, $signed(got), got, $signed(exp), exp);
            end
        end
    endtask

    // One-cycle register write, as the MMIO bus performs it
    task wr(input integer sel, input [31:0] v);
        begin
            @(negedge clk);
            wdata = v;
            ctrl_we = (sel == 0); a_base_we = (sel == 1);
            b_base_we = (sel == 2); len_we = (sel == 3);
            @(negedge clk);
            ctrl_we = 0; a_base_we = 0; b_base_we = 0; len_we = 0;
        end
    endtask

    // Configure and start a run; lat = clock edges from the one that accepts
    // the MAC_CTRL write to the one that sets done
    integer lat;
    task run(input integer a, input integer b, input integer n, input [31:0] ctrl);
        begin
            wr(1, DBASE + 4 * a);
            wr(2, DBASE + 4 * b);
            wr(3, n);
            @(negedge clk);
            wdata = ctrl | 32'd1; ctrl_we = 1;
            @(negedge clk);
            ctrl_we = 0; lat = 0;
            while (!status_rdata[1]) begin @(negedge clk); lat = lat + 1; end
        end
    endtask

    // Reference model: 16x16 signed products summed modulo 2^32
    function [31:0] ref_dot(input integer a, input integer b, input integer n);
        integer i;
        reg signed [15:0] x, y;
        reg signed [31:0] p;
        reg [31:0] s;
        begin
            s = 0;
            for (i = 0; i < n; i = i + 1) begin
                x = u_ram.mem[a + i][15:0];
                y = u_ram.mem[b + i][15:0];
                p = x * y;                       // signed 32-bit product
                s = s + p;
            end
            ref_dot = s;
        end
    endfunction

    integer j, d, i, n, seed = 32'h0C0FFEE;
    reg [31:0] first;

    initial begin
        $dumpfile("tb_mac_accel.vcd");
        $dumpvars(0, tb_mac_accel);
        repeat (3) @(negedge clk);
        reset = 0;

        // T1: neuron 0, digit 4, inputs 25..31 (the timing-diagram run)
        run(W1 + 25, DIG + 4 * 64 + 25, 7, 0);
        check(result_rdata, ref_dot(W1 + 25, DIG + 4 * 64 + 25, 7), "T1 OCR slice");
        check(lat, 2 * 7 + 3, "T1 latency 2N+3");
        check(status_rdata, 32'b010, "T1 status done");
        repeat (4) @(negedge clk);               // idle tail for the waveform
        $dumpoff;

        // T2: every layer-1 dot product of the classifier
        for (d = 0; d < 10; d = d + 1)
            for (j = 0; j < 16; j = j + 1) begin
                run(W1 + 64 * j, DIG + 64 * d, 64, 0);
                check(result_rdata, ref_dot(W1 + 64 * j, DIG + 64 * d, 64), "T2 neuron");
                check(lat, 2 * 64 + 3, "T2 latency 2N+3");
            end

        // T3: corners, with junk in the unused upper half of each word
        u_ram.mem[SCR_A]     = 32'hABCD_8000;  u_ram.mem[SCR_B]     = 32'h1234_8000;
        u_ram.mem[SCR_A + 1] = 32'hFFFF_7FFF;  u_ram.mem[SCR_B + 1] = 32'h0000_8000;
        u_ram.mem[SCR_A + 2] = 32'h5555_FFFF;  u_ram.mem[SCR_B + 2] = 32'hAAAA_FFFF;
        run(SCR_A, SCR_B, 3, 0);
        check(result_rdata, 32'h4000_0000 - 32'h3FFF_8000 + 32'd1, "T3 int16 corners");

        // T4: N = 0, accumulate, start while busy, clear during a run
        run(SCR_A, SCR_B, 0, 0);
        check(result_rdata, 0, "T4 N=0 result");
        run(W1, DIG, 64, 0);
        first = result_rdata;
        run(W1, DIG, 64, 32'b1000);
        check(result_rdata, first + first, "T4 accumulate");
        wr(3, 64);
        wr(0, 32'b0001);
        repeat (10) @(negedge clk);
        wr(1, DBASE + 4 * SCR_A);                // moved base: restart would change the sum
        wr(0, 32'b0001);                         // must be ignored while busy
        while (!status_rdata[1]) @(negedge clk);
        check(result_rdata, first, "T4 start ignored");
        wr(1, DBASE + 4 * W1);
        wr(0, 32'b0001);
        repeat (20) @(negedge clk);
        wr(0, 32'b0010);
        @(negedge clk);
        check(status_rdata, 0, "T4 clear aborts");
        check(result_rdata, 0, "T4 clear result");
        check(mac_busy, 0, "T4 clear busy");

        // T5: FP32 mode
        u_ram.mem[SCR_A]     = 32'h3F80_0000;  u_ram.mem[SCR_B]     = 32'h3F00_0000;
        u_ram.mem[SCR_A + 1] = 32'h4000_0000;  u_ram.mem[SCR_B + 1] = 32'h3FC0_0000;
        u_ram.mem[SCR_A + 2] = 32'h4040_0000;  u_ram.mem[SCR_B + 2] = 32'hBF80_0000;
        u_ram.mem[SCR_A + 3] = 32'h4080_0000;  u_ram.mem[SCR_B + 3] = 32'h4000_0000;
        run(SCR_A, SCR_B, 4, 32'b0100);
        check(result_rdata, 32'h4108_0000, "T5 FP32 8.5");
        check(status_rdata, 32'b110, "T5 status fp");
        check(lat, 2 * 4 + 3, "T5 latency 2N+3");

        // T6: random vectors and lengths
        for (i = 0; i < 500; i = i + 1) begin
            n = $unsigned($random(seed)) % 200 + 1;
            for (j = 0; j < n; j = j + 1) begin
                u_ram.mem[SCR_A + j] = $random(seed);
                u_ram.mem[SCR_B + j] = $random(seed);
            end
            run(SCR_A, SCR_B, n, 0);
            check(result_rdata, ref_dot(SCR_A, SCR_B, n), "T6 random");
            check(lat, 2 * n + 3, "T6 latency 2N+3");
        end

        if (errors == 0) $display("ALL MAC TESTS PASSED (%0d checks)", checks);
        else             $display("MAC TESTS FAILED: %0d of %0d checks", errors, checks);
        $finish;
    end

    initial begin
        #50_000_000;
        $display("TIMEOUT");
        $finish;
    end

endmodule
