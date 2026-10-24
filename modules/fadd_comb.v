// ============================================================================
// fadd_comb.v
// Combinational IEEE-754 single-precision adder / subtractor (FADD.S/FSUB.S).
//
//   result = a + (sub ? -b : b), round-to-nearest-even.
//
//   - Flush-to-zero: an input with exp == 0 (zero or subnormal) is treated as
//     a signed zero; a result whose exponent underflows (<= 0) is returned
//     as a signed zero.
//   - Any NaN input, or (+Inf) + (-Inf), returns the canonical quiet NaN.
//   - Exact cancellation (x - x) returns +0.
//   - No exception flags are produced.
//
// Datapath: magnitude swap -> align (27-bit significand with G/R/S, sticky
// collected from the shifted-out bits) -> 28-bit add/sub -> normalize
// (carry right-shift or leading-zero count + left shift) -> RNE round ->
// exponent overflow / underflow clamp.
// ============================================================================
`timescale 1ns / 1ps

module fadd_comb (
    input  wire [31:0] a,
    input  wire [31:0] b,
    input  wire        sub,         // 1: a - b
    output reg  [31:0] result
);

    `include "rv32im_defs.vh"

    // ---- Unpack & classify ---------------------------------------------------
    wire        sign_a     = a[31];
    wire [7:0]  exp_a      = a[30:23];
    wire [22:0] frac_a     = a[22:0];
    wire        sign_b     = b[31];
    wire [7:0]  exp_b      = b[30:23];
    wire [22:0] frac_b     = b[22:0];
    wire        eff_sign_b = sign_b ^ sub;

    wire is_zero_a = (exp_a == 8'h00);
    wire is_zero_b = (exp_b == 8'h00);
    wire is_inf_a  = (exp_a == 8'hFF) && (frac_a == 23'd0);
    wire is_inf_b  = (exp_b == 8'hFF) && (frac_b == 23'd0);
    wire is_nan_a  = (exp_a == 8'hFF) && (frac_a != 23'd0);
    wire is_nan_b  = (exp_b == 8'hFF) && (frac_b != 23'd0);

    wire [23:0] sig_a = is_zero_a ? 24'd0 : {1'b1, frac_a};
    wire [23:0] sig_b = is_zero_b ? 24'd0 : {1'b1, frac_b};

    // ---- Magnitude ordering --------------------------------------------------
    wire        a_ge_b = ({exp_a, frac_a} >= {exp_b, frac_b});
    wire        sign_l = a_ge_b ? sign_a     : eff_sign_b;
    wire        sign_s = a_ge_b ? eff_sign_b : sign_a;
    wire [7:0]  exp_l  = a_ge_b ? exp_a      : exp_b;
    wire [7:0]  exp_s  = a_ge_b ? exp_b      : exp_a;
    wire [23:0] sig_l  = a_ge_b ? sig_a      : sig_b;
    wire [23:0] sig_s  = a_ge_b ? sig_b      : sig_a;

    // ---- Alignment (sticky right shift) ----------------------------------------
    wire [7:0]  exp_diff  = exp_l - exp_s;
    wire [4:0]  shamt     = (exp_diff > 8'd27) ? 5'd27 : exp_diff[4:0];
    wire [26:0] sig_l_ext = {sig_l, 3'b000};
    wire [26:0] sig_s_ext = {sig_s, 3'b000};
    wire [26:0] lost_mask = ~({27{1'b1}} << shamt);
    wire [26:0] sig_s_sh  = sig_s_ext >> shamt;
    wire        lost      = |(sig_s_ext & lost_mask);
    wire [26:0] sig_s_shifted = {sig_s_sh[26:1], sig_s_sh[0] | lost};

    // ---- Significand add / subtract ------------------------------------------
    wire        eff_add = (sign_l == sign_s);
    wire [27:0] raw_sum = eff_add ? ({1'b0, sig_l_ext} + {1'b0, sig_s_shifted})
                                  : ({1'b0, sig_l_ext} - {1'b0, sig_s_shifted});

    // ---- Leading-zero count of raw_sum[26:0] (priority encoder) ------------------
    reg [4:0] clz;
    integer   i;
    always @(*) begin
        clz = 5'd27;
        for (i = 0; i < 27; i = i + 1)
            if (raw_sum[i])
                clz = 5'd26 - i[4:0];
    end

    // ---- Normalize --------------------------------------------------------------
    wire        carry    = raw_sum[27];
    wire [26:0] sig_left = raw_sum[26:0] << clz;
    wire [26:0] norm_sig = carry ? {raw_sum[27:2], raw_sum[1] | raw_sum[0]} : sig_left;
    wire signed [9:0] exp_norm = carry ? ($signed({2'b00, exp_l}) + 10'sd1)
                                       : ($signed({2'b00, exp_l}) - $signed({5'd0, clz}));

    // ---- Round to nearest, ties to even ----------------------------------------------
    wire [22:0] norm_mant = norm_sig[25:3];
    wire        g_bit     = norm_sig[2];
    wire        r_bit     = norm_sig[1];
    wire        s_bit     = norm_sig[0];
    wire        round_up  = g_bit & (r_bit | s_bit | norm_mant[0]);
    wire [23:0] mant_rnd  = {1'b0, norm_mant} + {23'd0, round_up};
    wire signed [9:0] exp_final = exp_norm + $signed({9'd0, mant_rnd[23]});

    // ---- Result select ---------------------------------------------------------------
    always @(*) begin
        if (is_nan_a || is_nan_b || (is_inf_a && is_inf_b && (sign_a != eff_sign_b)))
            result = FP32_QNAN;
        else if (is_inf_a)
            result = {sign_a, 8'hFF, 23'd0};
        else if (is_inf_b)
            result = {eff_sign_b, 8'hFF, 23'd0};
        else if (is_zero_a && is_zero_b)
            result = (sign_a && eff_sign_b) ? FP32_NEG_ZERO : FP32_POS_ZERO;
        else if (is_zero_a)
            result = {eff_sign_b, exp_b, frac_b};
        else if (is_zero_b)
            result = {sign_a, exp_a, frac_a};
        else if (raw_sum == 28'd0)
            result = FP32_POS_ZERO;
        else if (exp_final >= 10'sd255)
            result = {sign_l, 8'hFF, 23'd0};
        else if (exp_final <= 10'sd0)
            result = {sign_l, 31'd0};
        else
            result = {sign_l, exp_final[7:0], mant_rnd[22:0]};
    end

endmodule
