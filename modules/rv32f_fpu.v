// ============================================================================
// rv32f_fpu.v
// EX-stage IEEE-754 single-precision execution unit (Zfinx: operands and
// results are the forwarded integer-register values op_a / op_b).
//
//   FPU_ADD / FPU_SUB : fadd_comb, combinational, single cycle
//   FPU_MUL           : fmul_comb, combinational, single cycle (DSP48E1)
//   FPU_DIV           : iterative FSM below, multi-cycle
//
// All operations round to nearest, ties to even (the instruction rm field is
// ignored), flush subnormal inputs / underflowing results to signed zero and
// return the canonical quiet NaN 0x7FC0_0000 for invalid operations.
//
// FDIV.S FSM (selected by USE_RADIX4, like rv32m_div):
//   IDLE     : wait for start. Special operands are resolved combinationally
//              in the SAME cycle (fdiv_done = 1, fdiv_busy = 0, no stall):
//                NaN, 0/0, Inf/Inf -> QNaN      x/0, Inf/x -> +-Inf
//                0/x, x/Inf        -> +-0
//              Otherwise latch the significands, the sign and the biased
//              exponent difference exp_a - exp_b + 127, and enter CALC.
//   CALC     : restoring significand division sig_a / sig_b producing the
//              26-bit quotient q[25:0] = {leading bit, 23 fraction bits, G, R}
//                USE_RADIX4 = 1 : 2 quotient bits / cycle, 13 cycles
//                                 (parallel compare against 1D, 2D, 3D)
//                USE_RADIX4 = 0 : 1 quotient bit  / cycle, 26 cycles
//   FINALIZE : normalize (q[25] == 0 -> shift left, exponent - 1), sticky =
//              |remainder, RNE round, overflow -> +-Inf, underflow -> +-0;
//              fdiv_done = 1 for one cycle with fdiv_result valid.
//
// Latency (cycles FDIV.S spends in EX):
//   radix-4 : 1 + 13 + 1 = 15  (14 stall cycles)
//   radix-2 : 1 + 26 + 1 = 28  (27 stall cycles)
//   special : 1                ( 0 stall cycles)
// ============================================================================
`timescale 1ns / 1ps

module rv32f_fpu #(
    parameter USE_RADIX4 = 1
) (
    input  wire        clk,
    input  wire        reset,
    input  wire        valid,       // OP-FP instruction present in EX
    input  wire [1:0]  fpu_op,
    input  wire [31:0] op_a,        // rs1 (forwarded)
    input  wire [31:0] op_b,        // rs2 (forwarded)
    output reg  [31:0] result,
    output wire        fdiv_busy,
    output wire        fdiv_done
);

    `include "rv32im_defs.vh"

    // ========================================================================
    // Combinational add / sub / mul
    // ========================================================================
    wire [31:0] add_result, mul_result;

    fadd_comb u_fadd (
        .a      (op_a),
        .b      (op_b),
        .sub    (fpu_op == FPU_SUB),
        .result (add_result)
    );

    fmul_comb u_fmul (
        .a      (op_a),
        .b      (op_b),
        .result (mul_result)
    );

    // ========================================================================
    // FDIV.S
    // ========================================================================
    localparam [1:0] S_IDLE     = 2'd0,
                     S_CALC     = 2'd1,
                     S_FINALIZE = 2'd2;

    localparam [4:0] LAST_ITER = USE_RADIX4 ? 5'd12 : 5'd25;

    // ---- Unpack & classify ---------------------------------------------------
    wire        sign_a = op_a[31];
    wire [7:0]  exp_a  = op_a[30:23];
    wire [22:0] frac_a = op_a[22:0];
    wire        sign_b = op_b[31];
    wire [7:0]  exp_b  = op_b[30:23];
    wire [22:0] frac_b = op_b[22:0];

    wire is_zero_a = (exp_a == 8'h00);
    wire is_zero_b = (exp_b == 8'h00);
    wire is_inf_a  = (exp_a == 8'hFF) && (frac_a == 23'd0);
    wire is_inf_b  = (exp_b == 8'hFF) && (frac_b == 23'd0);
    wire is_nan_a  = (exp_a == 8'hFF) && (frac_a != 23'd0);
    wire is_nan_b  = (exp_b == 8'hFF) && (frac_b != 23'd0);

    wire res_sign  = sign_a ^ sign_b;

    // ---- Special-case bypass -------------------------------------------------
    wire div_start = valid && (fpu_op == FPU_DIV);
    wire special   = is_nan_a || is_nan_b || is_zero_a || is_zero_b || is_inf_a || is_inf_b;

    reg [31:0] special_val;
    always @(*) begin
        if (is_nan_a || is_nan_b || (is_zero_a && is_zero_b) || (is_inf_a && is_inf_b))
            special_val = FP32_QNAN;
        else if (is_zero_b || is_inf_a)
            special_val = {res_sign, 8'hFF, 23'd0};
        else
            special_val = {res_sign, 31'd0};            // 0 / x, x / Inf
    end

    // ---- FSM state -------------------------------------------------------------
    reg  [1:0]        state;
    reg  [23:0]       d_reg;        // divisor significand
    reg  [24:0]       r_reg;        // partial remainder (invariant: r < 2*d)
    reg  [25:0]       q_reg;        // quotient bits, MSB first
    reg  [4:0]        count;
    reg               q_sign;
    reg  signed [9:0] q_exp;

    wire fast_done = (state == S_IDLE) && div_start && special;

    // ---- One CALC iteration ----------------------------------------------------
    reg  [24:0] r_next;
    reg  [25:0] q_next;

    generate
        if (USE_RADIX4) begin : g_radix4
            // Two restoring steps folded into one: R = 2r < 4D, select the
            // largest k*D (k = 3, 2, 1, 0) not exceeding R.
            wire [25:0] rem_shifted = {r_reg, 1'b0};
            wire [25:0] d1   = {2'b00, d_reg};
            wire [25:0] d2   = {1'b0, d_reg, 1'b0};
            wire [25:0] d3   = d1 + d2;
            wire [25:0] r_m1 = rem_shifted - d1;
            wire [25:0] r_m2 = rem_shifted - d2;
            wire [25:0] r_m3 = rem_shifted - d3;
            wire        ge3  = (rem_shifted >= d3);
            wire        ge2  = (rem_shifted >= d2);
            wire        ge1  = (rem_shifted >= d1);

            always @(*) begin
                if (ge3) begin
                    r_next = {r_m3[23:0], 1'b0};
                    q_next = {q_reg[23:0], 2'b11};
                end else if (ge2) begin
                    r_next = {r_m2[23:0], 1'b0};
                    q_next = {q_reg[23:0], 2'b10};
                end else if (ge1) begin
                    r_next = {r_m1[23:0], 1'b0};
                    q_next = {q_reg[23:0], 2'b01};
                end else begin
                    r_next = {rem_shifted[23:0], 1'b0};
                    q_next = {q_reg[23:0], 2'b00};
                end
            end
        end else begin : g_radix2
            // Restoring radix-2: one compare / subtract per cycle.
            wire        ge1  = (r_reg >= {1'b0, d_reg});
            wire [24:0] r_m1 = r_reg - {1'b0, d_reg};

            always @(*) begin
                r_next = ge1 ? {r_m1[23:0], 1'b0} : {r_reg[23:0], 1'b0};
                q_next = {q_reg[24:0], ge1};
            end
        end
    endgenerate

    // ---- Finalisation: normalize, round, clamp ---------------------------------
    wire              q_lead    = q_reg[25];
    wire [25:0]       q_norm    = q_lead ? q_reg : {q_reg[24:0], 1'b0};
    wire signed [9:0] exp_norm  = q_exp - $signed({9'd0, ~q_lead});
    wire [22:0]       mant_pre  = q_norm[24:2];
    wire              g_bit     = q_norm[1];
    wire              r_bit     = q_norm[0];
    wire              s_bit     = |r_reg;
    wire              round_up  = g_bit & (r_bit | s_bit | mant_pre[0]);
    wire [23:0]       mant_rnd  = {1'b0, mant_pre} + {23'd0, round_up};
    wire signed [9:0] exp_final = exp_norm + $signed({9'd0, mant_rnd[23]});

    reg [31:0] quot_val;
    always @(*) begin
        if (exp_final >= 10'sd255)
            quot_val = {q_sign, 8'hFF, 23'd0};
        else if (exp_final <= 10'sd0)
            quot_val = {q_sign, 31'd0};
        else
            quot_val = {q_sign, exp_final[7:0], mant_rnd[22:0]};
    end

    assign fdiv_busy = ((state == S_IDLE) && div_start && !special) ||
                        (state == S_CALC);
    assign fdiv_done = fast_done || (state == S_FINALIZE);

    wire [31:0] fdiv_result = fast_done ? special_val : quot_val;

    always @(posedge clk) begin
        if (reset) begin
            state  <= S_IDLE;
            d_reg  <= 24'd0;
            r_reg  <= 25'd0;
            q_reg  <= 26'd0;
            count  <= 5'd0;
            q_sign <= 1'b0;
            q_exp  <= 10'sd0;
        end else begin
            case (state)
                S_IDLE: begin
                    if (div_start && !special) begin
                        d_reg  <= {1'b1, frac_b};
                        r_reg  <= {2'b01, frac_a};
                        q_reg  <= 26'd0;
                        count  <= 5'd0;
                        q_sign <= res_sign;
                        q_exp  <= $signed({2'b00, exp_a}) - $signed({2'b00, exp_b}) + 10'sd127;
                        state  <= S_CALC;
                    end
                end

                S_CALC: begin
                    r_reg <= r_next;
                    q_reg <= q_next;
                    count <= count + 5'd1;
                    if (count == LAST_ITER)
                        state <= S_FINALIZE;
                end

                S_FINALIZE: begin
                    state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    // ========================================================================
    // Result select
    // ========================================================================
    always @(*) begin
        case (fpu_op)
            FPU_MUL: result = mul_result;
            FPU_DIV: result = fdiv_result;
            default: result = add_result;               // FPU_ADD / FPU_SUB
        endcase
    end

endmodule
