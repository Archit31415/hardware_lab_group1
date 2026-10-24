// ============================================================================
// mem_wb_reg.v
// MEM/WB pipeline register. Load data is not latched here: the BRAM / MMIO
// read data arrives in WB directly from mmio_bus (synchronous read), and is
// aligned in WB using the latched address (wb_result[1:0]) and funct3.
//   Priority: reset > flush (clear to NOP bubble) > enable (stall when low).
// ============================================================================
`timescale 1ns / 1ps

module mem_wb_reg (
    input  wire        clk,
    input  wire        reset,
    input  wire        en,
    input  wire        flush,
    input  wire        mem_valid,
    input  wire [31:0] mem_pc,
    input  wire [31:0] mem_pc4,
    input  wire [31:0] mem_result,
    input  wire [2:0]  mem_funct3,
    input  wire [4:0]  mem_rd,
    input  wire        mem_reg_write,
    input  wire [1:0]  mem_wb_sel,
    input  wire        mem_is_fp,
    output reg         wb_valid,
    output reg  [31:0] wb_pc,
    output reg  [31:0] wb_pc4,
    output reg  [31:0] wb_result,
    output reg  [2:0]  wb_funct3,
    output reg  [4:0]  wb_rd,
    output reg         wb_reg_write,
    output reg  [1:0]  wb_wb_sel,
    output reg         wb_is_fp
);

    `include "rv32im_defs.vh"

    always @(posedge clk) begin
        if (reset || flush) begin
            wb_valid     <= 1'b0;
            wb_pc        <= 32'd0;
            wb_pc4       <= 32'd0;
            wb_result    <= 32'd0;
            wb_funct3    <= 3'd0;
            wb_rd        <= 5'd0;
            wb_reg_write <= 1'b0;
            wb_wb_sel    <= WB_ALU;
            wb_is_fp     <= 1'b0;
        end else if (en) begin
            wb_valid     <= mem_valid;
            wb_pc        <= mem_pc;
            wb_pc4       <= mem_pc4;
            wb_result    <= mem_result;
            wb_funct3    <= mem_funct3;
            wb_rd        <= mem_rd;
            wb_reg_write <= mem_reg_write;
            wb_wb_sel    <= mem_wb_sel;
            wb_is_fp     <= mem_is_fp;
        end
    end

endmodule
