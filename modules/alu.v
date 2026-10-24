// ============================================================================
// alu.v
// Base RV32I ALU: add/sub, logic, barrel shifter, compares, LUI, AUIPC.
// ============================================================================
`timescale 1ns / 1ps

module alu (
    input  wire [3:0]  alu_op,
    input  wire [31:0] a,       // rs1 (forwarded)
    input  wire [31:0] b,       // rs2 (forwarded) or immediate
    input  wire [31:0] pc,      // instruction PC (AUIPC)
    output reg  [31:0] result
);

    `include "rv32im_defs.vh"

    wire [4:0] shamt = b[4:0];

    always @(*) begin
        case (alu_op)
            ALU_ADD:   result = a + b;
            ALU_SUB:   result = a - b;
            ALU_SLL:   result = a << shamt;
            ALU_SLT:   result = {31'd0, ($signed(a) < $signed(b))};
            ALU_SLTU:  result = {31'd0, (a < b)};
            ALU_XOR:   result = a ^ b;
            ALU_SRL:   result = a >> shamt;
            ALU_SRA:   result = $signed(a) >>> shamt;
            ALU_OR:    result = a | b;
            ALU_AND:   result = a & b;
            ALU_LUI:   result = b;
            ALU_AUIPC: result = pc + b;
            default:   result = 32'd0;
        endcase
    end

endmodule
