// ============================================================================
// rv32im_defs.vh
// RV32IM instruction field, opcode and internal control encodings.
//
// The `define section is include-guarded (macros are global in Verilog).
// The localparam section is intentionally NOT guarded: localparams are
// module-scoped, so this file must be `included inside every module body
// that needs them.
// ============================================================================
`ifndef RV32IM_DEFS_VH
`define RV32IM_DEFS_VH

// OPCODE and field bit-slice definitions
`define OPCODE      6:0
`define FUNC3       14:12
`define FUNC7       31:25
`define SUBTYPE     30
`define RD          11:7
`define RS1         19:15
`define RS2         24:20

`endif // RV32IM_DEFS_VH

localparam [31:0] NOP     = 32'h0000_0013; // addi x0, x0, 0

// OPCODE, INST[6:0]
localparam [6:0]  LUI     = 7'b0110111,    // U-type
                  AUIPC   = 7'b0010111,    // U-type
                  JAL     = 7'b1101111,    // J-type
                  JALR    = 7'b1100111,    // I-type
                  BRANCH  = 7'b1100011,    // B-type
                  LOAD    = 7'b0000011,    // I-type
                  STORE   = 7'b0100011,    // S-type
                  ARITHI  = 7'b0010011,    // I-type
                  ARITHR  = 7'b0110011;    // R-type (Base + M-Extension)

// FUNC3 for BRANCH (INST[6:0] == 7'b1100011)
localparam [2:0]  BEQ     = 3'b000,
                  BNE     = 3'b001,
                  BLT     = 3'b100,
                  BGE     = 3'b101,
                  BLTU    = 3'b110,
                  BGEU    = 3'b111;

// FUNC3 for LOAD (INST[6:0] == 7'b0000011)
localparam [2:0]  LB      = 3'b000,
                  LH      = 3'b001,
                  LW      = 3'b010,
                  LBU     = 3'b100,
                  LHU     = 3'b101;

// FUNC3 for STORE (INST[6:0] == 7'b0100011)
localparam [2:0]  SB      = 3'b000,
                  SH      = 3'b001,
                  SW      = 3'b010;

// FUNC3 for ARITHR / ARITHI (INST[6:0] == 7'b0110011 or 7'b0010011, when FUNC7 != 7'b0000001)
localparam [2:0]  ADD     = 3'b000, // inst[30] == 0: ADD, inst[30] == 1 (R-type only): SUB
                  SLL     = 3'b001,
                  SLT     = 3'b010,
                  SLTU    = 3'b011,
                  XOR     = 3'b100,
                  SR      = 3'b101, // inst[30] == 0: SRL/SRLI, inst[30] == 1: SRA/SRAI
                  OR      = 3'b110,
                  AND     = 3'b111;

// FUNC7 definitions for R-type disambiguation
localparam [6:0]  F7_BASE    = 7'b0000000,
                  F7_SUB_SRA = 7'b0100000,
                  F7_MULDIV  = 7'b0000001;

// FUNC3 for RV32M Extension (INST[6:0] == ARITHR && INST[`FUNC7] == F7_MULDIV)
localparam [2:0]  MUL     = 3'b000, // Lower 32-bit signed/unsigned product
                  MULH    = 3'b001, // Upper 32-bit signed x signed
                  MULHSU  = 3'b010, // Upper 32-bit signed x unsigned
                  MULHU   = 3'b011, // Upper 32-bit unsigned x unsigned
                  DIV     = 3'b100, // Signed division
                  DIVU    = 3'b101, // Unsigned division
                  REM     = 3'b110, // Signed remainder
                  REMU    = 3'b111; // Unsigned remainder

// ----------------------------------------------------------------------------
// Internal micro-architectural encodings
// ----------------------------------------------------------------------------

// ALU operation select (control_unit -> alu)
localparam [3:0]  ALU_ADD   = 4'd0,
                  ALU_SUB   = 4'd1,
                  ALU_SLL   = 4'd2,
                  ALU_SLT   = 4'd3,
                  ALU_SLTU  = 4'd4,
                  ALU_XOR   = 4'd5,
                  ALU_SRL   = 4'd6,
                  ALU_SRA   = 4'd7,
                  ALU_OR    = 4'd8,
                  ALU_AND   = 4'd9,
                  ALU_LUI   = 4'd10,  // result = imm (U-type, already << 12)
                  ALU_AUIPC = 4'd11;  // result = pc + imm

// Immediate format select (control_unit -> imm_gen)
localparam [2:0]  IMM_I     = 3'd0,
                  IMM_S     = 3'd1,
                  IMM_B     = 3'd2,
                  IMM_U     = 3'd3,
                  IMM_J     = 3'd4;

// Write-back source select
localparam [1:0]  WB_ALU    = 2'd0,   // ALU / M-unit result
                  WB_MEM    = 2'd1,   // aligned load data
                  WB_PC4    = 2'd2;   // PC + 4 (JAL / JALR link)

// Forwarding mux select (forwarding_unit -> EX operand muxes)
localparam [1:0]  FWD_NONE  = 2'b00,  // ID/EX register value
                  FWD_MEM   = 2'b10,  // EX/MEM forwarded value
                  FWD_WB    = 2'b01;  // MEM/WB forwarded value

// ----------------------------------------------------------------------------
// IEEE-754 single-precision (Zfinx: FP32 values live in the x0-x31 integer
// register file)
// ----------------------------------------------------------------------------

// Floating-Point Opcode (RISC-V OP-FP using unified x0-x31 register file)
localparam [6:0]  OP_FP     = 7'b1010011;

// FUNC7 encodings for Single-Precision (FP32) Operations (when OPCODE == OP_FP)
localparam [6:0]  F7_FADD_S = 7'b0000000, // rd = fadd.s(rs1, rs2)
                  F7_FSUB_S = 7'b0000100, // rd = fsub.s(rs1, rs2)
                  F7_FMUL_S = 7'b0001000, // rd = fmul.s(rs1, rs2)
                  F7_FDIV_S = 7'b0001100; // rd = fdiv.s(rs1, rs2)

// Internal FPU Operation Select Encoding
localparam [1:0]  FPU_ADD   = 2'b00,
                  FPU_SUB   = 2'b01,
                  FPU_MUL   = 2'b10,
                  FPU_DIV   = 2'b11;

// IEEE-754 Special Constants
localparam [31:0] FP32_POS_ZERO = 32'h0000_0000,
                  FP32_NEG_ZERO = 32'h8000_0000,
                  FP32_POS_INF  = 32'h7F80_0000,
                  FP32_NEG_INF  = 32'hFF80_0000,
                  FP32_QNAN     = 32'h7FC0_0000; // Canonical Quiet NaN
