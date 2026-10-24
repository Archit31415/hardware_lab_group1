// ============================================================================
// rv32m_div.v
// RV32M multi-cycle divider FSM with a compile-time selectable engine:
//
//   USE_RADIX4 = 0 : 32-iteration radix-2 NON-RESTORING engine (1 bit/cycle)
//   USE_RADIX4 = 1 : 16-iteration radix-4 RESTORING engine    (2 bits/cycle)
//
//   IDLE     : wait for start. RISC-V corner cases are detected here and
//              resolved combinationally in the SAME cycle (div_done = 1,
//              div_busy = 0, no pipeline stall):
//                - divide by zero  : DIV/DIVU -> 0xFFFF_FFFF, REM/REMU -> rs1
//                - signed overflow : DIV -> 0x8000_0000, REM -> 0
//              Otherwise the operands are latched and the FSM enters INIT.
//   INIT     : convert signed operands to unsigned magnitudes |A|, |B| and
//              record q_neg = rs1[31] ^ rs2[31], r_neg = rs1[31].
//   CALC     : 16 (radix-4) or 32 (radix-2) shift / subtract iterations.
//   FINALIZE : restore a negative radix-2 remainder, re-apply the signs,
//              assert div_done for one cycle with div_result valid.
//
// Latency (cycles the instruction spends in EX):
//   radix-2 : 1 + 1 + 32 + 1 = 35  (34 stall cycles)
//   radix-4 : 1 + 1 + 16 + 1 = 19  (18 stall cycles)
//   corner  : 1                    ( 0 stall cycles)
// ============================================================================
`timescale 1ns / 1ps

module rv32m_div #(
    parameter USE_RADIX4 = 1
) (
    input  wire        clk,
    input  wire        reset,
    input  wire        start,       // DIV-class instruction present in EX
    input  wire [2:0]  funct3,      // DIV / DIVU / REM / REMU
    input  wire [31:0] rs1,         // dividend
    input  wire [31:0] rs2,         // divisor
    output wire        div_busy,
    output wire        div_done,
    output reg  [31:0] div_result
);

    `include "rv32im_defs.vh"

    localparam [1:0] S_IDLE     = 2'd0,
                     S_INIT     = 2'd1,
                     S_CALC     = 2'd2,
                     S_FINALIZE = 2'd3;

    localparam [4:0] LAST_ITER = USE_RADIX4 ? 5'd15 : 5'd31;

    reg  [1:0]  state;
    reg  [31:0] a_reg;          // raw dividend (latched in IDLE)
    reg  [31:0] b_reg;          // raw divisor  (latched in IDLE)
    reg  [31:0] d_reg;          // divisor magnitude
    reg  [32:0] p_reg;          // partial remainder (signed for radix-2)
    reg  [31:0] q_reg;          // quotient / shifted dividend
    reg  [4:0]  count;
    reg         is_rem;
    reg         is_signed;
    reg         q_neg;
    reg         r_neg;

    // ---- Decode of the incoming operation / corner cases -------------------
    wire start_rem    = funct3[1];          // REM / REMU
    wire start_signed = ~funct3[0];         // DIV / REM
    wire div_by_zero  = (rs2 == 32'd0);
    wire sgn_overflow = start_signed && (rs1 == 32'h8000_0000) && (rs2 == 32'hFFFF_FFFF);
    wire corner       = div_by_zero || sgn_overflow;
    wire fast_done    = (state == S_IDLE) && start && corner;

    reg [31:0] corner_val;
    always @(*) begin
        if (div_by_zero)
            corner_val = start_rem ? rs1 : 32'hFFFF_FFFF;
        else
            corner_val = start_rem ? 32'h0000_0000 : 32'h8000_0000;
    end

    // ---- One CALC iteration --------------------------------------------------
    reg  [32:0] p_next;
    reg  [31:0] q_next;

    generate
        if (USE_RADIX4) begin : g_radix4
            // Restoring radix-4: shift 2 dividend bits in, compare in parallel
            // against 3D / 2D / 1D, subtract the largest multiple that fits.
            wire [33:0] rem_shifted = {p_reg[31:0], q_reg[31:30]};
            wire [33:0] d1   = {2'b00, d_reg};
            wire [33:0] d2   = {1'b0, d_reg, 1'b0};
            wire [33:0] d3   = d1 + d2;
            wire [33:0] r_m1 = rem_shifted - d1;
            wire [33:0] r_m2 = rem_shifted - d2;
            wire [33:0] r_m3 = rem_shifted - d3;
            wire        ge3  = (rem_shifted >= d3);
            wire        ge2  = (rem_shifted >= d2);
            wire        ge1  = (rem_shifted >= d1);

            always @(*) begin
                if (ge3) begin
                    p_next = {1'b0, r_m3[31:0]};
                    q_next = {q_reg[29:0], 2'b11};
                end else if (ge2) begin
                    p_next = {1'b0, r_m2[31:0]};
                    q_next = {q_reg[29:0], 2'b10};
                end else if (ge1) begin
                    p_next = {1'b0, r_m1[31:0]};
                    q_next = {q_reg[29:0], 2'b01};
                end else begin
                    p_next = {1'b0, rem_shifted[31:0]};
                    q_next = {q_reg[29:0], 2'b00};
                end
            end
        end else begin : g_radix2
            // Non-restoring radix-2: add or subtract D depending on the sign
            // of the partial remainder; quotient bit = ~sign of the result.
            wire [33:0] p_shift = {p_reg, q_reg[31]};
            wire [33:0] d_ext   = {2'b00, d_reg};
            wire [33:0] p_sum   = p_reg[32] ? (p_shift + d_ext) : (p_shift - d_ext);

            always @(*) begin
                p_next = p_sum[32:0];       // result lies in [-D, D): fits 33 bits
                q_next = {q_reg[30:0], ~p_sum[32]};
            end
        end
    endgenerate

    // ---- Finalisation --------------------------------------------------------
    // Radix-4 keeps p_reg[32] = 0, so the restore step is a no-op for it.
    wire [32:0] p_restored = p_reg[32] ? (p_reg + {1'b0, d_reg}) : p_reg;
    wire [31:0] rem_mag    = p_restored[31:0];
    wire [31:0] quot_final = q_neg ? (~q_reg   + 32'd1) : q_reg;
    wire [31:0] rem_final  = r_neg ? (~rem_mag + 32'd1) : rem_mag;

    assign div_busy = ((state == S_IDLE) && start && !corner) ||
                       (state == S_INIT) ||
                       (state == S_CALC);
    assign div_done = fast_done || (state == S_FINALIZE);

    always @(*) begin
        if (fast_done)
            div_result = corner_val;
        else if (state == S_FINALIZE)
            div_result = is_rem ? rem_final : quot_final;
        else
            div_result = 32'd0;
    end

    always @(posedge clk) begin
        if (reset) begin
            state     <= S_IDLE;
            a_reg     <= 32'd0;
            b_reg     <= 32'd0;
            d_reg     <= 32'd0;
            p_reg     <= 33'd0;
            q_reg     <= 32'd0;
            count     <= 5'd0;
            is_rem    <= 1'b0;
            is_signed <= 1'b0;
            q_neg     <= 1'b0;
            r_neg     <= 1'b0;
        end else begin
            case (state)
                S_IDLE: begin
                    if (start && !corner) begin
                        a_reg     <= rs1;
                        b_reg     <= rs2;
                        is_rem    <= start_rem;
                        is_signed <= start_signed;
                        state     <= S_INIT;
                    end
                end

                S_INIT: begin
                    d_reg <= (is_signed && b_reg[31]) ? (~b_reg + 32'd1) : b_reg;
                    q_reg <= (is_signed && a_reg[31]) ? (~a_reg + 32'd1) : a_reg;
                    p_reg <= 33'd0;
                    q_neg <= is_signed && (a_reg[31] ^ b_reg[31]);
                    r_neg <= is_signed &&  a_reg[31];
                    count <= 5'd0;
                    state <= S_CALC;
                end

                S_CALC: begin
                    p_reg <= p_next;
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

endmodule
