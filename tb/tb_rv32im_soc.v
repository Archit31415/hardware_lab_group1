// ============================================================================
// tb_rv32im_soc.v
// Self-checking SoC testbench.
//
// Two SoC instances run the SAME machine-code program side by side:
//   dut_r4 : USE_RADIX4 = 1 (16-iteration divider)
//   dut_r2 : USE_RADIX4 = 0 (32-iteration divider)
// Both have the branch predictor enabled and CLKS_PER_BIT = 4 (fast UART).
//
// Program (machine code built with tb/rv_asm.vh):
//   3. Branch predictor : 16-iteration loop -> PERF_BRANCHES == 16,
//                          PERF_MISPREDS == 2 (warm-up + exit), and the loop
//                          costs exactly 32 + 2*2 + 1 cycles between counter
//                          reads (all other iterations are 0-penalty hits).
//                          T,N,N branch -> BHT gates a stale BTB entry.
//                          Call/return loop -> the RAS predicts every return.
//   1. Divider          : GCD(1071, 462) = 21 with REMU, PERF_STALL_DIV
//                          = 3 x 18 (radix-4) vs 3 x 34 (radix-2) cycles;
//                          x/0 and INT_MIN/-1 resolve with 0 stall cycles.
//   2. MAC              : 8-element dot product in software and on the MMIO
//                          accelerator; results must match; speedup printed.
//                          Also accumulate-across-runs and clear.
//   4. UART & GPIO      : receive a byte sent by the testbench, read the
//                          switches, write pass flags to the LEDs, transmit
//                          "PASS\n" (or "FAIL\n") polling UART_STATUS.
//   +  I-BRAM           : stores to 0x0000_xxxx are ignored, loads read code.
//
// The program also evaluates its own results: each failed check sets a bit
// in x31; LED[4:0] = passing test groups, LED[15:8] = sw[7:0].
// The testbench additionally checks every value stored to the signature
// area (0x1000_2000), the UART text, the LED pins and the cycle relations.
// End of test: a store to the unmapped address 0xFFFF_FFF0 (snooped here).
// ============================================================================
`timescale 1ns / 1ps

module tb_rv32im_soc;

    `include "rv32im_defs.vh"

    localparam IMEM_WORDS = 4096;
    localparam MAX_SIG    = 256;
    localparam CPB        = 4;                    // UART clocks per bit
    localparam MAX_CYCLES = 20000;
    localparam [31:0] TOHOST  = 32'hFFFF_FFF0;
    localparam [15:0] SW_VAL  = 16'hA5C3;
    localparam [7:0]  RX_BYTE = 8'h5A;
    localparam SIG_WORD   = 32'h2000 >> 2;        // 0x1000_2000 in Data BRAM

    // Divider stall cycles per normal DIV-class instruction
    localparam STALL_R4 = 18;
    localparam STALL_R2 = 34;

    // Test-group failure bits (x31) / LED pass flags
    localparam [11:0] F_DIV = 12'h001, F_MAC = 12'h002, F_BP = 12'h004,
                      F_IO  = 12'h008, F_RAS = 12'h010;

    // ------------------------------------------------------------------------
    // Clock, reset, board I/O
    // ------------------------------------------------------------------------
    reg clk   = 1'b0;
    reg rst_n = 1'b0;
    always #5 clk = ~clk;

    reg  [15:0] sw       = SW_VAL;
    reg         uart_line = 1'b1;              // testbench -> SoC RX
    wire        tx_r4, tx_r2;
    wire [15:0] led_r4, led_r2;

    rv32im_soc_top #(.USE_RADIX4(1), .USE_BPRED(1), .CLKS_PER_BIT(CPB)) dut_r4 (
        .clk(clk), .rst_n(rst_n), .uart_rx(uart_line), .uart_tx(tx_r4), .sw(sw), .led(led_r4),
        .ps2_clk(1'b1), .ps2_data(1'b1), .seg(), .dp(), .an()
    );

    rv32im_soc_top #(.USE_RADIX4(0), .USE_BPRED(1), .CLKS_PER_BIT(CPB)) dut_r2 (
        .clk(clk), .rst_n(rst_n), .uart_rx(uart_line), .uart_tx(tx_r2), .sw(sw), .led(led_r2),
        .ps2_clk(1'b1), .ps2_data(1'b1), .seg(), .dp(), .an()
    );

    uart_sink #(.CPB(CPB)) sink_r4 (.clk(clk), .rx(tx_r4));
    uart_sink #(.CPB(CPB)) sink_r2 (.clk(clk), .rx(tx_r2));

    // ------------------------------------------------------------------------
    // Program builder
    // ------------------------------------------------------------------------
    reg [31:0] imem [0:IMEM_WORDS-1];
    `include "rv_asm.vh"

    // Signature kinds: 0 = same expected value on both SoCs,
    //                  1 = radix-dependent (sig_exp = radix-4, sig_exp2 = radix-2),
    //                  2 = recorded only (cycle counts)
    reg [1:0]  sig_kind [0:MAX_SIG-1];
    reg [31:0] sig_exp2 [0:MAX_SIG-1];

    task chk2;
        input [4:0] r; input [31:0] exp_r4, exp_r2; input [255:0] name;
        begin
            sig_kind[sig_idx] = 2'd1;
            sig_exp2[sig_idx] = exp_r2;
            chk(r, exp_r4, name);
        end
    endtask

    task rec;
        input [4:0] r; input [255:0] name;
        begin
            sig_kind[sig_idx] = 2'd2;
            chk(r, 32'd0, name);
        end
    endtask

    // Program-side self check: if (r != val) x31 |= fbit   (uses x28 as temp)
    task expect_imm;
        input [4:0] r; input [31:0] val; input [11:0] fbit;
        begin
            li(5'd28, val);
            op_br(BEQ, r, 5'd28, 13'd8);
            op_i(OR, 5'd31, 5'd31, fbit);
        end
    endtask

    task perf_clear;
        begin
            op_i(ADD, 5'd7, 5'd0, 12'd1);
            op_st(SW, 5'd7, 5'd9, 12'h018);              // PERF_CLEAR = 1
        end
    endtask

    // Poll UART_STATUS.tx_busy, then send one character
    task uart_putc;
        input [7:0] c;
        begin
            op_ld(LW, 5'd5, 5'd26, 12'h004);
            op_i(AND, 5'd5, 5'd5, 12'd1);
            op_br(BNE, 5'd5, 5'd0, -13'sd8);
            op_i(ADD, 5'd6, 5'd0, {4'd0, c});
            op_st(SW, 5'd6, 5'd26, 12'h000);
        end
    endtask

    // Poll MAC_STATUS.done
    task mac_wait;
        begin
            op_ld(LW, 5'd13, 5'd8, 12'h014);
            op_i(AND, 5'd13, 5'd13, 12'd2);
            op_br(BEQ, 5'd13, 5'd0, -13'sd8);
        end
    endtask

    // Test vectors (16-bit signed, stored one per 32-bit word)
    reg signed [31:0] vec_a [0:7];
    reg signed [31:0] vec_b [0:7];
    reg        [31:0] dot_exp;
    integer           fail_br_idx, end_jal_idx, pass_idx, end_idx;

    task build_program;
        integer k;
        begin
            pc_idx  = 0;
            sig_idx = 0;
            for (k = 0; k < IMEM_WORDS; k = k + 1) begin
                imem[k]    = NOP;
                poison[k]  = 1'b0;
                gap_exp[k] = 0;
            end
            for (k = 0; k < MAX_SIG; k = k + 1) begin
                sig_exp[k]  = 32'd0;
                sig_exp2[k] = 32'd0;
                sig_kind[k] = 2'd0;
                sig_name[k] = "";
            end

            vec_a[0] = 100;    vec_b[0] = 3;
            vec_a[1] = -200;   vec_b[1] = 5;
            vec_a[2] = 300;    vec_b[2] = -7;
            vec_a[3] = -400;   vec_b[3] = 9;
            vec_a[4] = 32767;  vec_b[4] = 2;
            vec_a[5] = -32768; vec_b[5] = 2;
            vec_a[6] = 7;      vec_b[6] = -32768;
            vec_a[7] = -1;     vec_b[7] = 32767;
            dot_exp = 0;
            for (k = 0; k < 8; k = k + 1)
                dot_exp = dot_exp + vec_a[k] * vec_b[k];

            // ---------------- Setup ----------------------------------------
            emit(enc_u(LUI, 5'd11, 20'h10002));   // x11 = 0x1000_2000 signature
            emit(enc_u(LUI, 5'd10, 20'h10001));   // x10 = 0x1000_1000 data
            emit(enc_u(LUI, 5'd9,  20'h40002));   // x9  = PERF base
            emit(enc_u(LUI, 5'd8,  20'h40003));   // x8  = MAC base
            emit(enc_u(LUI, 5'd26, 20'h40000));   // x26 = UART base
            emit(enc_u(LUI, 5'd27, 20'h40001));   // x27 = GPIO base
            op_i(ADD, 5'd31, 5'd0, 12'd0);        // x31 = failure bits

            // ---------------- 3a. Branch predictor training loop -------------
            // Placed first so its BHT/BTB entries start from the reset state.
            op_i(ADD, 5'd5, 5'd0, 12'd0);
            op_i(ADD, 5'd6, 5'd0, 12'd16);
            perf_clear;
            op_ld(LW, 5'd20, 5'd9, 12'h000);              // cycles before
            op_i(ADD, 5'd5, 5'd5, 12'd1);                 // L:
            op_br(BNE, 5'd5, 5'd6, -13'sd4);              //   bne L
            op_ld(LW, 5'd21, 5'd9, 12'h000);              // cycles after
            op_ld(LW, 5'd22, 5'd9, 12'h008);              // PERF_BRANCHES
            op_ld(LW, 5'd23, 5'd9, 12'h00C);              // PERF_MISPREDS
            op_r(F7_SUB_SRA, ADD, 5'd24, 5'd21, 5'd20);
            chk(5'd22, 32'd16, "bp loop branches");
            chk(5'd23, 32'd2,  "bp loop mispreds");
            chk(5'd24, 32'd37, "bp loop cycles");
            expect_imm(5'd22, 32'd16, F_BP);
            expect_imm(5'd23, 32'd2,  F_BP);
            expect_imm(5'd24, 32'd37, F_BP);

            // ---------------- 3c. Cascaded BHT gate -------------------------
            // beq pattern T,N,N: after the first (taken) execution the BTB
            // holds a valid entry, but once the BHT counter drops back to
            // weakly-not-taken the BTB target must NOT be used.
            //   beq : T (mispred), N (mispred), N (hit, BHT gates BTB)
            //   bne : T (mispred), T (hit), N (mispred)       -> 4 mispreds
            perf_clear;
            op_i(ADD, 5'd5, 5'd0, 12'd0);
            op_i(ADD, 5'd6, 5'd0, 12'd3);
            op_i(ADD, 5'd7, 5'd0, 12'd0);
            op_br(BEQ, 5'd5, 5'd0, 13'd8);                // L3: beq x5, 0, +8
            op_i(ADD, 5'd7, 5'd7, 12'd1);
            op_i(ADD, 5'd5, 5'd5, 12'd1);
            op_br(BNE, 5'd5, 5'd6, -13'sd12);             //     bne L3
            op_ld(LW, 5'd22, 5'd9, 12'h008);
            op_ld(LW, 5'd23, 5'd9, 12'h00C);
            chk(5'd7,  32'd2, "bht gate result");
            chk(5'd22, 32'd6, "bht gate branches");
            chk(5'd23, 32'd4, "bht gate mispreds");
            expect_imm(5'd23, 32'd4, F_BP);

            // ---------------- 3b. Call / return (RAS) ----------------------
            perf_clear;
            op_i(ADD, 5'd5, 5'd0, 12'd0);
            op_i(ADD, 5'd6, 5'd0, 12'd4);
            op_i(ADD, 5'd7, 5'd0, 12'd0);
            emit(enc_j(5'd1, 21'd16));                    // L2:    jal ra, F
            op_i(ADD, 5'd5, 5'd5, 12'd1);                 // L2+4
            op_br(BNE, 5'd5, 5'd6, -13'sd8);              // L2+8:  bne L2
            emit(enc_j(5'd0, 21'd12));                    // L2+12: j OVER
            op_i(ADD, 5'd7, 5'd7, 12'd3);                 // L2+16: F
            emit(enc_i(JALR, 3'b000, 5'd0, 5'd1, 12'd0)); // L2+20: ret
            op_ld(LW, 5'd22, 5'd9, 12'h008);              // L2+24: OVER
            op_ld(LW, 5'd23, 5'd9, 12'h00C);
            chk(5'd7,  32'd12, "ras call result");
            chk(5'd22, 32'd4,  "ras branches");
            chk(5'd23, 32'd4,  "ras mispreds");           // jal x1, bne x2, j: 0 for ret
            expect_imm(5'd7,  32'd12, F_RAS);
            expect_imm(5'd23, 32'd4,  F_RAS);

            // ---------------- 1. Divider: GCD(1071, 462) ---------------------
            perf_clear;
            op_i(ADD, 5'd1, 5'd0, 12'd1071);
            op_i(ADD, 5'd2, 5'd0, 12'd462);
            op_br(BEQ, 5'd2, 5'd0, 13'd20);               // G: beq b, 0, DONE
            op_md(REMU, 5'd3, 5'd1, 5'd2);                //    t = a % b
            op_i(ADD, 5'd1, 5'd2, 12'd0);                 //    a = b
            op_i(ADD, 5'd2, 5'd3, 12'd0);                 //    b = t
            emit(enc_j(5'd0, -21'sd16));                  //    j G
            op_ld(LW, 5'd22, 5'd9, 12'h010);              // DONE: PERF_STALL_DIV
            chk (5'd1,  32'd21, "gcd(1071,462)");
            chk2(5'd22, 3 * STALL_R4, 3 * STALL_R2, "gcd div stall cycles");
            expect_imm(5'd1, 32'd21, F_DIV);

            // Corner cases: resolved in 1 cycle, 0 stall cycles
            perf_clear;
            li(5'd12, 32'h8000_0000);
            op_i(ADD, 5'd13, 5'd0, 12'hFFF);              // -1
            op_md(DIV,  5'd14, 5'd12, 5'd13);
            op_md(REM,  5'd15, 5'd12, 5'd13);
            op_md(DIV,  5'd16, 5'd1,  5'd0);
            op_md(DIVU, 5'd17, 5'd1,  5'd0);
            op_md(REM,  5'd18, 5'd1,  5'd0);
            op_md(REMU, 5'd19, 5'd1,  5'd0);
            op_ld(LW, 5'd22, 5'd9, 12'h010);
            chk(5'd14, 32'h8000_0000, "INT_MIN / -1");
            chk(5'd15, 32'h0000_0000, "INT_MIN % -1");
            chk(5'd16, 32'hFFFF_FFFF, "div x/0");
            chk(5'd17, 32'hFFFF_FFFF, "divu x/0");
            chk(5'd18, 32'd21,        "rem x%0");
            chk(5'd19, 32'd21,        "remu x%0");
            chk(5'd22, 32'd0,         "corner div stall cycles");
            expect_imm(5'd14, 32'h8000_0000, F_DIV);
            expect_imm(5'd15, 32'h0000_0000, F_DIV);
            expect_imm(5'd16, 32'hFFFF_FFFF, F_DIV);
            expect_imm(5'd18, 32'd21,        F_DIV);
            expect_imm(5'd22, 32'd0,         F_DIV);

            // Signed operands through the iterative engine
            li(5'd21, -32'sd1071);
            op_i(ADD, 5'd24, 5'd0, 12'd462);
            op_md(DIV, 5'd23, 5'd21, 5'd24);
            op_md(REM, 5'd25, 5'd21, 5'd24);
            chk(5'd23, 32'hFFFF_FFFE, "-1071 / 462");
            chk(5'd25, 32'hFFFF_FF6D, "-1071 % 462");
            expect_imm(5'd23, 32'hFFFF_FFFE, F_DIV);
            expect_imm(5'd25, 32'hFFFF_FF6D, F_DIV);

            // ---------------- 2. MAC: software vs accelerator ----------------
            for (k = 0; k < 8; k = k + 1) begin
                li(5'd5, vec_a[k]);
                op_st(SW, 5'd5, 5'd10, k * 4);
                li(5'd5, vec_b[k]);
                op_st(SW, 5'd5, 5'd10, 12'h040 + k * 4);
            end

            // Software loop
            op_ld(LW, 5'd20, 5'd9, 12'h000);
            op_i(ADD, 5'd12, 5'd10, 12'd0);
            op_i(ADD, 5'd13, 5'd10, 12'h040);
            op_i(ADD, 5'd14, 5'd0,  12'd8);
            op_i(ADD, 5'd15, 5'd0,  12'd0);
            op_ld(LW, 5'd16, 5'd12, 12'd0);               // S:
            op_ld(LW, 5'd17, 5'd13, 12'd0);
            op_md(MUL, 5'd18, 5'd16, 5'd17);
            op_r(F7_BASE, ADD, 5'd15, 5'd15, 5'd18);
            op_i(ADD, 5'd12, 5'd12, 12'd4);
            op_i(ADD, 5'd13, 5'd13, 12'd4);
            op_i(ADD, 5'd14, 5'd14, 12'hFFF);
            op_br(BNE, 5'd14, 5'd0, -13'sd28);
            op_ld(LW, 5'd21, 5'd9, 12'h000);
            op_r(F7_SUB_SRA, ADD, 5'd22, 5'd21, 5'd20);   // software cycles

            // Accelerator
            op_ld(LW, 5'd20, 5'd9, 12'h000);
            op_st(SW, 5'd10, 5'd8, 12'h004);              // MAC_A_BASE
            op_i(ADD, 5'd12, 5'd10, 12'h040);
            op_st(SW, 5'd12, 5'd8, 12'h008);              // MAC_B_BASE
            op_i(ADD, 5'd12, 5'd0, 12'd8);
            op_st(SW, 5'd12, 5'd8, 12'h00C);              // MAC_LEN
            op_i(ADD, 5'd12, 5'd0, 12'd1);
            op_st(SW, 5'd12, 5'd8, 12'h000);              // MAC_CTRL = start
            mac_wait;
            op_ld(LW, 5'd16, 5'd8, 12'h010);              // MAC_RESULT
            op_ld(LW, 5'd21, 5'd9, 12'h000);
            op_r(F7_SUB_SRA, ADD, 5'd23, 5'd21, 5'd20);   // accelerator cycles
            chk(5'd15, dot_exp, "software dot product");
            chk(5'd16, dot_exp, "MAC dot product");
            rec(5'd22, "software cycles");
            rec(5'd23, "MAC cycles");
            expect_imm(5'd15, dot_exp, F_MAC);
            expect_imm(5'd16, dot_exp, F_MAC);

            op_ld(LW, 5'd12, 5'd8, 12'h00C);
            chk(5'd12, 32'd8, "MAC_LEN readback");

            op_i(ADD, 5'd12, 5'd0, 12'd9);                // start + accumulate (bit 3)
            op_st(SW, 5'd12, 5'd8, 12'h000);
            mac_wait;
            op_ld(LW, 5'd17, 5'd8, 12'h010);
            chk(5'd17, dot_exp * 2, "MAC accumulate x2");
            expect_imm(5'd17, dot_exp * 2, F_MAC);

            op_i(ADD, 5'd12, 5'd0, 12'd1);                // plain start: ACC restarts at 0
            op_st(SW, 5'd12, 5'd8, 12'h000);
            mac_wait;
            op_ld(LW, 5'd17, 5'd8, 12'h010);
            chk(5'd17, dot_exp, "MAC restart clears ACC");
            expect_imm(5'd17, dot_exp, F_MAC);

            op_i(ADD, 5'd12, 5'd0, 12'd2);                // clear
            op_st(SW, 5'd12, 5'd8, 12'h000);
            op_ld(LW, 5'd18, 5'd8, 12'h010);
            op_ld(LW, 5'd19, 5'd8, 12'h014);
            chk(5'd18, 32'd0, "MAC clear result");
            chk(5'd19, 32'd0, "MAC clear status");
            expect_imm(5'd18, 32'd0, F_MAC);
            expect_imm(5'd19, 32'd0, F_MAC);

            // ---------------- 4. UART RX, I-BRAM protection, GPIO ----------
            op_ld(LW, 5'd5, 5'd26, 12'h004);              // R: wait rx_valid
            op_i(AND, 5'd5, 5'd5, 12'd2);
            op_br(BEQ, 5'd5, 5'd0, -13'sd8);
            op_ld(LW, 5'd6, 5'd26, 12'h008);              // RX data (clears rx_valid)
            op_ld(LW, 5'd7, 5'd26, 12'h004);
            op_i(AND, 5'd7, 5'd7, 12'd2);
            chk(5'd6, {24'd0, RX_BYTE}, "UART RX byte");
            chk(5'd7, 32'd0,            "UART rx_valid cleared");
            expect_imm(5'd6, {24'd0, RX_BYTE}, F_IO);
            expect_imm(5'd7, 32'd0,            F_IO);

            op_st(SW, 5'd0, 5'd0, 12'd0);                 // store to I-BRAM: ignored
            op_ld(LW,  5'd5, 5'd0, 12'd0);                // load code word 0
            op_ld(LBU, 5'd6, 5'd0, 12'd3);
            chk(5'd5, imem[0],                 "I-BRAM read / write-protect");
            chk(5'd6, {24'd0, imem[0][31:24]}, "I-BRAM byte read");
            expect_imm(5'd5, imem[0], F_IO);

            op_ld(LW, 5'd12, 5'd27, 12'h004);             // GPIO_SW
            chk(5'd12, {16'd0, SW_VAL}, "GPIO switches");
            expect_imm(5'd12, {16'd0, SW_VAL}, F_IO);

            // LED = {sw[7:0], 3'b000, pass flags}
            op_i(XOR, 5'd13, 5'd31, 12'h01F);
            op_i(AND, 5'd12, 5'd12, 12'h0FF);
            op_i(SLL, 5'd12, 5'd12, 12'd8);
            op_r(F7_BASE, OR, 5'd13, 5'd13, 5'd12);
            op_st(SW, 5'd13, 5'd27, 12'h000);
            op_ld(LW, 5'd14, 5'd27, 12'h000);
            chk(5'd14, {16'd0, SW_VAL[7:0], 8'h1F}, "GPIO LED readback");

            // ---------------- UART TX: "PASS\n" or "FAIL\n" ----------------
            fail_br_idx = pc_idx;
            emit(NOP);                                    // beq x31, x0, PASS (patched)
            uart_putc("F"); uart_putc("A"); uart_putc("I"); uart_putc("L"); uart_putc(8'h0A);
            end_jal_idx = pc_idx;
            emit(NOP);                                    // j END (patched)
            pass_idx = pc_idx;
            uart_putc("P"); uart_putc("A"); uart_putc("S"); uart_putc("S"); uart_putc(8'h0A);
            end_idx = pc_idx;
            imem[fail_br_idx] = enc_b(BEQ, 5'd31, 5'd0, (pass_idx - fail_br_idx) * 4);
            imem[end_jal_idx] = enc_j(5'd0, (end_idx - end_jal_idx) * 4);

            op_ld(LW, 5'd5, 5'd26, 12'h004);              // END: wait until TX idle
            op_i(AND, 5'd5, 5'd5, 12'd1);
            op_br(BNE, 5'd5, 5'd0, -13'sd8);

            // ---------------- End of test ------------------------------------
            op_i(ADD, 5'd5, 5'd0, 12'd1);
            op_i(ADD, 5'd6, 5'd0, 12'hFF0);               // 0xFFFF_FFF0 (unmapped)
            op_st(SW, 5'd5, 5'd6, 12'd0);
            emit(enc_j(5'd0, 21'd0));                     // halt
        end
    endtask

    // ------------------------------------------------------------------------
    // End-of-test snoop (store to unmapped 0xFFFF_FFF0)
    // ------------------------------------------------------------------------
    reg     done_r4 = 1'b0, done_r2 = 1'b0;
    integer cycle = 0, cyc_r4 = 0, cyc_r2 = 0;

    always @(posedge clk) begin
        if (rst_n) cycle <= cycle + 1;
        if (!done_r4 && dut_r4.u_core.dmem_we && dut_r4.u_core.dmem_addr == TOHOST) begin
            done_r4 <= 1'b1;
            cyc_r4  <= cycle;
        end
        if (!done_r2 && dut_r2.u_core.dmem_we && dut_r2.u_core.dmem_addr == TOHOST) begin
            done_r2 <= 1'b1;
            cyc_r2  <= cycle;
        end
    end

    // ------------------------------------------------------------------------
    // UART stimulus
    // ------------------------------------------------------------------------
    task uart_send;
        input [7:0] b;
        integer i;
        begin
            uart_line = 1'b0;
            repeat (CPB) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin
                uart_line = b[i];
                repeat (CPB) @(posedge clk);
            end
            uart_line = 1'b1;
            repeat (CPB) @(posedge clk);
        end
    endtask

    // ------------------------------------------------------------------------
    // Checking
    // ------------------------------------------------------------------------
    integer errors = 0;

    task check;
        input cond; input [255:0] name;
        begin
            if (!cond) begin
                $display("[FAIL] %0s", name);
                errors = errors + 1;
            end
        end
    endtask

    function [31:0] sig_r4; input integer k; sig_r4 = dut_r4.u_dbram.mem[SIG_WORD + k]; endfunction
    function [31:0] sig_r2; input integer k; sig_r2 = dut_r2.u_dbram.mem[SIG_WORD + k]; endfunction

    task check_signatures;
        integer k;
        reg [31:0] e4, e2;
        begin
            for (k = 0; k < sig_idx; k = k + 1) begin
                if (sig_kind[k] != 2'd2) begin
                    e4 = sig_exp[k];
                    e2 = (sig_kind[k] == 2'd1) ? sig_exp2[k] : sig_exp[k];
                    if (sig_r4(k) !== e4) begin
                        $display("[FAIL] radix-4 SoC %0s: got 0x%08h expected 0x%08h", sig_name[k], sig_r4(k), e4);
                        errors = errors + 1;
                    end
                    if (sig_r2(k) !== e2) begin
                        $display("[FAIL] radix-2 SoC %0s: got 0x%08h expected 0x%08h", sig_name[k], sig_r2(k), e2);
                        errors = errors + 1;
                    end
                end
            end
        end
    endtask

    function integer sig_find; input [255:0] name; integer k;
        begin
            sig_find = -1;
            for (k = 0; k < sig_idx; k = k + 1)
                if (sig_name[k] == name) sig_find = k;
        end
    endfunction

    // Fixed-point x.xx ratio printer
    task print_ratio;
        input [255:0] label; input integer num, den;
        begin
            $display("  %0s: %0d / %0d = %0d.%02dx", label, num, den,
                     (num * 100 / den) / 100, (num * 100 / den) % 100);
        end
    endtask

    integer k, i_sw, i_mac, i_stall;

    initial begin
        build_program;
        #1;
        for (k = 0; k < IMEM_WORDS; k = k + 1) begin
            dut_r4.u_ibram.mem[k] = imem[k];
            dut_r2.u_ibram.mem[k] = imem[k];
        end
        $display("Program: %0d instructions, %0d signature words", pc_idx, sig_idx);

        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        repeat (10) @(posedge clk);
        uart_send(RX_BYTE);

        while (!(done_r4 && done_r2) && cycle < MAX_CYCLES)
            @(posedge clk);
        repeat (4) @(posedge clk);

        $display("==============================================================");
        check(done_r4, "radix-4 SoC reached end of test");
        check(done_r2, "radix-2 SoC reached end of test");
        check_signatures;

        // UART text
        check(sink_r4.count == 5 && sink_r4.text[0] == "P" && sink_r4.text[1] == "A" &&
              sink_r4.text[2] == "S" && sink_r4.text[3] == "S" && sink_r4.text[4] == 8'h0A,
              "radix-4 SoC transmitted \"PASS\\n\" over UART");
        check(sink_r2.count == 5 && sink_r2.text[0] == "P" && sink_r2.text[1] == "A" &&
              sink_r2.text[2] == "S" && sink_r2.text[3] == "S" && sink_r2.text[4] == 8'h0A,
              "radix-2 SoC transmitted \"PASS\\n\" over UART");

        // LEDs
        check(led_r4 == {SW_VAL[7:0], 8'h1F}, "radix-4 SoC LED pins");
        check(led_r2 == {SW_VAL[7:0], 8'h1F}, "radix-2 SoC LED pins");

        // Performance relations
        i_sw    = sig_find("software cycles");
        i_mac   = sig_find("MAC cycles");
        i_stall = sig_find("gcd div stall cycles");
        check(sig_r4(i_mac) < sig_r4(i_sw), "MAC accelerator faster than software loop");
        check(sig_r4(i_stall) * 2 < sig_r2(i_stall) + 3 * 4, "radix-4 roughly halves divider stalls");
        check(cyc_r4 < cyc_r2, "radix-4 SoC finishes first");

        $display("Results");
        $display("  UART (radix-4 SoC): \"%0s\"", sink_r4.str);
        $display("  LED  (radix-4 SoC): 0x%04h  (pass flags 0x%02h, sw[7:0] 0x%02h)",
                 led_r4, led_r4[4:0], led_r4[15:8]);
        $display("  GCD(1071,462) = %0d", sig_r4(sig_find("gcd(1071,462)")));
        $display("  Divider stall cycles for 3 REMU: radix-4 %0d, radix-2 %0d (%0d vs %0d per DIV)",
                 sig_r4(i_stall), sig_r2(i_stall), STALL_R4, STALL_R2);
        print_ratio("Radix-4 stall reduction", sig_r2(i_stall), sig_r4(i_stall));
        $display("  Dot product = %0d (software and MAC)", $signed(sig_r4(sig_find("MAC dot product"))));
        print_ratio("MAC speedup (sw / MAC cycles)", sig_r4(i_sw), sig_r4(i_mac));
        $display("  Branch predictor: 16-iteration loop -> %0d branches, %0d mispredictions, %0d cycles",
                 sig_r4(sig_find("bp loop branches")), sig_r4(sig_find("bp loop mispreds")),
                 sig_r4(sig_find("bp loop cycles")));
        $display("  RAS call loop    : %0d mispredictions (returns: 0)", sig_r4(sig_find("ras mispreds")));
        $display("  Total cycles: radix-4 SoC %0d, radix-2 SoC %0d", cyc_r4, cyc_r2);
        $display("--------------------------------------------------------------");
        if (errors == 0)
            $display("*** ALL SOC TESTS PASSED ***");
        else
            $display("*** %0d SOC ERROR(S) ***", errors);
        $display("==============================================================");
        $finish;
    end

endmodule

// ============================================================================
// uart_sink: testbench UART receiver (8N1), records and echoes characters.
// ============================================================================
module uart_sink #(
    parameter CPB = 4
) (
    input wire clk,
    input wire rx
);
    reg [7:0]     text [0:63];
    reg [8*64-1:0] str;
    integer       count = 0;
    integer       i;
    reg [7:0]     b;

    initial begin
        str = "";
        forever begin
            @(negedge rx);
            repeat (CPB / 2) @(posedge clk);
            if (rx == 1'b0) begin
                for (i = 0; i < 8; i = i + 1) begin
                    repeat (CPB) @(posedge clk);
                    b[i] = rx;
                end
                repeat (CPB) @(posedge clk);
                if (count < 64) text[count] = b;
                if (b != 8'h0A) str = {str[8*63-1:0], b};
                count = count + 1;
            end
        end
    end
endmodule
