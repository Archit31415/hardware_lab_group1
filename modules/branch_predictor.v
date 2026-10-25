// ============================================================================
// branch_predictor.v
// IF-stage dynamic branch predictor: cascaded BHT -> BTB, plus a RAS.
//
//   BHT : 64 x 2-bit saturating counters indexed by pc[7:2]
//         (00 SNT, 01 WNT, 10 WT, 11 ST; reset to 01). Direction = cnt[1].
//   BTB : 64 entries {valid, tag = pc[31:8], target[31:0]} indexed by pc[7:2].
//         Cascaded gate: a BTB target is used only when the BHT predicts
//         taken AND the entry is valid AND the tag matches.
//   RAS : 8-entry circular return-address stack fed by an IF-stage predecode
//         of the fetched instruction:
//           call   : JAL / JALR with rd == x1         -> push pc + 4
//           return : JALR with rs1 == x1 and rd == x0  -> predict & pop top
//         The RAS has priority over the BTB for returns while it holds
//         entries (a saturating occupancy count avoids predicting from an
//         empty stack).
//
// The RAS is updated only when the fetched instruction actually advances
// into ID (if_advance), i.e. not while IF is frozen and not in the cycle an
// EX redirect squashes it. Speculative wrong-path pushes/pops can still occur
// for the instruction already in ID; they only affect prediction accuracy,
// never correctness (every prediction is verified in EX).
//
// Training (EX): every resolved branch / JAL / JALR updates the BHT counter
// at ex_pc[7:2] (+1 taken, -1 not-taken, saturating) and, when taken, writes
// {1, ex_pc[31:8], target} into the BTB.
//
// ENABLE = 0 disables prediction (always predict not-taken) for baseline
// benchmarking.
// ============================================================================
`timescale 1ns / 1ps

module branch_predictor #(
    parameter ENABLE = 1
) (
    input  wire        clk,
    input  wire        reset,
    // IF lookup
    input  wire [31:0] if_pc,
    input  wire [31:0] if_inst,
    input  wire        if_advance,
    output wire        pred_taken,
    output wire [31:0] pred_target,
    // EX training
    input  wire        ex_update,
    input  wire        ex_taken,
    input  wire [31:0] ex_pc,
    input  wire [31:0] ex_target
);

    `include "rv32im_defs.vh"

    // ---- Storage -------------------------------------------------------------
    reg [1:0]  bht        [0:63];
    reg        btb_valid  [0:63];
    reg [23:0] btb_tag    [0:63];
    reg [31:0] btb_target [0:63];
    reg [31:0] ras        [0:7];
    reg [2:0]  ras_sp;              // next free slot; top = ras[ras_sp - 1]
    reg [3:0]  ras_cnt;             // valid entries, saturates at 8

    // ---- Lookup ----------------------------------------------------------------
    wire [5:0]  if_idx   = if_pc[7:2];
    wire        bht_pred_taken = bht[if_idx][1];
    wire        btb_hit  = btb_valid[if_idx] && (btb_tag[if_idx] == if_pc[31:8]);
    wire        pred_use_btb = bht_pred_taken && btb_hit;

    wire [6:0]  pd_op    = if_inst[`OPCODE];
    wire [4:0]  pd_rd    = if_inst[`RD];
    wire [4:0]  pd_rs1   = if_inst[`RS1];
    wire        pd_call  = ((pd_op == JAL) || (pd_op == JALR)) && (pd_rd == 5'd1);
    wire        pd_ret   = (pd_op == JALR) && (pd_rs1 == 5'd1) && (pd_rd == 5'd0);
    wire [2:0]  ras_top_idx = ras_sp - 3'd1;
    wire [31:0] ras_top  = ras[ras_top_idx];
    wire        pred_use_ras = pd_ret && (ras_cnt != 4'd0);

    assign pred_taken  = (ENABLE != 0) && (pred_use_ras || pred_use_btb);
    assign pred_target = pred_use_ras ? ras_top : btb_target[if_idx];

    // ---- RAS update (IF) ---------------------------------------------------------
    always @(posedge clk) begin
        if (reset) begin
            ras_sp  <= 3'd0;
            ras_cnt <= 4'd0;
        end else if (if_advance) begin
            if (pd_call) begin
                ras[ras_sp] <= if_pc + 32'd4;
                ras_sp      <= ras_sp + 3'd1;
                if (ras_cnt != 4'd8)
                    ras_cnt <= ras_cnt + 4'd1;
            end else if (pred_use_ras) begin
                ras_sp  <= ras_sp - 3'd1;
                ras_cnt <= ras_cnt - 4'd1;
            end
        end
    end

    // ---- Training (EX) -------------------------------------------------------------
    wire [5:0] ex_idx = ex_pc[7:2];

    integer i;
    always @(posedge clk) begin
        if (reset) begin
            for (i = 0; i < 64; i = i + 1) begin
                bht[i]       <= 2'b01;
                btb_valid[i] <= 1'b0;
            end
        end else if (ex_update) begin
            if (ex_taken) begin
                if (bht[ex_idx] != 2'b11)
                    bht[ex_idx] <= bht[ex_idx] + 2'b01;
                btb_valid[ex_idx] <= 1'b1;
            end else begin
                if (bht[ex_idx] != 2'b00)
                    bht[ex_idx] <= bht[ex_idx] - 2'b01;
            end
        end
    end

    // Tag / target arrays: no reset (distributed RAM)
    always @(posedge clk) begin
        if (ex_update && ex_taken) begin
            btb_tag[ex_idx]    <= ex_pc[31:8];
            btb_target[ex_idx] <= ex_target;
        end
    end

endmodule
