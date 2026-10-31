// ============================================================================
// tb_rv32imf_soc.v
// Self-checking SoC testbench for the Zfinx FP32 extension.
//
// Two SoC instances run the SAME machine-code program side by side:
//   dut_r4 : USE_RADIX4 = 1 (FDIV.S: 13 iterations, 14 stall cycles)
//   dut_r2 : USE_RADIX4 = 0 (FDIV.S: 26 iterations, 27 stall cycles)
// Both have the branch predictor enabled and CLKS_PER_BIT = 4 (fast UART).
//
// Program (machine code built with tb/rv_asm.vh):
//   1. Unified register file FP32 arithmetic & forwarding
//        FADD.S 1.5 + 2.25 = 3.75, FSUB.S 3.75 - 5.0 = -1.25 (EX/MEM fwd),
//        FMUL.S -1.25 * 4.0 = -5.0 (EX/MEM fwd), FMUL.S -> SW store data,
//        MEM/WB forwarding, WB->ID regfile bypass, LW -> FADD.S load-use
//        stall (PERF_STALL_LU), FDIV.S 9.0 / 2.0 = 4.5, back-to-back
//        dependent FDIV.S, FDIV.S -> FADD.S, 1.0 / 3.0 rounding; the
//        FDIV.S stall length is measured with PERF_CYCLES (radix-4 vs -2).
//   2. IEEE-754 corner cases (x0 doubles as +0.0)
//        4.5 * 0 = +0, 1 / 0 = +Inf, 0 / 0 = QNaN, -1 / 0 = -Inf,
//        Inf - Inf = QNaN, x - x = +0, max * max = +Inf, FADD.S into x0;
//        special-operand FDIV.S resolves with 0 stall cycles.
//   3. Committed-only FP op count: a mispredicted branch skips an FADD.S
//        that is fetched on the wrong path; it must not write back nor be
//        counted. PERF_FP_OPS must equal the number of committed OP-FP
//        instructions (including a software FP32 dot-product loop).
//   4. Dual-mode MAC accelerator
//        Integer mode (MAC_CTRL = 3'b001): 16-bit signed dot product.
//        FP32 mode    (MAC_CTRL = 3'b101): A = [1,2,3,4], B = [0.5,1.5,-1,2]
//        -> MAC_RESULT = 8.5 (0x41080000), bit-identical to the software
//        FMUL.S / FADD.S loop; speedup printed. Accumulate across runs
//        (17.0) and clear.
//   5. GPIO / UART: LED[4:0] = passing test groups, LED[15:8] = sw[7:0];
//        transmits "PASS\n" (or "FAIL\n") polling UART_STATUS.
//
// The program evaluates its own results (each failed check sets a bit in
// x31). The testbench additionally checks every value stored to the
// signature area (0x1000_2000), the UART text, the LED pins and that the
// wrong-path FADD.S never retires.
// End of test: a store to the unmapped address 0xFFFF_FFF0 (snooped here).
// ============================================================================
`timescale 1ns / 1ps

module tb_rv32imf_soc;

    `include "rv32im_defs.vh"

    localparam IMEM_WORDS = 4096;
    localparam MAX_SIG    = 256;
    localparam CPB        = 4;                    // UART clocks per bit
    localparam MAX_CYCLES = 20000;
    localparam [31:0] TOHOST = 32'hFFFF_FFF0;
    localparam [15:0] SW_VAL = 16'h5A3C;
    localparam SIG_WORD   = 32'h2000 >> 2;        // 0x1000_2000 in Data BRAM

    // FDIV.S stall cycles per normal-operand instruction
    localparam FSTALL_R4 = 14;
    localparam FSTALL_R2 = 27;

    // Test-group failure bits (x31) / LED pass flags
    localparam [11:0] F_ARITH = 12'h001, F_CORNER = 12'h002, F_PERF = 12'h004,
                      F_MACI  = 12'h008, F_MACF   = 12'h010;

    // IEEE-754 single-precision constants
    localparam [31:0] FP_0_5  = 32'h3F00_0000, FP_1_0  = 32'h3F80_0000,
                      FP_1_5  = 32'h3FC0_0000, FP_2_0  = 32'h4000_0000,
                      FP_2_25 = 32'h4010_0000, FP_3_0  = 32'h4040_0000,
                      FP_3_75 = 32'h4070_0000, FP_4_0  = 32'h4080_0000,
                      FP_4_5  = 32'h4090_0000, FP_5_0  = 32'h40A0_0000,
                      FP_6_0  = 32'h40C0_0000, FP_6_75 = 32'h40D8_0000,
                      FP_8_5  = 32'h4108_0000, FP_9_0  = 32'h4110_0000,
                      FP_10_5 = 32'h4128_0000, FP_17_0 = 32'h4188_0000,
                      FP_M1_0 = 32'hBF80_0000, FP_M1_25 = 32'hBFA0_0000,
                      FP_M5_0 = 32'hC0A0_0000, FP_THIRD = 32'h3EAA_AAAB,
                      FP_MAX  = 32'h7F7F_FFFF;

    // ------------------------------------------------------------------------
    // Clock, reset, board I/O
    // ------------------------------------------------------------------------
    reg clk   = 1'b0;
    reg rst_n = 1'b0;
    always #5 clk = ~clk;

    reg  [15:0] sw = SW_VAL;
    wire        tx_r4, tx_r2;
    wire [15:0] led_r4, led_r2;

    rv32im_soc_top #(.USE_RADIX4(1), .USE_BPRED(1), .CLKS_PER_BIT(CPB)) dut_r4 (
        .clk(clk), .rst_n(rst_n), .uart_rx(1'b1), .uart_tx(tx_r4), .sw(sw), .led(led_r4),
        .ps2_clk(1'b1), .ps2_data(1'b1), .seg(), .dp(), .an()
    );

    rv32im_soc_top #(.USE_RADIX4(0), .USE_BPRED(1), .CLKS_PER_BIT(CPB)) dut_r2 (
        .clk(clk), .rst_n(rst_n), .uart_rx(1'b1), .uart_tx(tx_r2), .sw(sw), .led(led_r2),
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

    // Signature + program-side check of the same register
    task chk_x;
        input [4:0] r; input [31:0] val; input [11:0] fbit; input [255:0] name;
        begin
            chk(r, val, name);
            expect_imm(r, val, fbit);
        end
    endtask

    // OP-FP emitter that also counts committed FP instructions
    integer fp_count;
    task fop;
        input [6:0] f7; input [4:0] rd, rs1, rs2;
        begin
            op_fp(f7, rd, rs1, rs2);
            fp_count = fp_count + 1;
        end
    endtask

    task nop; begin emit(NOP); end endtask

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

    // Test vectors
    reg [31:0]        fa [0:3];                 // FP32 MAC vectors
    reg [31:0]        fb [0:3];
    reg signed [31:0] ia [0:3];                 // 16-bit integer MAC vectors
    reg signed [31:0] ib [0:3];
    reg        [31:0] idot_exp;
    integer           fail_br_idx, end_jal_idx, pass_idx, end_idx, wrong_path_idx;

    task build_program;
        integer k;
        begin
            pc_idx   = 0;
            sig_idx  = 0;
            fp_count = 0;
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

            fa[0] = FP_1_0; fb[0] = FP_0_5;
            fa[1] = FP_2_0; fb[1] = FP_1_5;
            fa[2] = FP_3_0; fb[2] = FP_M1_0;
            fa[3] = FP_4_0; fb[3] = FP_2_0;

            ia[0] = 1234;   ib[0] = -77;
            ia[1] = -32768; ib[1] = 3;
            ia[2] = 32767;  ib[2] = 32767;
            ia[3] = -5;     ib[3] = -32768;
            idot_exp = 0;
            for (k = 0; k < 4; k = k + 1)
                idot_exp = idot_exp + ia[k] * ib[k];

            // ---------------- Setup ----------------------------------------
            emit(enc_u(LUI, 5'd11, 20'h10002));   // x11 = 0x1000_2000 signature
            emit(enc_u(LUI, 5'd10, 20'h10001));   // x10 = 0x1000_1000 data
            emit(enc_u(LUI, 5'd9,  20'h40002));   // x9  = PERF base
            emit(enc_u(LUI, 5'd8,  20'h40003));   // x8  = MAC base
            emit(enc_u(LUI, 5'd26, 20'h40000));   // x26 = UART base
            emit(enc_u(LUI, 5'd27, 20'h40001));   // x27 = GPIO base
            op_i(ADD, 5'd31, 5'd0, 12'd0);        // x31 = failure bits
            op_i(ADD, 5'd29, 5'd0, 12'd0);        // x29 = wrong-path target
            op_i(ADD, 5'd7, 5'd0, 12'd1);
            op_st(SW, 5'd7, 5'd9, 12'h018);       // PERF_CLEAR = 1
            op_ld(LW, 5'd12, 5'd9, 12'h01C);      // PERF_FP_OPS right after clear
            chk_x(5'd12, 32'd0, F_PERF, "PERF_FP_OPS cleared");

            // ---------------- 1. FP32 arithmetic & forwarding -----------------
            li(5'd1, FP_1_5);
            li(5'd2, FP_2_25);
            li(5'd4, FP_5_0);
            li(5'd5, FP_4_0);
            fop(F7_FADD_S, 5'd3, 5'd1, 5'd2);     // x3 = 1.5 + 2.25
            fop(F7_FSUB_S, 5'd6, 5'd3, 5'd4);     // x6 = x3 - 5.0    (EX/MEM fwd)
            fop(F7_FMUL_S, 5'd7, 5'd6, 5'd5);     // x7 = x6 * 4.0    (EX/MEM fwd)
            chk(5'd7, FP_M5_0,  "fmul.s -1.25*4.0 (fwd to SW)");
            chk(5'd6, FP_M1_25, "fsub.s 3.75-5.0");
            chk(5'd3, FP_3_75,  "fadd.s 1.5+2.25");
            expect_imm(5'd3, FP_3_75,  F_ARITH);
            expect_imm(5'd6, FP_M1_25, F_ARITH);
            expect_imm(5'd7, FP_M5_0,  F_ARITH);

            // MEM/WB -> EX forwarding (one instruction in between)
            fop(F7_FADD_S, 5'd12, 5'd1, 5'd1);    // 3.0
            nop;
            fop(F7_FMUL_S, 5'd13, 5'd12, 5'd2);   // 3.0 * 2.25 = 6.75
            // WB -> ID regfile bypass (two instructions in between)
            fop(F7_FADD_S, 5'd14, 5'd1, 5'd2);    // 3.75
            nop;
            nop;
            fop(F7_FSUB_S, 5'd15, 5'd14, 5'd1);   // 3.75 - 1.5 = 2.25
            chk_x(5'd13, FP_6_75, F_ARITH, "fmul.s MEM/WB forward");
            chk_x(5'd15, FP_2_25, F_ARITH, "fsub.s WB->ID bypass");

            // FP constants through data memory, LW -> FADD.S load-use stall
            li(5'd16, FP_9_0);
            op_st(SW, 5'd16, 5'd10, 12'h100);
            li(5'd17, FP_2_0);
            op_st(SW, 5'd17, 5'd10, 12'h104);
            op_ld(LW, 5'd20, 5'd9, 12'h014);      // PERF_STALL_LU before
            op_ld(LW, 5'd18, 5'd10, 12'h100);     // x18 = 9.0
            fop(F7_FADD_S, 5'd22, 5'd18, 5'd1);   // load-use: 9.0 + 1.5
            op_ld(LW, 5'd19, 5'd10, 12'h104);     // x19 = 2.0
            op_ld(LW, 5'd21, 5'd9, 12'h014);      // PERF_STALL_LU after
            nop;
            op_r(F7_SUB_SRA, ADD, 5'd23, 5'd21, 5'd20);
            chk_x(5'd22, FP_10_5, F_ARITH, "lw->fadd.s load-use");
            chk_x(5'd23, 32'd1,   F_PERF,  "lw->fadd.s load-use stall");

            // FDIV.S: 9.0 / 2.0, dependent back-to-back FDIV.S, FDIV.S -> FADD.S
            op_ld(LW, 5'd20, 5'd9, 12'h000);      // PERF_CYCLES before
            fop(F7_FDIV_S, 5'd21, 5'd18, 5'd19);  // 9.0 / 2.0 = 4.5
            fop(F7_FDIV_S, 5'd25, 5'd21, 5'd19);  // 4.5 / 2.0 = 2.25 (EX/MEM fwd)
            fop(F7_FADD_S, 5'd24, 5'd21, 5'd1);   // 4.5 + 1.5 = 6.0
            op_ld(LW, 5'd23, 5'd9, 12'h000);      // PERF_CYCLES after
            op_r(F7_SUB_SRA, ADD, 5'd23, 5'd23, 5'd20);
            chk_x(5'd21, FP_4_5,  F_ARITH, "fdiv.s 9.0/2.0");
            chk_x(5'd25, FP_2_25, F_ARITH, "fdiv.s back-to-back");
            chk_x(5'd24, FP_6_0,  F_ARITH, "fdiv.s -> fadd.s");
            chk2(5'd23, 4 + 2 * FSTALL_R4, 4 + 2 * FSTALL_R2, "2x fdiv.s window cycles");

            li(5'd12, FP_1_0);
            li(5'd13, FP_3_0);
            fop(F7_FDIV_S, 5'd14, 5'd12, 5'd13);  // 1/3 = 0x3EAAAAAB (round up)
            chk_x(5'd14, FP_THIRD, F_ARITH, "fdiv.s 1.0/3.0 rounding");

            // ---------------- 2. IEEE-754 corner cases ------------------------
            op_ld(LW, 5'd20, 5'd9, 12'h000);      // PERF_CYCLES before
            fop(F7_FMUL_S, 5'd15, 5'd21, 5'd0);   // 4.5 * 0.0
            fop(F7_FDIV_S, 5'd16, 5'd12, 5'd0);   // 1.0 / 0.0  (no stall)
            fop(F7_FDIV_S, 5'd17, 5'd0,  5'd0);   // 0.0 / 0.0  (no stall)
            op_ld(LW, 5'd23, 5'd9, 12'h000);      // PERF_CYCLES after
            op_r(F7_SUB_SRA, ADD, 5'd23, 5'd23, 5'd20);
            chk_x(5'd15, FP32_POS_ZERO, F_CORNER, "fmul.s 4.5*0.0");
            chk_x(5'd16, FP32_POS_INF,  F_CORNER, "fdiv.s 1.0/0.0");
            chk_x(5'd17, FP32_QNAN,     F_CORNER, "fdiv.s 0.0/0.0");
            chk_x(5'd23, 32'd4,         F_CORNER, "special fdiv.s 0 stall");

            li(5'd12, FP_M1_0);
            fop(F7_FDIV_S, 5'd18, 5'd12, 5'd0);   // -1.0 / 0.0 = -Inf
            li(5'd19, FP32_NEG_INF);
            fop(F7_FADD_S, 5'd19, 5'd16, 5'd19);  // +Inf + -Inf = QNaN
            fop(F7_FSUB_S, 5'd20, 5'd21, 5'd21);  // 4.5 - 4.5 = +0
            li(5'd22, FP_MAX);
            fop(F7_FMUL_S, 5'd22, 5'd22, 5'd22);  // overflow = +Inf
            fop(F7_FADD_S, 5'd0, 5'd1, 5'd2);     // write to x0 is discarded
            op_r(F7_BASE, ADD, 5'd23, 5'd0, 5'd0);// x23 = x0 (must not see fwd)
            chk_x(5'd18, FP32_NEG_INF, F_CORNER, "fdiv.s -1.0/0.0");
            chk_x(5'd19, FP32_QNAN,    F_CORNER, "fadd.s Inf+-Inf");
            chk_x(5'd20, FP32_POS_ZERO,F_CORNER, "fsub.s x-x");
            chk_x(5'd22, FP32_POS_INF, F_CORNER, "fmul.s overflow");
            chk_x(5'd23, 32'd0,        F_CORNER, "fadd.s into x0");

            // ---------------- 3. Wrong-path FP op is not committed ------------
            op_br(BEQ, 5'd0, 5'd0, 13'd8);        // taken; predicted not-taken
            wrong_path_idx = pc_idx;
            emit(enc_fp(F7_FADD_S, 5'd29, 5'd1, 5'd2)); // fetched, flushed, not counted
            chk_x(5'd29, 32'd0, F_PERF, "wrong-path fadd.s flushed");

            // ---------------- 4. Software FP32 dot product --------------------
            for (k = 0; k < 4; k = k + 1) begin
                li(5'd5, fa[k]);
                op_st(SW, 5'd5, 5'd10, 12'h200 + k * 4);
                li(5'd5, fb[k]);
                op_st(SW, 5'd5, 5'd10, 12'h210 + k * 4);
                li(5'd5, ia[k]);
                op_st(SW, 5'd5, 5'd10, 12'h300 + k * 4);
                li(5'd5, ib[k]);
                op_st(SW, 5'd5, 5'd10, 12'h310 + k * 4);
            end

            op_ld(LW, 5'd20, 5'd9, 12'h000);
            op_i(ADD, 5'd12, 5'd10, 12'h200);
            op_i(ADD, 5'd13, 5'd10, 12'h210);
            op_i(ADD, 5'd14, 5'd0,  12'd4);
            op_i(ADD, 5'd15, 5'd0,  12'd0);       // acc = +0.0
            op_ld(LW, 5'd16, 5'd12, 12'd0);       // S:
            op_ld(LW, 5'd17, 5'd13, 12'd0);
            fop(F7_FMUL_S, 5'd18, 5'd16, 5'd17);
            fop(F7_FADD_S, 5'd15, 5'd15, 5'd18);
            op_i(ADD, 5'd12, 5'd12, 12'd4);
            op_i(ADD, 5'd13, 5'd13, 12'd4);
            op_i(ADD, 5'd14, 5'd14, 12'hFFF);
            op_br(BNE, 5'd14, 5'd0, -13'sd28);
            fp_count = fp_count + 2 * 3;          // loop body runs 4 times
            op_ld(LW, 5'd21, 5'd9, 12'h000);
            op_r(F7_SUB_SRA, ADD, 5'd22, 5'd21, 5'd20);
            chk_x(5'd15, FP_8_5, F_MACF, "software fp32 dot product");
            rec(5'd22, "software fp32 cycles");

            op_ld(LW, 5'd12, 5'd9, 12'h01C);      // PERF_FP_OPS
            chk_x(5'd12, fp_count, F_PERF, "PERF_FP_OPS");

            // ---------------- 5. MAC accelerator: integer mode -----------------
            op_i(ADD, 5'd12, 5'd10, 12'h300);
            op_st(SW, 5'd12, 5'd8, 12'h004);      // MAC_A_BASE
            op_i(ADD, 5'd12, 5'd10, 12'h310);
            op_st(SW, 5'd12, 5'd8, 12'h008);      // MAC_B_BASE
            op_i(ADD, 5'd12, 5'd0, 12'd4);
            op_st(SW, 5'd12, 5'd8, 12'h00C);      // MAC_LEN
            op_i(ADD, 5'd12, 5'd0, 12'b001);
            op_st(SW, 5'd12, 5'd8, 12'h000);      // MAC_CTRL = start, integer
            mac_wait;
            op_ld(LW, 5'd16, 5'd8, 12'h010);
            op_ld(LW, 5'd17, 5'd8, 12'h014);
            chk_x(5'd16, idot_exp, F_MACI, "MAC integer dot product");
            chk_x(5'd17, 32'b010,  F_MACI, "MAC integer status");

            // ---------------- 5. MAC accelerator: FP32 mode -----------------------
            op_ld(LW, 5'd20, 5'd9, 12'h000);
            op_i(ADD, 5'd12, 5'd10, 12'h200);
            op_st(SW, 5'd12, 5'd8, 12'h004);      // MAC_A_BASE
            op_i(ADD, 5'd12, 5'd10, 12'h210);
            op_st(SW, 5'd12, 5'd8, 12'h008);      // MAC_B_BASE
            op_i(ADD, 5'd12, 5'd0, 12'b101);
            op_st(SW, 5'd12, 5'd8, 12'h000);      // MAC_CTRL = start, fp_mode
            mac_wait;
            op_ld(LW, 5'd16, 5'd8, 12'h010);
            op_ld(LW, 5'd21, 5'd9, 12'h000);
            op_r(F7_SUB_SRA, ADD, 5'd23, 5'd21, 5'd20);
            op_ld(LW, 5'd17, 5'd8, 12'h014);
            chk_x(5'd16, FP_8_5, F_MACF, "MAC fp32 dot product");
            chk_x(5'd17, 32'b110, F_MACF, "MAC fp32 status");
            rec(5'd23, "MAC fp32 cycles");
            op_br(BEQ, 5'd16, 5'd15, 13'd8);      // MAC == software, bit-exact
            op_i(OR, 5'd31, 5'd31, F_MACF);

            op_i(ADD, 5'd12, 5'd0, 12'b1101);     // start + fp_mode + accumulate
            op_st(SW, 5'd12, 5'd8, 12'h000);
            mac_wait;
            op_ld(LW, 5'd16, 5'd8, 12'h010);
            chk_x(5'd16, FP_17_0, F_MACF, "MAC fp32 accumulate x2");

            op_i(ADD, 5'd12, 5'd0, 12'b010);      // clear
            op_st(SW, 5'd12, 5'd8, 12'h000);
            op_ld(LW, 5'd16, 5'd8, 12'h010);
            op_ld(LW, 5'd17, 5'd8, 12'h014);
            chk_x(5'd16, 32'd0, F_MACF, "MAC clear result");
            chk_x(5'd17, 32'd0, F_MACF, "MAC clear status");

            // ---------------- 6. GPIO: LED = {sw[7:0], 3'b000, pass flags} -------
            op_ld(LW, 5'd12, 5'd27, 12'h004);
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
    // End-of-test snoop, wrong-path retirement monitor
    // ------------------------------------------------------------------------
    reg     done_r4 = 1'b0, done_r2 = 1'b0;
    integer cycle = 0, cyc_r4 = 0, cyc_r2 = 0;
    integer errors = 0;
    reg     wp_seen_r4 = 1'b0, wp_seen_r2 = 1'b0;   // wrong-path FADD.S reached ID

    always @(posedge clk) begin
        if (dut_r4.u_core.id_valid && dut_r4.u_core.id_pc == wrong_path_idx * 4) wp_seen_r4 <= 1'b1;
        if (dut_r2.u_core.id_valid && dut_r2.u_core.id_pc == wrong_path_idx * 4) wp_seen_r2 <= 1'b1;
        if (rst_n) cycle <= cycle + 1;
        if (!done_r4 && dut_r4.u_core.dmem_we && dut_r4.u_core.dmem_addr == TOHOST) begin
            done_r4 <= 1'b1;
            cyc_r4  <= cycle;
        end
        if (!done_r2 && dut_r2.u_core.dmem_we && dut_r2.u_core.dmem_addr == TOHOST) begin
            done_r2 <= 1'b1;
            cyc_r2  <= cycle;
        end
        if (dut_r4.u_core.retire_valid && dut_r4.u_core.retire_pc == wrong_path_idx * 4) begin
            $display("[FAIL] radix-4 SoC retired the wrong-path FADD.S");
            errors = errors + 1;
        end
        if (dut_r2.u_core.retire_valid && dut_r2.u_core.retire_pc == wrong_path_idx * 4) begin
            $display("[FAIL] radix-2 SoC retired the wrong-path FADD.S");
            errors = errors + 1;
        end
    end

    // ------------------------------------------------------------------------
    // Checking
    // ------------------------------------------------------------------------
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

    integer k, i_sw, i_mac, i_fdiv;

    initial begin
        build_program;
        #1;
        for (k = 0; k < IMEM_WORDS; k = k + 1) begin
            dut_r4.u_ibram.mem[k] = imem[k];
            dut_r2.u_ibram.mem[k] = imem[k];
        end
        $display("Program: %0d instructions, %0d signature words, %0d committed FP ops",
                 pc_idx, sig_idx, fp_count);

        repeat (4) @(posedge clk);
        rst_n = 1'b1;

        while (!(done_r4 && done_r2) && cycle < MAX_CYCLES)
            @(posedge clk);
        repeat (4) @(posedge clk);

        $display("==============================================================");
        check(done_r4, "radix-4 SoC reached end of test");
        check(done_r2, "radix-2 SoC reached end of test");
        check_signatures;

        check(sink_r4.count == 5 && sink_r4.text[0] == "P" && sink_r4.text[1] == "A" &&
              sink_r4.text[2] == "S" && sink_r4.text[3] == "S" && sink_r4.text[4] == 8'h0A,
              "radix-4 SoC transmitted \"PASS\\n\" over UART");
        check(sink_r2.count == 5 && sink_r2.text[0] == "P" && sink_r2.text[1] == "A" &&
              sink_r2.text[2] == "S" && sink_r2.text[3] == "S" && sink_r2.text[4] == 8'h0A,
              "radix-2 SoC transmitted \"PASS\\n\" over UART");

        check(led_r4 == {SW_VAL[7:0], 8'h1F}, "radix-4 SoC LED pins");
        check(led_r2 == {SW_VAL[7:0], 8'h1F}, "radix-2 SoC LED pins");

        i_sw   = sig_find("software fp32 cycles");
        i_mac  = sig_find("MAC fp32 cycles");
        i_fdiv = sig_find("2x fdiv.s window cycles");
        check(sig_r4(i_mac) < sig_r4(i_sw), "FP32 MAC accelerator faster than software loop");
        check(cyc_r4 < cyc_r2, "radix-4 SoC finishes first");
        check(wp_seen_r4 && wp_seen_r2, "wrong-path FADD.S was fetched into ID");

        $display("Results");
        $display("  UART (radix-4 SoC): \"%0s\"", sink_r4.str);
        $display("  LED  (radix-4 SoC): 0x%04h  (pass flags 0x%02h, sw[7:0] 0x%02h)",
                 led_r4, led_r4[4:0], led_r4[15:8]);
        $display("  fadd.s 1.5+2.25 = 0x%08h, fsub.s 3.75-5.0 = 0x%08h, fmul.s -1.25*4.0 = 0x%08h",
                 sig_r4(sig_find("fadd.s 1.5+2.25")), sig_r4(sig_find("fsub.s 3.75-5.0")),
                 sig_r4(sig_find("fmul.s -1.25*4.0 (fwd to SW)")));
        $display("  fdiv.s 9.0/2.0 = 0x%08h, 1.0/3.0 = 0x%08h",
                 sig_r4(sig_find("fdiv.s 9.0/2.0")), sig_r4(sig_find("fdiv.s 1.0/3.0 rounding")));
        $display("  4.5*0 = 0x%08h, 1/0 = 0x%08h, 0/0 = 0x%08h",
                 sig_r4(sig_find("fmul.s 4.5*0.0")), sig_r4(sig_find("fdiv.s 1.0/0.0")),
                 sig_r4(sig_find("fdiv.s 0.0/0.0")));
        $display("  FDIV.S stall cycles: radix-4 %0d, radix-2 %0d per instruction (2 FDIV.S window: %0d vs %0d cycles)",
                 FSTALL_R4, FSTALL_R2, sig_r4(i_fdiv), sig_r2(i_fdiv));
        $display("  PERF_FP_OPS = %0d committed OP-FP instructions", sig_r4(sig_find("PERF_FP_OPS")));
        $display("  MAC integer dot = %0d, MAC fp32 dot = 0x%08h (8.5)",
                 $signed(sig_r4(sig_find("MAC integer dot product"))),
                 sig_r4(sig_find("MAC fp32 dot product")));
        print_ratio("FP32 MAC speedup (sw/MAC cycles)", sig_r4(i_sw), sig_r4(i_mac));
        $display("  Total cycles: radix-4 SoC %0d, radix-2 SoC %0d", cyc_r4, cyc_r2);
        $display("--------------------------------------------------------------");
        if (errors == 0)
            $display("*** ALL FP32 SOC TESTS PASSED ***");
        else
            $display("*** %0d FP32 SOC ERROR(S) ***", errors);
        $display("==============================================================");
        $finish;
    end

endmodule

// ============================================================================
// uart_sink: testbench UART receiver (8N1), records characters.
// ============================================================================
module uart_sink #(
    parameter CPB = 4
) (
    input wire clk,
    input wire rx
);
    reg [7:0]      text [0:63];
    reg [8*64-1:0] str;
    integer        count = 0;
    integer        i;
    reg [7:0]      b;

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
