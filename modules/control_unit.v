// ============================================================================
// control_unit.v
// Main RV32IM + Zfinx FP32 decoder. Decodes OPCODE, FUNC3, FUNC7 and SUBTYPE
// (inst[30]). OP-FP (FADD.S / FSUB.S / FMUL.S / FDIV.S) reads rs1 / rs2 and
// writes rd of the unified integer register file; the rm field is ignored
// (the FPU always rounds to nearest-even).
// Unsupported / SYSTEM / FENCE / other OP-FP encodings decode to a NOP (no
// architectural side effects).
// ============================================================================
`timescale 1ns / 1ps

module control_unit (
    input  wire [31:0] inst,
    output reg         reg_write,   // write rd in WB
    output reg         mem_read,    // LOAD
    output reg         mem_write,   // STORE
    output reg         branch,      // conditional branch
    output reg         jal,
    output reg         jalr,
    output reg         alu_src_b,   // 0: rs2, 1: immediate
    output reg  [3:0]  alu_op,
    output reg  [2:0]  imm_sel,
    output reg  [1:0]  wb_sel,
    output reg         is_mul,      // MUL / MULH / MULHSU / MULHU
    output reg         is_div,      // DIV / DIVU / REM / REMU
    output reg         is_fp_op,    // FADD.S / FSUB.S / FMUL.S / FDIV.S
    output reg  [1:0]  fpu_op
);

    `include "rv32im_defs.vh"

    wire [6:0] opcode  = inst[`OPCODE];
    wire [2:0] funct3  = inst[`FUNC3];
    wire [6:0] funct7  = inst[`FUNC7];
    wire       subtype = inst[`SUBTYPE];

    always @(*) begin
        reg_write = 1'b0;
        mem_read  = 1'b0;
        mem_write = 1'b0;
        branch    = 1'b0;
        jal       = 1'b0;
        jalr      = 1'b0;
        alu_src_b = 1'b0;
        alu_op    = ALU_ADD;
        imm_sel   = IMM_I;
        wb_sel    = WB_ALU;
        is_mul    = 1'b0;
        is_div    = 1'b0;
        is_fp_op  = 1'b0;
        fpu_op    = FPU_ADD;

        case (opcode)
            LUI: begin
                reg_write = 1'b1;
                alu_src_b = 1'b1;
                alu_op    = ALU_LUI;
                imm_sel   = IMM_U;
            end

            AUIPC: begin
                reg_write = 1'b1;
                alu_src_b = 1'b1;
                alu_op    = ALU_AUIPC;
                imm_sel   = IMM_U;
            end

            JAL: begin
                reg_write = 1'b1;
                jal       = 1'b1;
                imm_sel   = IMM_J;
                wb_sel    = WB_PC4;
            end

            JALR: begin
                if (funct3 == 3'b000) begin
                    reg_write = 1'b1;
                    jalr      = 1'b1;
                    alu_src_b = 1'b1;
                    imm_sel   = IMM_I;
                    wb_sel    = WB_PC4;
                end
            end

            BRANCH: begin
                if (funct3 != 3'b010 && funct3 != 3'b011) begin
                    branch  = 1'b1;
                    imm_sel = IMM_B;
                end
            end

            LOAD: begin
                if (funct3 == LB || funct3 == LH || funct3 == LW ||
                    funct3 == LBU || funct3 == LHU) begin
                    reg_write = 1'b1;
                    mem_read  = 1'b1;
                    alu_src_b = 1'b1;
                    alu_op    = ALU_ADD;
                    imm_sel   = IMM_I;
                    wb_sel    = WB_MEM;
                end
            end

            STORE: begin
                if (funct3 == SB || funct3 == SH || funct3 == SW) begin
                    mem_write = 1'b1;
                    alu_src_b = 1'b1;
                    alu_op    = ALU_ADD;
                    imm_sel   = IMM_S;
                end
            end

            ARITHI: begin
                reg_write = 1'b1;
                alu_src_b = 1'b1;
                imm_sel   = IMM_I;
                case (funct3)
                    ADD:     alu_op = ALU_ADD;  // ADDI: inst[30] is immediate, never SUB
                    SLL:     alu_op = ALU_SLL;
                    SLT:     alu_op = ALU_SLT;
                    SLTU:    alu_op = ALU_SLTU;
                    XOR:     alu_op = ALU_XOR;
                    SR:      alu_op = subtype ? ALU_SRA : ALU_SRL;
                    OR:      alu_op = ALU_OR;
                    default: alu_op = ALU_AND;
                endcase
            end

            ARITHR: begin
                reg_write = 1'b1;
                if (funct7 == F7_MULDIV) begin
                    is_mul = ~funct3[2];
                    is_div =  funct3[2];
                end else begin
                    case (funct3)
                        ADD:     alu_op = subtype ? ALU_SUB : ALU_ADD;
                        SLL:     alu_op = ALU_SLL;
                        SLT:     alu_op = ALU_SLT;
                        SLTU:    alu_op = ALU_SLTU;
                        XOR:     alu_op = ALU_XOR;
                        SR:      alu_op = subtype ? ALU_SRA : ALU_SRL;
                        OR:      alu_op = ALU_OR;
                        default: alu_op = ALU_AND;
                    endcase
                end
            end

            OP_FP: begin
                case (funct7)
                    F7_FADD_S: begin is_fp_op = 1'b1; fpu_op = FPU_ADD; end
                    F7_FSUB_S: begin is_fp_op = 1'b1; fpu_op = FPU_SUB; end
                    F7_FMUL_S: begin is_fp_op = 1'b1; fpu_op = FPU_MUL; end
                    F7_FDIV_S: begin is_fp_op = 1'b1; fpu_op = FPU_DIV; end
                    default:   ;                       // unsupported: NOP
                endcase
                reg_write = is_fp_op;
                alu_src_b = 1'b0;                      // operand B = rs2
            end

            default: ; // NOP
        endcase
    end

endmodule
