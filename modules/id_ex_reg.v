// ============================================================================
// id_ex_reg.v
// ID/EX pipeline register.
//   Priority: reset > flush (clear to NOP bubble) > enable (stall when low).
// ============================================================================
`timescale 1ns / 1ps

module id_ex_reg (
    input  wire        clk,
    input  wire        reset,
    input  wire        en,
    input  wire        flush,
    // Datapath
    input  wire        id_valid,
    input  wire [31:0] id_pc,
    input  wire [31:0] id_pc4,
    input  wire [31:0] id_rs1_data,
    input  wire [31:0] id_rs2_data,
    input  wire [31:0] id_imm,
    input  wire [4:0]  id_rs1,
    input  wire [4:0]  id_rs2,
    input  wire [4:0]  id_rd,
    input  wire [2:0]  id_funct3,
    // Control
    input  wire        id_reg_write,
    input  wire        id_mem_read,
    input  wire        id_mem_write,
    input  wire        id_branch,
    input  wire        id_jal,
    input  wire        id_jalr,
    input  wire        id_alu_src_b,
    input  wire [3:0]  id_alu_op,
    input  wire [1:0]  id_wb_sel,
    input  wire        id_is_mul,
    input  wire        id_is_div,
    input  wire        id_is_fp_op,
    input  wire [1:0]  id_fpu_op,
    input  wire        id_pred_taken,
    input  wire [31:0] id_pred_target,
    // Outputs
    output reg         ex_valid,
    output reg  [31:0] ex_pc,
    output reg  [31:0] ex_pc4,
    output reg  [31:0] ex_rs1_data,
    output reg  [31:0] ex_rs2_data,
    output reg  [31:0] ex_imm,
    output reg  [4:0]  ex_rs1,
    output reg  [4:0]  ex_rs2,
    output reg  [4:0]  ex_rd,
    output reg  [2:0]  ex_funct3,
    output reg         ex_reg_write,
    output reg         ex_mem_read,
    output reg         ex_mem_write,
    output reg         ex_branch,
    output reg         ex_jal,
    output reg         ex_jalr,
    output reg         ex_alu_src_b,
    output reg  [3:0]  ex_alu_op,
    output reg  [1:0]  ex_wb_sel,
    output reg         ex_is_mul,
    output reg         ex_is_div,
    output reg         ex_is_fp_op,
    output reg  [1:0]  ex_fpu_op,
    output reg         ex_pred_taken,
    output reg  [31:0] ex_pred_target
);

    `include "rv32im_defs.vh"

    always @(posedge clk) begin
        if (reset || flush) begin
            ex_valid     <= 1'b0;
            ex_pc        <= 32'd0;
            ex_pc4       <= 32'd0;
            ex_rs1_data  <= 32'd0;
            ex_rs2_data  <= 32'd0;
            ex_imm       <= 32'd0;
            ex_rs1       <= 5'd0;
            ex_rs2       <= 5'd0;
            ex_rd        <= 5'd0;
            ex_funct3    <= 3'd0;
            ex_reg_write <= 1'b0;
            ex_mem_read  <= 1'b0;
            ex_mem_write <= 1'b0;
            ex_branch    <= 1'b0;
            ex_jal       <= 1'b0;
            ex_jalr      <= 1'b0;
            ex_alu_src_b <= 1'b0;
            ex_alu_op    <= ALU_ADD;
            ex_wb_sel    <= WB_ALU;
            ex_is_mul    <= 1'b0;
            ex_is_div    <= 1'b0;
            ex_is_fp_op  <= 1'b0;
            ex_fpu_op    <= FPU_ADD;
            ex_pred_taken  <= 1'b0;
            ex_pred_target <= 32'd0;
        end else if (en) begin
            ex_valid     <= id_valid;
            ex_pc        <= id_pc;
            ex_pc4       <= id_pc4;
            ex_rs1_data  <= id_rs1_data;
            ex_rs2_data  <= id_rs2_data;
            ex_imm       <= id_imm;
            ex_rs1       <= id_rs1;
            ex_rs2       <= id_rs2;
            ex_rd        <= id_rd;
            ex_funct3    <= id_funct3;
            ex_reg_write <= id_reg_write;
            ex_mem_read  <= id_mem_read;
            ex_mem_write <= id_mem_write;
            ex_branch    <= id_branch;
            ex_jal       <= id_jal;
            ex_jalr      <= id_jalr;
            ex_alu_src_b <= id_alu_src_b;
            ex_alu_op    <= id_alu_op;
            ex_wb_sel    <= id_wb_sel;
            ex_is_mul    <= id_is_mul;
            ex_is_div    <= id_is_div;
            ex_is_fp_op  <= id_is_fp_op;
            ex_fpu_op    <= id_fpu_op;
            ex_pred_taken  <= id_pred_taken;
            ex_pred_target <= id_pred_target;
        end
    end

endmodule
