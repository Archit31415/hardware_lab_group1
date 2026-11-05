// ============================================================================
// rv_asm.vh
// Testbench-only RV32IM (+ Zfinx OP-FP) "assembler": instruction encoders
// and program-builder tasks. `include inside a testbench module AFTER declaring:
//   localparam IMEM_WORDS, MAX_SIG
//   reg [31:0] imem [0:IMEM_WORDS-1]   (program image being built)
// Signature checks (chk) store a register to offset sig_idx*4 from x11.
// ============================================================================
    // ------------------------------------------------------------------------
    // Instruction encoders
    // ------------------------------------------------------------------------
    function [31:0] enc_i;
        input [6:0] op; input [2:0] f3; input [4:0] rd, rs1; input [11:0] imm;
        enc_i = {imm, rs1, f3, rd, op};
    endfunction
    
    function [31:0] enc_r;
        input [6:0] f7; input [2:0] f3; input [4:0] rd, rs1, rs2;
        enc_r = {f7, rs2, rs1, f3, rd, ARITHR};
    endfunction

    function [31:0] enc_s;
        input [2:0] f3; input [4:0] rs2, rs1; input [11:0] imm;
        enc_s = {imm[11:5], rs2, rs1, f3, imm[4:0], STORE};
    endfunction

    function [31:0] enc_u;
        input [6:0] op; input [4:0] rd; input [19:0] imm20;
        enc_u = {imm20, rd, op};
    endfunction
    
    function [31:0] enc_b;
        input [2:0] f3; input [4:0] rs1, rs2; input [12:0] imm;
        enc_b = {imm[12], imm[10:5], rs2, rs1, f3, imm[4:1], imm[11], BRANCH};
    endfunction

    function [31:0] enc_j;
        input [4:0] rd; input [20:0] imm;
        enc_j = {imm[20], imm[10:1], imm[11], imm[19:12], rd, JAL};
    endfunction

    // OP-FP (Zfinx: rd / rs1 / rs2 are integer registers), rm = RNE
    function [31:0] enc_fp;
        input [6:0] f7; input [4:0] rd, rs1, rs2;
        enc_fp = {f7, rs2, rs1, 3'b000, rd, OP_FP };
    endfunction

    // ------------------------------------------------------------------------
    // Program builder state
    // ------------------------------------------------------------------------
    integer    pc_idx;                       // next instruction word index
    integer    sig_idx;                      // next signature slot
    reg [31:0] sig_exp   [0:MAX_SIG-1];
    reg [255:0] sig_name [0:MAX_SIG-1];
    reg        poison    [0:IMEM_WORDS-1];   // wrong-path PCs
    integer    gap_exp   [0:IMEM_WORDS-1];   // expected cycles to next retire

    task emit;
        input [31:0] ins;
        begin
            imem[pc_idx] = ins;
            pc_idx       = pc_idx + 1;
        end
    endtask

    // Wrong-path marker instruction: addi x31, x31, 1 (must never retire)
    task emit_poison;
        begin
            poison[pc_idx] = 1'b1;
            emit(enc_i(ARITHI, ADD, 5'd31, 5'd31, 12'd1));
        end
    endtask

    function [31:0] cur_pc;
        input dummy;
        cur_pc = pc_idx * 4;
    endfunction
    
    // Expect the instruction emitted last to be followed by a retirement
    // exactly 'g' cycles later.
    task expect_gap;
        input integer g;
        begin
            gap_exp[pc_idx-1] = g;
        end
    endtask
    

    // R-type / I-type helpers
    task op_r;  input [6:0] f7; input [2:0] f3; input [4:0] rd, rs1, rs2;
        emit(enc_r(f7, f3, rd, rs1, rs2)); endtask
    task op_i;  input [2:0] f3; input [4:0] rd, rs1; input [11:0] imm;
        emit(enc_i(ARITHI, f3, rd, rs1, imm)); endtask
    task op_ld; input [2:0] f3; input [4:0] rd, rs1; input [11:0] imm;
        emit(enc_i(LOAD, f3, rd, rs1, imm)); endtask
    task op_st; input [2:0] f3; input [4:0] rs2, rs1; input [11:0] imm;
        emit(enc_s(f3, rs2, rs1, imm)); endtask
    task op_br; input [2:0] f3; input [4:0] rs1, rs2; input [12:0] imm;
        emit(enc_b(f3, rs1, rs2, imm)); endtask
    task op_md; input [2:0] f3; input [4:0] rd, rs1, rs2;
        emit(enc_r(F7_MULDIV, f3, rd, rs1, rs2)); endtask
    task op_fp; input [6:0] f7; input [4:0] rd, rs1, rs2;
        emit(enc_fp(f7, rd, rs1, rs2)); endtask

    // li rd, val  (always lui + addi)
    task li;
        input [4:0]  rd;
        input [31:0] val;
        reg   [31:0] hi;
        begin
            hi = val + 32'h0000_0800;
            emit(enc_u(LUI, rd, hi[31:12]));
            emit(enc_i(ARITHI, ADD, rd, rd, val[11:0]));
        end
    endtask

    // Store register 'r' into the next signature slot and record expectation
    task chk;
        input [4:0]   r;
        input [31:0]  exp;
        input [255:0] name;
        begin
            sig_exp[sig_idx]  = exp;
            sig_name[sig_idx] = name;
            emit(enc_s(SW, r, 5'd11, sig_idx * 4));
            sig_idx = sig_idx + 1;
        end
    endtask

