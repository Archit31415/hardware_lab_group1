// ============================================================================
// ex_mem_reg.v
// EX/MEM pipeline register.
//   Priority: reset > flush (clear to NOP bubble) > enable (stall when low).
// ============================================================================
`timescale 1ns / 1ps

module ex_mem_reg (
    input  wire        clk,
    input  wire        reset,
    input  wire        en,
    input  wire        flush,
    input  wire        ex_valid,
    input  wire [31:0] ex_pc,
    input  wire [31:0] ex_pc4,
    input  wire [31:0] ex_result,
    input  wire [31:0] ex_store_data,
    input  wire [4:0]  ex_rd,
    input  wire [2:0]  ex_funct3,
    input  wire        ex_reg_write,
    input  wire        ex_mem_read,
    input  wire        ex_mem_write,
    input  wire [1:0]  ex_wb_sel,
    input  wire        ex_is_fp,
    output reg         mem_valid,
    output reg  [31:0] mem_pc,
    output reg  [31:0] mem_pc4,
    output reg  [31:0] mem_result,
    output reg  [31:0] mem_store_data,
    output reg  [4:0]  mem_rd,
    output reg  [2:0]  mem_funct3,
    output reg         mem_reg_write,
    output reg         mem_mem_read,
    output reg         mem_mem_write,
    output reg  [1:0]  mem_wb_sel,
    output reg         mem_is_fp
);

    `include "rv32im_defs.vh"

    always @(posedge clk) begin
        if (reset || flush) begin
            mem_valid      <= 1'b0;
            mem_pc         <= 32'd0;
            mem_pc4        <= 32'd0;
            mem_result     <= 32'd0;
            mem_store_data <= 32'd0;
            mem_rd         <= 5'd0;
            mem_funct3     <= 3'd0;
            mem_reg_write  <= 1'b0;
            mem_mem_read   <= 1'b0;
            mem_mem_write  <= 1'b0;
            mem_wb_sel     <= WB_ALU;
            mem_is_fp      <= 1'b0;
        end else if (en) begin
            mem_valid      <= ex_valid;
            mem_pc         <= ex_pc;
            mem_pc4        <= ex_pc4;
            mem_result     <= ex_result;
            mem_store_data <= ex_store_data;
            mem_rd         <= ex_rd;
            mem_funct3     <= ex_funct3;
            mem_reg_write  <= ex_reg_write;
            mem_mem_read   <= ex_mem_read;
            mem_mem_write  <= ex_mem_write;
            mem_wb_sel     <= ex_wb_sel;
            mem_is_fp      <= ex_is_fp;
        end
    end

endmodule
