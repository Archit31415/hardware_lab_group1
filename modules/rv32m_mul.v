// ============================================================================
// rv32m_mul.v
// RV32M multiplier. Both operands are extended to 33-bit signed values so a
// single signed 33x33 -> 66-bit multiplier covers MUL/MULH/MULHSU/MULHU and
// maps cleanly onto DSP48E1 slices.
// ============================================================================
`timescale 1ns / 1ps

module rv32m_mul (
    input  wire [2:0]  funct3,
    input  wire [31:0] rs1,
    input  wire [31:0] rs2,
    output reg  [31:0] result
);

    `include "rv32im_defs.vh"

    reg signed [32:0] op_a;
    reg signed [32:0] op_b;

    always @(*) begin
        case (funct3)
            MULHSU: begin
                op_a = {rs1[31], rs1};
                op_b = {1'b0,    rs2};
            end
            MULHU: begin
                op_a = {1'b0, rs1};
                op_b = {1'b0, rs2};
            end
            default: begin // MUL, MULH
                op_a = {rs1[31], rs1};
                op_b = {rs2[31], rs2};
            end
        endcase
    end

    (* use_dsp = "yes" *)
    wire signed [65:0] prod = op_a * op_b;

    always @(*) begin
        if (funct3 == MUL)
            result = prod[31:0];
        else
            result = prod[63:32];
    end

endmodule
