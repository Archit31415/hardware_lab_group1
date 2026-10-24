// ============================================================================
// if_id_reg.v
// IF/ID pipeline register. PC and instruction are latched together so their
// alignment is preserved across stalls and flushes. The branch prediction
// made in IF travels with the instruction for verification in EX.
//   Priority: reset > flush (clear to NOP) > enable (stall when low).
// ============================================================================
`timescale 1ns / 1ps

module if_id_reg (
    input  wire        clk,
    input  wire        reset,
    input  wire        en,
    input  wire        flush,
    input  wire [31:0] if_pc,
    input  wire [31:0] if_inst,
    input  wire        if_pred_taken,
    input  wire [31:0] if_pred_target,
    output reg  [31:0] id_pc,
    output reg  [31:0] id_inst,
    output reg         id_valid,
    output reg         id_pred_taken,
    output reg  [31:0] id_pred_target
);

    `include "rv32im_defs.vh"

    always @(posedge clk) begin
        if (reset || flush) begin
            id_pc    <= 32'd0;
            id_inst        <= NOP;
            id_valid       <= 1'b0;
            id_pred_taken  <= 1'b0;
            id_pred_target <= 32'd0;
        end else if (en) begin
            id_pc          <= if_pc;
            id_inst        <= if_inst;
            id_valid       <= 1'b1;
            id_pred_taken  <= if_pred_taken;
            id_pred_target <= if_pred_target;
        end
    end

endmodule
