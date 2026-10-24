// ============================================================================
// forwarding_unit.v
// EX-stage operand forwarding. EX/MEM has strict priority over MEM/WB.
//   FWD_NONE (2'b00) : ID/EX register value
//   FWD_MEM  (2'b10) : EX/MEM forwarded value
//   FWD_WB   (2'b01) : MEM/WB forwarded value
// ============================================================================
`timescale 1ns / 1ps

module forwarding_unit (
    input  wire [4:0] id_ex_rs1,
    input  wire [4:0] id_ex_rs2,
    input  wire       ex_mem_reg_write,
    input  wire [4:0] ex_mem_rd,
    input  wire       mem_wb_reg_write,
    input  wire [4:0] mem_wb_rd,
    output reg  [1:0] forward_a,
    output reg  [1:0] forward_b
);

    `include "rv32im_defs.vh"

    wire mem_fwd_a = ex_mem_reg_write && (ex_mem_rd != 5'd0) && (ex_mem_rd == id_ex_rs1);
    wire mem_fwd_b = ex_mem_reg_write && (ex_mem_rd != 5'd0) && (ex_mem_rd == id_ex_rs2);
    wire wb_fwd_a  = mem_wb_reg_write && (mem_wb_rd != 5'd0) && (mem_wb_rd == id_ex_rs1);
    wire wb_fwd_b  = mem_wb_reg_write && (mem_wb_rd != 5'd0) && (mem_wb_rd == id_ex_rs2);

    always @(*) begin
        if (mem_fwd_a)      forward_a = FWD_MEM;
        else if (wb_fwd_a)  forward_a = FWD_WB;
        else                forward_a = FWD_NONE;

        if (mem_fwd_b)      forward_b = FWD_MEM;
        else if (wb_fwd_b)  forward_b = FWD_WB;
        else                forward_b = FWD_NONE;
    end

endmodule
