// ============================================================================
// fmul_comb.v
// Combinational IEEE-754 single-precision multiplier (FMUL.S).
//
//   result = a * b, round-to-nearest-even, flush-to-zero (subnormal inputs
//   are signed zeros, exponent underflow returns a signed zero).
//   NaN input or 0 * Inf returns the canonical quiet NaN.
//
// The 24x24 -> 48-bit significand product maps onto Artix-7 DSP48E1 slices.
// ============================================================================
`timescale 1ns / 1ps

module fmul_comb (
    input  wire [31:0] a,
    input  wire [31:0] b,
    output reg  [31:0] result
);

    `include "rv32im_defs.vh"

    // ---- Unpack & classify ---------------------------------------------------
    wire        sign_a = a[31];
    wire [7:0]  exp_a  = a[30:23];
    wire [22:0] frac_a = a[22:0];
    wire        sign_b = b[31];
    wire [7:0]  exp_b  = b[30:23];
    wire [22:0] frac_b = b[22:0];

    wire is_zero_a = (exp_a == 8'h00);
    wire is_zero_b = (exp_b == 8'h00);
    wire is_inf_a  = (exp_a == 8'hFF) && (frac_a == 23'd0);
    wire is_inf_b  = (exp_b == 8'hFF) && (frac_b == 23'd0);
    wire is_nan_a  = (exp_a == 8'hFF) && (frac_a != 23'd0);
    wire is_nan_b  = (exp_b == 8'hFF) && (frac_b != 23'd0);

    wire [23:0] sig_a = is_zero_a ? 24'd0 : {1'b1, frac_a};
    wire [23:0] sig_b = is_zero_b ? 24'd0 : {1'b1, frac_b};

    wire res_sign = sign_a ^ sign_b;

    // ---- Significand product & exponent ----------------------------------------
    wire [47:0] prod = sig_a * sig_b;

    wire signed [9:0] exp_sum = $signed({2'b00, exp_a}) + $signed({2'b00, exp_b})
                              - 10'sd127 + $signed({9'd0, prod[47]});

    // ---- Normalize (product of two [1,2) significands lies in [1,4)) -----------
    wire [22:0] mant_pre = prod[47] ? prod[46:24] : prod[45:23];
    wire        g_bit    = prod[47] ? prod[23]    : prod[22];
    wire        r_bit    = prod[47] ? prod[22]    : prod[21];
    wire        s_bit    = prod[47] ? (|prod[21:0]) : (|prod[20:0]);

    // ---- Round to nearest, ties to even ----------------------------------------
    wire        round_up  = g_bit & (r_bit | s_bit | mant_pre[0]);
    wire [23:0] mant_rnd  = {1'b0, mant_pre} + {23'd0, round_up};
    wire signed [9:0] exp_final = exp_sum + $signed({9'd0, mant_rnd[23]});

    // ---- Result select ------------------------------------------------------------
    always @(*) begin
        if (is_nan_a || is_nan_b || (is_zero_a && is_inf_b) || (is_inf_a && is_zero_b))
            result = FP32_QNAN;
        else if (is_inf_a || is_inf_b)
            result = {res_sign, 8'hFF, 23'd0};
        else if (is_zero_a || is_zero_b)
            result = {res_sign, 31'd0};
        else if (exp_final >= 10'sd255)
            result = {res_sign, 8'hFF, 23'd0};
        else if (exp_final <= 10'sd0)
            result = {res_sign, 31'd0};
        else
            result = {res_sign, exp_final[7:0], mant_rnd[22:0]};
    end

endmodule
