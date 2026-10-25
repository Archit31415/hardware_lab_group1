// ============================================================================
// rv32im_core.v
// 5-stage pipelined RV32IM + Zfinx FP32 core (IF, ID, EX, MEM, WB).
//
//   - Dynamic branch prediction in IF (BHT -> BTB cascade + RAS); every
//     branch / JAL / JALR is verified in EX, a misprediction redirects the
//     PC and flushes IF/ID + ID/EX (2-cycle penalty). Correct predictions
//     cost 0 cycles.
//   - Full EX/MEM and MEM/WB forwarding to EX, WB->ID regfile bypass.
//   - 1-cycle load-use stall.
//   - Single-cycle 33x33 DSP multiplier, multi-cycle radix-2/radix-4 divider.
//   - IEEE-754 FP32 unit (rv32f_fpu) in EX: single-cycle FADD.S / FSUB.S /
//     FMUL.S, multi-cycle FDIV.S. FP values live in the integer register
//     file (Zfinx), so the existing forwarding / bypass / load-use paths
//     serve FP operands unchanged.
//
// Memory interfaces are SYNCHRONOUS-READ (block RAM):
//   imem : imem_addr is the address of the NEXT fetch; imem_rdata returns
//          the instruction for the current PC one cycle later. While IF is
//          frozen the current PC is re-presented so the output holds.
//   dmem : address / write data / strobes are driven in MEM; read data is
//          returned one cycle later and consumed (aligned) in WB.
//
// Parameters:
//   RESET_PC   : reset vector
//   USE_RADIX4 : 1 = radix-4 dividers (DIV: 16 iterations, FDIV.S: 13),
//                0 = radix-2 dividers (DIV: 32 iterations, FDIV.S: 26)
//   USE_BPRED  : 1 = dynamic branch prediction, 0 = always not-taken
// ============================================================================
`timescale 1ns / 1ps

module rv32im_core #(
    parameter [31:0] RESET_PC   = 32'h0000_0000,
    parameter        USE_RADIX4 = 1,
    parameter        USE_BPRED  = 1
) (
    input  wire        clk,
    input  wire        reset,

    // Instruction memory (synchronous read)
    output wire [31:0] imem_addr,
    input  wire [31:0] imem_rdata,

    // Data memory / MMIO bus (synchronous read, data valid in WB)
    output wire [31:0] dmem_addr,
    output wire [31:0] dmem_wdata,
    output wire [3:0]  dmem_wstrb,
    output wire        dmem_we,
    output wire        dmem_re,
    input  wire [31:0] dmem_rdata,

    // Retirement trace (WB stage)
    output wire        retire_valid,
    output wire [31:0] retire_pc,

    // Performance events
    output wire        perf_branch,       // conditional branch resolved in EX
    output wire        perf_mispred,      // misprediction flush from EX
    output wire        perf_stall_div,    // cycle stalled on the divider
    output wire        perf_stall_lu,     // cycle stalled on a load-use hazard
    output wire        perf_fp_op         // OP-FP instruction committed in WB
);

    `include "rv32im_defs.vh"

    // ------------------------------------------------------------------------
    // Hazard / control wires
    // ------------------------------------------------------------------------
    wire        pc_en, if_id_en, if_id_flush, id_ex_en, id_ex_flush;
    wire        ex_mem_en, ex_mem_flush, mem_wb_en, mem_wb_flush;
    wire        ex_mispred;
    wire [31:0] ex_redirect_pc;
    wire        div_busy, div_done;
    wire        fdiv_busy, fdiv_done;
    wire        hz_div_stall, hz_load_use_stall;

    // EX training signals for the predictor
    wire        ex_is_ctrl;
    wire        ex_actual_taken;
    wire [31:0] ex_actual_target;
    wire [31:0] ex_pc;

    // ========================================================================
    // IF
    // ========================================================================
    reg  [31:0] pc;
    wire [31:0] pc_plus4 = pc + 32'd4;
    wire [31:0] if_inst  = imem_rdata;
    wire        bp_pred_taken;
    wire [31:0] bp_pred_target;

    wire [31:0] next_pc = ex_mispred    ? ex_redirect_pc :
                          bp_pred_taken ? bp_pred_target :
                                          pc_plus4;

    // Synchronous I-BRAM: present the address of the instruction that will
    // be in IF next cycle.
    assign imem_addr = reset ? RESET_PC :
                       pc_en ? next_pc  :
                               pc;

    always @(posedge clk) begin
        if (reset)
            pc <= RESET_PC;
        else if (pc_en)
            pc <= next_pc;
    end

    branch_predictor #(.ENABLE(USE_BPRED)) u_bpred (
        .clk         (clk),
        .reset       (reset),
        .if_pc       (pc),
        .if_inst     (if_inst),
        .if_advance  (pc_en && !ex_mispred),
        .pred_taken  (bp_pred_taken),
        .pred_target (bp_pred_target),
        .ex_update   (ex_is_ctrl),
        .ex_taken    (ex_actual_taken),
        .ex_pc       (ex_pc),
        .ex_target   (ex_actual_target)
    );

    wire [31:0] id_pc, id_inst, id_pred_target;
    wire        id_valid, id_pred_taken;

    if_id_reg u_if_id (
        .clk            (clk),
        .reset          (reset),
        .en             (if_id_en),
        .flush          (if_id_flush),
        .if_pc          (pc),
        .if_inst        (if_inst),
        .if_pred_taken  (bp_pred_taken),
        .if_pred_target (bp_pred_target),
        .id_pc          (id_pc),
        .id_inst        (id_inst),
        .id_valid       (id_valid),
        .id_pred_taken  (id_pred_taken),
        .id_pred_target (id_pred_target)
    );

    // ========================================================================
    // ID
    // ========================================================================
    wire [4:0]  id_rs1    = id_inst[`RS1];
    wire [4:0]  id_rs2    = id_inst[`RS2];
    wire [4:0]  id_rd     = id_inst[`RD];
    wire [2:0]  id_funct3 = id_inst[`FUNC3];
    wire [31:0] id_pc4    = id_pc + 32'd4;

    wire        id_reg_write, id_mem_read, id_mem_write, id_branch;
    wire        id_jal, id_jalr, id_alu_src_b, id_is_mul, id_is_div;
    wire        id_is_fp_op;
    wire [1:0]  id_fpu_op;
    wire [3:0]  id_alu_op;
    wire [2:0]  id_imm_sel;
    wire [1:0]  id_wb_sel;
    wire [31:0] id_imm, id_rs1_data, id_rs2_data;

    // WB-stage signals (declared early for regfile write port)
    wire        wb_valid, wb_reg_write;
    wire [31:0] wb_pc, wb_pc4, wb_result;
    wire [2:0]  wb_funct3;
    wire [4:0]  wb_rd;
    wire [1:0]  wb_wb_sel;
    wire        wb_is_fp;
    reg  [31:0] wb_data;

    control_unit u_ctrl (
        .inst      (id_inst),
        .reg_write (id_reg_write),
        .mem_read  (id_mem_read),
        .mem_write (id_mem_write),
        .branch    (id_branch),
        .jal       (id_jal),
        .jalr      (id_jalr),
        .alu_src_b (id_alu_src_b),
        .alu_op    (id_alu_op),
        .imm_sel   (id_imm_sel),
        .wb_sel    (id_wb_sel),
        .is_mul    (id_is_mul),
        .is_div    (id_is_div),
        .is_fp_op  (id_is_fp_op),
        .fpu_op    (id_fpu_op)
    );

    imm_gen u_imm (
        .inst    (id_inst),
        .imm_sel (id_imm_sel),
        .imm     (id_imm)
    );

    regfile u_regfile (
        .clk      (clk),
        .rs1_addr (id_rs1),
        .rs2_addr (id_rs2),
        .rs1_data (id_rs1_data),
        .rs2_data (id_rs2_data),
        .we       (wb_reg_write),
        .rd_addr  (wb_rd),
        .rd_data  (wb_data)
    );

    wire        ex_valid;
    wire [31:0] ex_pc4, ex_rs1_data, ex_rs2_data, ex_imm, ex_pred_target;
    wire [4:0]  ex_rs1, ex_rs2, ex_rd;
    wire [2:0]  ex_funct3;
    wire        ex_reg_write, ex_mem_read, ex_mem_write, ex_branch;
    wire        ex_jal, ex_jalr, ex_alu_src_b, ex_is_mul, ex_is_div;
    wire        ex_pred_taken;
    wire        ex_is_fp_op;
    wire [1:0]  ex_fpu_op;
    wire [3:0]  ex_alu_op;
    wire [1:0]  ex_wb_sel;

    id_ex_reg u_id_ex (
        .clk            (clk),
        .reset          (reset),
        .en             (id_ex_en),
        .flush          (id_ex_flush),
        .id_valid       (id_valid),
        .id_pc          (id_pc),
        .id_pc4         (id_pc4),
        .id_rs1_data    (id_rs1_data),
        .id_rs2_data    (id_rs2_data),
        .id_imm         (id_imm),
        .id_rs1         (id_rs1),
        .id_rs2         (id_rs2),
        .id_rd          (id_rd),
        .id_funct3      (id_funct3),
        .id_reg_write   (id_reg_write),
        .id_mem_read    (id_mem_read),
        .id_mem_write   (id_mem_write),
        .id_branch      (id_branch),
        .id_jal         (id_jal),
        .id_jalr        (id_jalr),
        .id_alu_src_b   (id_alu_src_b),
        .id_alu_op      (id_alu_op),
        .id_wb_sel      (id_wb_sel),
        .id_is_mul      (id_is_mul),
        .id_is_div      (id_is_div),
        .id_is_fp_op    (id_is_fp_op),
        .id_fpu_op      (id_fpu_op),
        .id_pred_taken  (id_pred_taken),
        .id_pred_target (id_pred_target),
        .ex_valid       (ex_valid),
        .ex_pc          (ex_pc),
        .ex_pc4         (ex_pc4),
        .ex_rs1_data    (ex_rs1_data),
        .ex_rs2_data    (ex_rs2_data),
        .ex_imm         (ex_imm),
        .ex_rs1         (ex_rs1),
        .ex_rs2         (ex_rs2),
        .ex_rd          (ex_rd),
        .ex_funct3      (ex_funct3),
        .ex_reg_write   (ex_reg_write),
        .ex_mem_read    (ex_mem_read),
        .ex_mem_write   (ex_mem_write),
        .ex_branch      (ex_branch),
        .ex_jal         (ex_jal),
        .ex_jalr        (ex_jalr),
        .ex_alu_src_b   (ex_alu_src_b),
        .ex_alu_op      (ex_alu_op),
        .ex_wb_sel      (ex_wb_sel),
        .ex_is_mul      (ex_is_mul),
        .ex_is_div      (ex_is_div),
        .ex_is_fp_op    (ex_is_fp_op),
        .ex_fpu_op      (ex_fpu_op),
        .ex_pred_taken  (ex_pred_taken),
        .ex_pred_target (ex_pred_target)
    );

    // ========================================================================
    // EX
    // ========================================================================
    // MEM-stage signals (declared early for forwarding)
    wire        mem_valid;
    wire [31:0] mem_pc, mem_pc4, mem_result, mem_store_data;
    wire [4:0]  mem_rd;
    wire [2:0]  mem_funct3;
    wire        mem_reg_write, mem_mem_read, mem_mem_write;
    wire [1:0]  mem_wb_sel;
    wire        mem_is_fp;

    wire [1:0]  forward_a, forward_b;

    forwarding_unit u_fwd (
        .id_ex_rs1        (ex_rs1),
        .id_ex_rs2        (ex_rs2),
        .ex_mem_reg_write (mem_reg_write),
        .ex_mem_rd        (mem_rd),
        .mem_wb_reg_write (wb_reg_write),
        .mem_wb_rd        (wb_rd),
        .forward_a        (forward_a),
        .forward_b        (forward_b)
    );

    // Value an EX/MEM-resident instruction will write back (loads never
    // forward from EX/MEM: the load-use stall guarantees it is not needed).
    wire [31:0] mem_fwd_value = (mem_wb_sel == WB_PC4) ? mem_pc4 : mem_result;

    reg  [31:0] ex_op_a;      // forwarded rs1
    reg  [31:0] ex_op_b_reg;  // forwarded rs2 (also store data)

    always @(*) begin
        case (forward_a)
            FWD_MEM: ex_op_a = mem_fwd_value;
            FWD_WB:  ex_op_a = wb_data;
            default: ex_op_a = ex_rs1_data;
        endcase
        case (forward_b)
            FWD_MEM: ex_op_b_reg = mem_fwd_value;
            FWD_WB:  ex_op_b_reg = wb_data;
            default: ex_op_b_reg = ex_rs2_data;
        endcase
    end

    wire [31:0] ex_alu_b = ex_alu_src_b ? ex_imm : ex_op_b_reg;
    wire [31:0] ex_alu_result, ex_mul_result, ex_div_result, ex_fpu_result;

    alu u_alu (
        .alu_op (ex_alu_op),
        .a      (ex_op_a),
        .b      (ex_alu_b),
        .pc     (ex_pc),
        .result (ex_alu_result)
    );

    rv32m_mul u_mul (
        .funct3 (ex_funct3),
        .rs1    (ex_op_a),
        .rs2    (ex_op_b_reg),
        .result (ex_mul_result)
    );

    rv32m_div #(.USE_RADIX4(USE_RADIX4)) u_div (
        .clk        (clk),
        .reset      (reset),
        .start      (ex_is_div),
        .funct3     (ex_funct3),
        .rs1        (ex_op_a),
        .rs2        (ex_op_b_reg),
        .div_busy   (div_busy),
        .div_done   (div_done),
        .div_result (ex_div_result)
    );

    // FP32 unit: same forwarded operands as the integer ALU / M-unit
    rv32f_fpu #(.USE_RADIX4(USE_RADIX4)) u_fpu (
        .clk       (clk),
        .reset     (reset),
        .valid     (ex_is_fp_op),
        .fpu_op    (ex_fpu_op),
        .op_a      (ex_op_a),
        .op_b      (ex_op_b_reg),
        .result    (ex_fpu_result),
        .fdiv_busy (fdiv_busy),
        .fdiv_done (fdiv_done)
    );

    wire ex_is_fdiv = ex_is_fp_op && (ex_fpu_op == FPU_DIV);

    wire [31:0] ex_result = ex_is_fp_op ? ex_fpu_result :
                            ex_is_mul   ? ex_mul_result :
                            ex_is_div   ? ex_div_result :
                                          ex_alu_result;

    // Branch & jump resolution
    reg ex_branch_cond;
    always @(*) begin
        case (ex_funct3)
            BEQ:     ex_branch_cond = (ex_op_a == ex_op_b_reg);
            BNE:     ex_branch_cond = (ex_op_a != ex_op_b_reg);
            BLT:     ex_branch_cond = ($signed(ex_op_a) <  $signed(ex_op_b_reg));
            BGE:     ex_branch_cond = ($signed(ex_op_a) >= $signed(ex_op_b_reg));
            BLTU:    ex_branch_cond = (ex_op_a <  ex_op_b_reg);
            BGEU:    ex_branch_cond = (ex_op_a >= ex_op_b_reg);
            default: ex_branch_cond = 1'b0;
        endcase
    end

    wire [31:0] ex_jalr_sum = ex_op_a + ex_imm;

    assign ex_is_ctrl       = ex_branch || ex_jal || ex_jalr;
    assign ex_actual_taken  = (ex_branch && ex_branch_cond) || ex_jal || ex_jalr;
    assign ex_actual_target = ex_jalr ? {ex_jalr_sum[31:1], 1'b0} : (ex_pc + ex_imm);

    // Correct prediction: direction matches and, if taken, the target matches.
    // Any other outcome (including a non-control instruction that was
    // predicted taken) is a misprediction.
    assign ex_mispred     = (ex_actual_taken != ex_pred_taken) ||
                            (ex_actual_taken && (ex_actual_target != ex_pred_target));
    assign ex_redirect_pc = ex_actual_taken ? ex_actual_target : ex_pc4;

    hazard_unit u_hazard (
        .id_ex_mem_read (ex_mem_read),
        .id_ex_rd       (ex_rd),
        .if_id_rs1      (id_rs1),
        .if_id_rs2      (id_rs2),
        .id_ex_is_div   (ex_is_div),
        .div_busy       (div_busy),
        .id_ex_is_fdiv  (ex_is_fdiv),
        .fdiv_busy      (fdiv_busy),
        .ex_pc_redirect (ex_mispred),
        .pc_en          (pc_en),
        .if_id_en       (if_id_en),
        .if_id_flush    (if_id_flush),
        .id_ex_en       (id_ex_en),
        .id_ex_flush    (id_ex_flush),
        .ex_mem_en      (ex_mem_en),
        .ex_mem_flush   (ex_mem_flush),
        .mem_wb_en      (mem_wb_en),
        .mem_wb_flush   (mem_wb_flush),
        .div_stall      (hz_div_stall),
        .load_use_stall (hz_load_use_stall)
    );

    ex_mem_reg u_ex_mem (
        .clk            (clk),
        .reset          (reset),
        .en             (ex_mem_en),
        .flush          (ex_mem_flush),
        .ex_valid       (ex_valid),
        .ex_pc          (ex_pc),
        .ex_pc4         (ex_pc4),
        .ex_result      (ex_result),
        .ex_store_data  (ex_op_b_reg),
        .ex_rd          (ex_rd),
        .ex_funct3      (ex_funct3),
        .ex_reg_write   (ex_reg_write),
        .ex_mem_read    (ex_mem_read),
        .ex_mem_write   (ex_mem_write),
        .ex_wb_sel      (ex_wb_sel),
        .ex_is_fp       (ex_is_fp_op),
        .mem_valid      (mem_valid),
        .mem_pc         (mem_pc),
        .mem_pc4        (mem_pc4),
        .mem_result     (mem_result),
        .mem_store_data (mem_store_data),
        .mem_rd         (mem_rd),
        .mem_funct3     (mem_funct3),
        .mem_reg_write  (mem_reg_write),
        .mem_mem_read   (mem_mem_read),
        .mem_mem_write  (mem_mem_write),
        .mem_wb_sel     (mem_wb_sel),
        .mem_is_fp      (mem_is_fp)
    );

    // ========================================================================
    // MEM
    // ========================================================================
    assign dmem_addr = mem_result;
    assign dmem_we   = mem_mem_write;
    assign dmem_re   = mem_mem_read;

    store_align u_store_align (
        .mem_write (mem_mem_write),
        .funct3    (mem_funct3),
        .addr_lo   (mem_result[1:0]),
        .rs2_data  (mem_store_data),
        .wstrb     (dmem_wstrb),
        .wdata     (dmem_wdata)
    );

    mem_wb_reg u_mem_wb (
        .clk           (clk),
        .reset         (reset),
        .en            (mem_wb_en),
        .flush         (mem_wb_flush),
        .mem_valid     (mem_valid),
        .mem_pc        (mem_pc),
        .mem_pc4       (mem_pc4),
        .mem_result    (mem_result),
        .mem_funct3    (mem_funct3),
        .mem_rd        (mem_rd),
        .mem_reg_write (mem_reg_write),
        .mem_wb_sel    (mem_wb_sel),
        .mem_is_fp     (mem_is_fp),
        .wb_valid      (wb_valid),
        .wb_pc         (wb_pc),
        .wb_pc4        (wb_pc4),
        .wb_result     (wb_result),
        .wb_funct3     (wb_funct3),
        .wb_rd         (wb_rd),
        .wb_reg_write  (wb_reg_write),
        .wb_wb_sel     (wb_wb_sel),
        .wb_is_fp      (wb_is_fp)
    );

    // ========================================================================
    // WB
    // ========================================================================
    wire [31:0] wb_load_data;

    load_align u_load_align (
        .funct3    (wb_funct3),
        .addr_lo   (wb_result[1:0]),
        .rdata     (dmem_rdata),
        .load_data (wb_load_data)
    );

    always @(*) begin
        case (wb_wb_sel)
            WB_MEM:  wb_data = wb_load_data;
            WB_PC4:  wb_data = wb_pc4;
            default: wb_data = wb_result;
        endcase
    end

    assign retire_valid   = wb_valid;
    assign retire_pc      = wb_pc;

    assign perf_branch    = ex_branch;
    assign perf_mispred   = ex_mispred;
    assign perf_stall_div = hz_div_stall;
    assign perf_stall_lu  = hz_load_use_stall;
    assign perf_fp_op     = wb_valid && wb_is_fp;

endmodule
