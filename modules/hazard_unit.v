// ============================================================================
// hazard_unit.v
// Pipeline stall / flush controller.
//
// Priority (highest first):
//   1. Divider busy  : DIV-class instruction in EX and div_busy, or FDIV.S
//                      in EX and fdiv_busy. Freeze PC, IF/ID, ID/EX;
//                      bubble into EX/MEM.
//   2. PC redirect   : branch / JAL / JALR misprediction resolved in EX.
//                      Redirect PC, flush IF/ID and ID/EX (2-cycle penalty).
//   3. Load-use      : LOAD in EX whose rd matches rs1/rs2 of the instruction
//                      in ID. Freeze PC and IF/ID, bubble into ID/EX.
//
// All three conditions are keyed on the instruction in EX and are therefore
// mutually exclusive in practice; the explicit priority makes the behaviour
// fully defined regardless.
// ============================================================================
`timescale 1ns / 1ps

module hazard_unit (
    // Load-use detection
    input  wire       id_ex_mem_read,
    input  wire [4:0] id_ex_rd,
    input  wire [4:0] if_id_rs1,
    input  wire [4:0] if_id_rs2,
    // Divider
    input  wire       id_ex_is_div,
    input  wire       div_busy,
    // FP divider
    input  wire       id_ex_is_fdiv,
    input  wire       fdiv_busy,
    // Control hazard
    input  wire       ex_pc_redirect,
    // Stall / flush controls
    output reg        pc_en,
    output reg        if_id_en,
    output reg        if_id_flush,
    output reg        id_ex_en,
    output reg        id_ex_flush,
    output reg        ex_mem_en,
    output reg        ex_mem_flush,
    output reg        mem_wb_en,
    output reg        mem_wb_flush,
    // Stall events (performance counters)
    output wire       div_stall,         // integer divider only (PERF_STALL_DIV)
    output wire       load_use_stall
);

    wire load_use  = id_ex_mem_read && (id_ex_rd != 5'd0) &&
                     ((id_ex_rd == if_id_rs1) || (id_ex_rd == if_id_rs2));

    wire mc_stall = (id_ex_is_div && div_busy) || (id_ex_is_fdiv && fdiv_busy);

    assign div_stall      = id_ex_is_div && div_busy;
    assign load_use_stall = !mc_stall && !ex_pc_redirect && load_use;

    always @(*) begin
        pc_en        = 1'b1;
        if_id_en     = 1'b1;
        if_id_flush  = 1'b0;
        id_ex_en     = 1'b1;
        id_ex_flush  = 1'b0;
        ex_mem_en    = 1'b1;
        ex_mem_flush = 1'b0;
        mem_wb_en    = 1'b1;
        mem_wb_flush = 1'b0;

        if (mc_stall) begin
            pc_en        = 1'b0;
            if_id_en     = 1'b0;
            id_ex_en     = 1'b0;
            ex_mem_flush = 1'b1;
        end else if (ex_pc_redirect) begin
            if_id_flush  = 1'b1;
            id_ex_flush  = 1'b1;
        end else if (load_use) begin
            pc_en        = 1'b0;
            if_id_en     = 1'b0;
            id_ex_flush  = 1'b1;
        end
    end

endmodule
