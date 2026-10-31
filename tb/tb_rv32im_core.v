// ============================================================================
// tb_rv32im_core.v
// Self-checking testbench for the 5-stage RV32IM pipeline.
//
// The instruction memory is initialised with RV32IM machine code produced by
// the encoder functions below (no external assembler required). Every check
// stores a result register into a signature region in data memory and
// records the expected value; the testbench compares the whole signature
// after the program signals completion through an MMIO "tohost" store.
//
// Additional cycle-level checks performed on the WB retirement stream:
//   - No instruction located on a wrong path (after a taken branch / jump)
//     may ever retire (poison PCs).
//   - Taken branch / JAL / JALR (first execution, i.e. mispredicted):
//     next retirement exactly 3 cycles later (2-cycle flush penalty).
//     Not-taken branch: 1 cycle later. RAS-predicted return (TB_BPRED): 1.
//     Load-use: dependent instruction retires 2 cycles later (1 bubble).
//     DIV latency: 35 (radix-2) / 19 (TB_RADIX4) cycles, 1 cycle for
//     div-by-zero / signed overflow.
//
// Configurations: -DTB_RADIX4 selects the radix-4 divider, -DTB_BPRED enables
// the branch predictor. The memories are synchronous-read (BRAM model).
//
// Memory map:
//   0x0000_0000 .. 0x0000_0FFF : instruction memory (1K words)
//   0x0000_0000 .. 0x0000_3FFF : data memory (4K words, separate port)
//   0x0000_1000                : scratch data area   (x10)
//   0x0000_2000                : signature area      (x11)
//   0xFFFF_FFF0                : tohost MMIO (write 1 => end of test)
// ============================================================================
`timescale 1ns / 1ps

module tb_rv32im_core;

    `include "rv32im_defs.vh"

    localparam IMEM_WORDS  = 1024;
    localparam DMEM_WORDS  = 4096;
    localparam MAX_CYCLES  = 20000;
    localparam [31:0] TOHOST   = 32'hFFFF_FFF0;
    localparam [31:0] DATA_BASE = 32'h0000_1000;
    localparam [31:0] SIG_BASE  = 32'h0000_2000;
    localparam MAX_SIG     = 512;

    // Configuration (iverilog -DTB_RADIX4 / -DTB_BPRED)
`ifdef TB_RADIX4
    localparam USE_RADIX4  = 1;
`else
    localparam USE_RADIX4  = 0;
`endif
`ifdef TB_BPRED
    localparam USE_BPRED   = 1;
`else
    localparam USE_BPRED   = 0;
`endif
    localparam DIV_LAT     = USE_RADIX4 ? 19 : 35;   // cycles a normal DIV spends in EX
    localparam RET_GAP     = USE_BPRED  ? 1  : 3;    // RAS-predicted return: no penalty

    // ------------------------------------------------------------------------
    // Clock / reset / DUT
    // ------------------------------------------------------------------------
    reg clk   = 1'b0;
    reg reset = 1'b1;
    always #5 clk = ~clk;   // 100 MHz

    wire [31:0] imem_addr, imem_rdata;
    wire [31:0] dmem_addr, dmem_wdata, dmem_rdata;
    wire [3:0]  dmem_wstrb;
    wire        dmem_we, dmem_re;
    wire        retire_valid;
    wire [31:0] retire_pc;

    rv32im_core #(
        .RESET_PC   (32'h0000_0000),
        .USE_RADIX4 (USE_RADIX4),
        .USE_BPRED  (USE_BPRED)
    ) dut (
        .clk          (clk),
        .reset        (reset),
        .imem_addr    (imem_addr),
        .imem_rdata   (imem_rdata),
        .dmem_addr    (dmem_addr),
        .dmem_wdata   (dmem_wdata),
        .dmem_wstrb   (dmem_wstrb),
        .dmem_we      (dmem_we),
        .dmem_re      (dmem_re),
        .dmem_rdata   (dmem_rdata),
        .retire_valid (retire_valid),
        .retire_pc    (retire_pc)
    );

    // ------------------------------------------------------------------------
    // Memories
    // ------------------------------------------------------------------------
    reg [31:0] imem [0:IMEM_WORDS-1];
    reg [31:0] dmem [0:DMEM_WORDS-1];

    // Synchronous-read memory models (block RAM behaviour)
    reg [31:0] imem_q, dmem_q;
    always @(posedge clk) begin
        imem_q <= imem[imem_addr[11:2]];
        dmem_q <= dmem[dmem_addr[13:2]];
    end
    assign imem_rdata = imem_q;
    assign dmem_rdata = dmem_q;

    reg tohost_done = 1'b0;

    always @(posedge clk) begin
        if (!reset && dmem_we) begin
            if (dmem_addr == TOHOST) begin
                tohost_done <= (dmem_wdata == 32'd1);
            end else begin
                if (dmem_wstrb[0]) dmem[dmem_addr[13:2]][7:0]   <= dmem_wdata[7:0];
                if (dmem_wstrb[1]) dmem[dmem_addr[13:2]][15:8]  <= dmem_wdata[15:8];
                if (dmem_wstrb[2]) dmem[dmem_addr[13:2]][23:16] <= dmem_wdata[23:16];
                if (dmem_wstrb[3]) dmem[dmem_addr[13:2]][31:24] <= dmem_wdata[31:24];
            end
        end
    end

    `include "rv_asm.vh"

    // ------------------------------------------------------------------------
    // Test program
    // ------------------------------------------------------------------------
    reg [31:0] p_a, p_b, p_c;   // scratch PCs for jump tests

    task build_program;
        integer k;
        begin
            pc_idx  = 0;
            sig_idx = 0;
            for (k = 0; k < IMEM_WORDS; k = k + 1) begin
                imem[k]    = NOP;
                poison[k]  = 1'b0;
                gap_exp[k] = 0;
            end
            for (k = 0; k < MAX_SIG; k = k + 1) begin
                sig_exp[k]  = 32'd0;
                sig_name[k] = "";
            end

            // ---------------- Setup ----------------------------------------
            emit(enc_u(LUI, 5'd10, 20'h00001));          // x10 = 0x1000 (data)
            emit(enc_u(LUI, 5'd11, 20'h00002));          // x11 = 0x2000 (signature)
            op_i(ADD, 5'd31, 5'd0, 12'd0);               // x31 = 0 (poison counter)

            // ---------------- 1. Back-to-back RAW chain --------------------
            op_i(ADD, 5'd9, 5'd0, 12'd24);               // x9 = 24
            op_i(ADD, 5'd8, 5'd0, 12'd4);                // x8 = 4
            op_i(ADD, 5'd1, 5'd0, 12'd100);              // x1 = 100
            op_i(ADD, 5'd2, 5'd1, -12'sd30);             // x2 = 70        (EX/MEM fwd)
            op_r(F7_BASE,    ADD, 5'd3,  5'd1,  5'd2);   // x3 = 170       (MEM/WB + EX/MEM)
            op_r(F7_SUB_SRA, ADD, 5'd4,  5'd3,  5'd1);   // x4 = 70  SUB
            op_r(F7_BASE,    XOR, 5'd5,  5'd4,  5'd3);   // x5 = 0xEC
            op_r(F7_BASE,    SLL, 5'd6,  5'd5,  5'd9);   // x6 = 0xEC000000
            op_r(F7_SUB_SRA, SR,  5'd7,  5'd6,  5'd8);   // x7 = 0xFEC00000 SRA
            op_r(F7_BASE,    SR,  5'd12, 5'd7,  5'd8);   // x12= 0x0FEC0000 SRL
            op_r(F7_BASE,    OR,  5'd13, 5'd12, 5'd7);   // x13= 0xFFEC0000
            op_r(F7_BASE,    AND, 5'd14, 5'd13, 5'd6);   // x14= 0xEC000000
            chk(5'd2,  32'd70,         "raw addi");
            chk(5'd3,  32'd170,        "raw add");
            chk(5'd4,  32'd70,         "raw sub");
            chk(5'd5,  32'h0000_00EC,  "raw xor");
            chk(5'd6,  32'hEC00_0000,  "raw sll");
            chk(5'd7,  32'hFEC0_0000,  "raw sra");
            chk(5'd12, 32'h0FEC_0000,  "raw srl");
            chk(5'd13, 32'hFFEC_0000,  "raw or");
            chk(5'd14, 32'hEC00_0000,  "raw and");

            // Shift amount uses only rs2[4:0]: 70 -> 6
            op_r(F7_BASE, SLL, 5'd15, 5'd5, 5'd2);       // 0xEC << 6 = 0x3B00
            chk(5'd15, 32'h0000_3B00,  "sll shamt mask");

            // ADDI with inst[30]==1 must NOT subtract
            op_i(ADD, 5'd15, 5'd0, 12'h400);             // x15 = 1024
            op_i(ADD, 5'd16, 5'd1, 12'hC00);             // x16 = 100 - 1024
            chk(5'd15, 32'd1024,       "addi imm[10]=1");
            chk(5'd16, 32'hFFFF_FC64,  "addi -1024");

            // Immediate shifts / compares / logic
            op_i(SR,   5'd17, 5'd6, {7'b0100000, 5'd8}); // srai
            op_i(SR,   5'd18, 5'd6, {7'b0000000, 5'd8}); // srli
            op_i(SLL,  5'd19, 5'd5, {7'b0000000, 5'd4}); // slli
            chk(5'd17, 32'hFFEC_0000,  "srai");
            chk(5'd18, 32'h00EC_0000,  "srli");
            chk(5'd19, 32'h0000_0EC0,  "slli");
            op_r(F7_BASE, SLT,  5'd21, 5'd7, 5'd1);      // neg < 100 -> 1
            op_r(F7_BASE, SLTU, 5'd22, 5'd7, 5'd1);      // big  <u 100 -> 0
            op_i(SLT,  5'd23, 5'd7, 12'hFFF);            // 0xFEC00000 < -1 -> 1
            op_i(SLTU, 5'd24, 5'd1, 12'hFFF);            // 100 <u 0xFFFFFFFF -> 1
            op_i(XOR,  5'd25, 5'd1, 12'hFFF);            // ~100
            op_i(OR,   5'd26, 5'd1, 12'h0F0);
            op_i(AND,  5'd27, 5'd1, 12'h0F0);
            chk(5'd21, 32'd1,          "slt");
            chk(5'd22, 32'd0,          "sltu");
            chk(5'd23, 32'd1,          "slti");
            chk(5'd24, 32'd1,          "sltiu");
            chk(5'd25, 32'hFFFF_FF9B,  "xori");
            chk(5'd26, 32'h0000_00F4,  "ori");
            chk(5'd27, 32'h0000_0060,  "andi");

            // LUI / AUIPC
            emit(enc_u(LUI, 5'd28, 20'hABCDE));
            chk(5'd28, 32'hABCD_E000,  "lui");
            p_a = cur_pc(0);
            emit(enc_u(AUIPC, 5'd29, 20'h00001));
            chk(5'd29, p_a + 32'h1000, "auipc");

            // x0 is never forwarded
            op_i(ADD, 5'd0, 5'd0, 12'd5);                // addi x0, x0, 5
            op_r(F7_BASE, ADD, 5'd30, 5'd0, 5'd0);
            chk(5'd30, 32'd0,          "x0 no fwd");

            // EX/MEM has priority over MEM/WB for the same rd
            op_i(ADD, 5'd1, 5'd0, 12'd1);
            op_i(ADD, 5'd1, 5'd0, 12'd2);
            op_r(F7_BASE, ADD, 5'd30, 5'd1, 5'd0);
            chk(5'd30, 32'd2,          "fwd priority");

            // ---------------- 2. Loads / stores / load-use -----------------
            li(5'd1, 32'hA1B2_C3D4);
            op_st(SW, 5'd1, 5'd10, 12'd0);               // [0x1000] = A1B2C3D4
            op_ld(LW, 5'd2, 5'd10, 12'd0);
            expect_gap(2);                               // load-use bubble
            op_r(F7_BASE, ADD, 5'd3, 5'd2, 5'd2);        // load-use
            chk(5'd2,  32'hA1B2_C3D4,  "lw");
            chk(5'd3,  32'h4365_87A8,  "lw->add load-use");

            op_ld(LB,  5'd4,  5'd10, 12'd0);
            op_ld(LB,  5'd5,  5'd10, 12'd1);
            op_ld(LBU, 5'd6,  5'd10, 12'd2);
            op_ld(LBU, 5'd7,  5'd10, 12'd3);
            op_ld(LH,  5'd8,  5'd10, 12'd0);
            op_ld(LH,  5'd9,  5'd10, 12'd2);
            op_ld(LHU, 5'd12, 5'd10, 12'd2);
            op_ld(LHU, 5'd13, 5'd10, 12'd0);
            chk(5'd4,  32'hFFFF_FFD4,  "lb +0");
            chk(5'd5,  32'hFFFF_FFC3,  "lb +1");
            chk(5'd6,  32'h0000_00B2,  "lbu +2");
            chk(5'd7,  32'h0000_00A1,  "lbu +3");
            chk(5'd8,  32'hFFFF_C3D4,  "lh +0");
            chk(5'd9,  32'hFFFF_A1B2,  "lh +2");
            chk(5'd12, 32'h0000_A1B2,  "lhu +2");
            chk(5'd13, 32'h0000_C3D4,  "lhu +0");

            op_ld(LB, 5'd14, 5'd10, 12'd3);
            expect_gap(2);
            op_i(ADD, 5'd14, 5'd14, 12'd1);              // load-use on LB
            chk(5'd14, 32'hFFFF_FFA2,  "lb->addi load-use");

            li(5'd15, 32'h1234_5678);
            op_st(SW, 5'd0,  5'd10, 12'd4);
            op_st(SB, 5'd15, 5'd10, 12'd5);
            op_st(SB, 5'd15, 5'd10, 12'd7);
            op_st(SW, 5'd0,  5'd10, 12'd8);
            op_st(SH, 5'd15, 5'd10, 12'd10);
            op_st(SH, 5'd15, 5'd10, 12'd8);
            op_ld(LW,  5'd16, 5'd10, 12'd4);
            op_ld(LW,  5'd17, 5'd10, 12'd8);
            op_ld(LB,  5'd18, 5'd10, 12'd5);
            op_ld(LH,  5'd19, 5'd10, 12'd10);
            chk(5'd16, 32'h7800_7800,  "sb +1/+3");
            chk(5'd17, 32'h5678_5678,  "sh +0/+2");
            chk(5'd18, 32'h0000_0078,  "lb positive");
            chk(5'd19, 32'h0000_5678,  "lh positive");

            // Store data forwarded from EX/MEM
            op_i(ADD, 5'd20, 5'd0, 12'h05A);
            op_st(SW, 5'd20, 5'd10, 12'd12);
            op_ld(LW, 5'd21, 5'd10, 12'd12);
            chk(5'd21, 32'h0000_005A,  "store-data fwd");

            // Load -> store data (load-use on rs2)
            op_ld(LW, 5'd22, 5'd10, 12'd0);
            expect_gap(2);
            op_st(SW, 5'd22, 5'd10, 12'd16);
            op_ld(LW, 5'd23, 5'd10, 12'd16);
            chk(5'd23, 32'hA1B2_C3D4,  "lw->sw data");

            // Load -> load address (load-use on rs1)
            op_st(SW, 5'd10, 5'd10, 12'd20);
            op_ld(LW, 5'd24, 5'd10, 12'd20);
            expect_gap(2);
            op_ld(LW, 5'd25, 5'd24, 12'd0);
            chk(5'd25, 32'hA1B2_C3D4,  "lw->lw address");

            // Load result forwarded from MEM/WB (no stall)
            op_ld(LW, 5'd26, 5'd10, 12'd0);
            op_i(ADD, 5'd27, 5'd0, 12'd1);
            op_r(F7_BASE, ADD, 5'd28, 5'd26, 5'd27);
            chk(5'd28, 32'hA1B2_C3D5,  "lw MEM/WB fwd");

            // ---------------- 3. Multiplication ----------------------------
            li(5'd1, 32'hFFFF_FFF9);                     // -7
            li(5'd2, 32'd3);
            li(5'd3, 32'h8000_0000);
            li(5'd4, 32'hFFFF_FFFF);
            li(5'd5, 32'h1234_5678);
            li(5'd6, 32'h9ABC_DEF0);
            op_md(MUL,    5'd7,  5'd1, 5'd2);
            op_md(MULH,   5'd8,  5'd1, 5'd2);
            op_md(MULHSU, 5'd9,  5'd1, 5'd2);
            op_md(MULHU,  5'd12, 5'd1, 5'd2);
            op_md(MULH,   5'd13, 5'd3, 5'd3);
            op_md(MULHU,  5'd14, 5'd4, 5'd4);
            op_md(MULHSU, 5'd15, 5'd4, 5'd4);
            op_md(MULHSU, 5'd16, 5'd3, 5'd4);
            op_md(MUL,    5'd17, 5'd5, 5'd6);
            op_md(MULHU,  5'd18, 5'd5, 5'd6);
            op_md(MULH,   5'd19, 5'd5, 5'd6);
            op_md(MULHSU, 5'd20, 5'd5, 5'd6);
            op_md(MULH,   5'd21, 5'd1, 5'd4);
            op_md(MUL,    5'd22, 5'd1, 5'd4);
            op_md(MUL,    5'd23, 5'd22, 5'd22);          // fwd from MUL result
            chk(5'd7,  32'hFFFF_FFEB,  "mul -7*3");
            chk(5'd8,  32'hFFFF_FFFF,  "mulh -7*3");
            chk(5'd9,  32'hFFFF_FFFF,  "mulhsu -7*3");
            chk(5'd12, 32'h0000_0002,  "mulhu 0xFFFFFFF9*3");
            chk(5'd13, 32'h4000_0000,  "mulh min*min");
            chk(5'd14, 32'hFFFF_FFFE,  "mulhu max*max");
            chk(5'd15, 32'hFFFF_FFFF,  "mulhsu -1*max");
            chk(5'd16, 32'h8000_0000,  "mulhsu min*max");
            chk(5'd17, 32'h242D_2080,  "mul big");
            chk(5'd18, 32'h0B00_EA4E,  "mulhu big");
            chk(5'd19, 32'hF8CC_93D6,  "mulh big");
            chk(5'd20, 32'h0B00_EA4E,  "mulhsu big");
            chk(5'd21, 32'h0000_0000,  "mulh -7*-1");
            chk(5'd22, 32'h0000_0007,  "mul -7*-1");
            chk(5'd23, 32'h0000_0031,  "mul fwd");

            // ---------------- 4. Division ----------------------------------
            li(5'd1, 32'd100);
            li(5'd2, 32'd7);
            li(5'd3, 32'hFFFF_FF9C);                     // -100
            li(5'd4, 32'hFFFF_FFF9);                     // -7
            li(5'd5, 32'h8000_0000);
            li(5'd6, 32'hFFFF_FFFF);
            op_md(DIV,  5'd7,  5'd1, 5'd2);  expect_gap(DIV_LAT); // div->div: full divider latency
            op_md(REM,  5'd8,  5'd1, 5'd2);
            op_md(DIV,  5'd9,  5'd3, 5'd2);
            op_md(REM,  5'd12, 5'd3, 5'd2);
            op_md(DIV,  5'd13, 5'd1, 5'd4);
            op_md(REM,  5'd14, 5'd1, 5'd4);
            op_md(DIV,  5'd15, 5'd3, 5'd4);
            op_md(REM,  5'd16, 5'd3, 5'd4);
            op_md(DIVU, 5'd17, 5'd3, 5'd2);
            op_md(REMU, 5'd18, 5'd3, 5'd2);
            op_md(DIVU, 5'd19, 5'd6, 5'd6);
            op_md(REMU, 5'd20, 5'd6, 5'd1);  expect_gap(1);  // div->non-div: no extra bubble
            chk(5'd7,  32'd14,         "div 100/7");
            chk(5'd8,  32'd2,          "rem 100%7");
            chk(5'd9,  32'hFFFF_FFF2,  "div -100/7");
            chk(5'd12, 32'hFFFF_FFFE,  "rem -100%7");
            chk(5'd13, 32'hFFFF_FFF2,  "div 100/-7");
            chk(5'd14, 32'd2,          "rem 100%-7");
            chk(5'd15, 32'd14,         "div -100/-7");
            chk(5'd16, 32'hFFFF_FFFE,  "rem -100%-7");
            chk(5'd17, 32'h2492_4916,  "divu");
            chk(5'd18, 32'd2,          "remu");
            chk(5'd19, 32'd1,          "divu max/max");
            chk(5'd20, 32'd95,         "remu max%100");

            // Division by zero
            op_md(DIV,  5'd21, 5'd1, 5'd0);  expect_gap(1);  // div-by-zero: resolved in 1 cycle, no stall
            op_md(DIVU, 5'd22, 5'd1, 5'd0);
            op_md(REM,  5'd23, 5'd3, 5'd0);
            op_md(REMU, 5'd24, 5'd1, 5'd0);  expect_gap(1);
            chk(5'd21, 32'hFFFF_FFFF,  "div /0");
            chk(5'd22, 32'hFFFF_FFFF,  "divu /0");
            chk(5'd23, 32'hFFFF_FF9C,  "rem %0");
            chk(5'd24, 32'd100,        "remu %0");

            // Signed overflow
            op_md(DIV,  5'd25, 5'd5, 5'd6);  expect_gap(1);  // overflow: resolved in 1 cycle, no stall
            op_md(REM,  5'd26, 5'd5, 5'd6);
            op_md(DIVU, 5'd27, 5'd5, 5'd6);
            op_md(REMU, 5'd28, 5'd5, 5'd6);
            chk(5'd25, 32'h8000_0000,  "div overflow");
            chk(5'd26, 32'h0000_0000,  "rem overflow");
            chk(5'd27, 32'h0000_0000,  "divu min/max");
            chk(5'd28, 32'h8000_0000,  "remu min%max");

            // Large magnitudes
            op_md(DIV,  5'd7,  5'd5, 5'd2);
            op_md(REM,  5'd8,  5'd5, 5'd2);
            li(5'd12, 32'h89AB_CDEF);
            li(5'd13, 32'h0001_2345);
            op_md(DIV,  5'd14, 5'd12, 5'd13);            // operands forwarded into divider
            op_md(REM,  5'd15, 5'd12, 5'd13);
            op_md(DIVU, 5'd16, 5'd12, 5'd13);
            op_md(REMU, 5'd17, 5'd12, 5'd13);
            chk(5'd7,  32'hEDB6_DB6E,  "div min/7");
            chk(5'd8,  32'hFFFF_FFFE,  "rem min%7");
            chk(5'd14, 32'hFFFF_9800,  "div big");
            chk(5'd15, 32'hFFFF_D5EF,  "rem big");
            chk(5'd16, 32'h0000_7900,  "divu big");
            chk(5'd17, 32'h0000_30EF,  "remu big");

            // Dependent divide chain + consumers
            op_md(DIV,  5'd18, 5'd1, 5'd2);              // 14
            op_md(DIV,  5'd19, 5'd18, 5'd2);             // 2  (rs1 from EX/MEM)
            op_r(F7_BASE, ADD, 5'd20, 5'd19, 5'd18);     // 16
            op_md(MUL,  5'd21, 5'd20, 5'd19);            // 32
            op_ld(LW,   5'd22, 5'd10, 12'd12);           // 0x5A = 90
            op_md(DIVU, 5'd23, 5'd22, 5'd2);             // load-use into divider: 12
            op_md(REMU, 5'd24, 5'd22, 5'd2);             // 6
            chk(5'd19, 32'd2,          "div chain");
            chk(5'd20, 32'd16,         "div -> add");
            chk(5'd21, 32'd32,         "div -> mul");
            chk(5'd23, 32'd12,         "lw -> divu");
            chk(5'd24, 32'd6,          "lw -> remu");

            // ---------------- 5. Control hazards --------------------------
            li(5'd1, 32'd5);
            li(5'd2, 32'hFFFF_FFFD);                     // -3
            li(5'd3, 32'd5);
            op_i(ADD, 5'd30, 5'd0, 12'd0);               // taken-branch counter
            op_i(ADD, 5'd29, 5'd0, 12'd0);               // not-taken counter

            // Taken branches: skip two poison instructions
            op_br(BEQ,  5'd1, 5'd3, 13'd12); expect_gap(3); emit_poison; emit_poison; op_i(ADD, 5'd30, 5'd30, 12'd1);
            op_br(BNE,  5'd1, 5'd2, 13'd12); expect_gap(3); emit_poison; emit_poison; op_i(ADD, 5'd30, 5'd30, 12'd1);
            op_br(BLT,  5'd2, 5'd1, 13'd12); expect_gap(3); emit_poison; emit_poison; op_i(ADD, 5'd30, 5'd30, 12'd1);
            op_br(BGE,  5'd1, 5'd2, 13'd12); expect_gap(3); emit_poison; emit_poison; op_i(ADD, 5'd30, 5'd30, 12'd1);
            op_br(BGE,  5'd1, 5'd3, 13'd12); expect_gap(3); emit_poison; emit_poison; op_i(ADD, 5'd30, 5'd30, 12'd1);
            op_br(BLTU, 5'd1, 5'd2, 13'd12); expect_gap(3); emit_poison; emit_poison; op_i(ADD, 5'd30, 5'd30, 12'd1);
            op_br(BGEU, 5'd2, 5'd1, 13'd12); expect_gap(3); emit_poison; emit_poison; op_i(ADD, 5'd30, 5'd30, 12'd1);

            // Not-taken branches: fall-through must execute
            op_br(BEQ,  5'd1, 5'd2, 13'd8); expect_gap(1); op_i(ADD, 5'd29, 5'd29, 12'd1);
            op_br(BNE,  5'd1, 5'd3, 13'd8); expect_gap(1); op_i(ADD, 5'd29, 5'd29, 12'd1);
            op_br(BLT,  5'd1, 5'd2, 13'd8); expect_gap(1); op_i(ADD, 5'd29, 5'd29, 12'd1);
            op_br(BGE,  5'd2, 5'd1, 13'd8); expect_gap(1); op_i(ADD, 5'd29, 5'd29, 12'd1);
            op_br(BLTU, 5'd2, 5'd1, 13'd8); expect_gap(1); op_i(ADD, 5'd29, 5'd29, 12'd1);
            op_br(BGEU, 5'd1, 5'd2, 13'd8); expect_gap(1); op_i(ADD, 5'd29, 5'd29, 12'd1);
            chk(5'd30, 32'd7,          "taken branches");
            chk(5'd29, 32'd6,          "not-taken branches");

            // Backward loop: for (x5=0; x5<5;) { x5++; x7 += x5; }
            op_i(ADD, 5'd5, 5'd0, 12'd0);
            op_i(ADD, 5'd6, 5'd0, 12'd5);
            op_i(ADD, 5'd7, 5'd0, 12'd0);
            op_i(ADD, 5'd5, 5'd5, 12'd1);
            op_r(F7_BASE, ADD, 5'd7, 5'd7, 5'd5);
            op_br(BLT, 5'd5, 5'd6, -13'sd8);
            chk(5'd5,  32'd5,          "loop count");
            chk(5'd7,  32'd15,         "loop sum");

            // Branch operands from a load (load-use) and from ALU (forwarding)
            op_ld(LW, 5'd8, 5'd10, 12'd0);
            op_br(BEQ, 5'd8, 5'd8, 13'd12);  expect_gap(3); emit_poison; emit_poison;
            op_i(ADD, 5'd9, 5'd0, 12'd3);
            op_i(ADD, 5'd12, 5'd0, 12'd3);
            op_br(BEQ, 5'd9, 5'd12, 13'd12); expect_gap(3); emit_poison; emit_poison;
            op_i(ADD, 5'd30, 5'd30, 12'd1);
            chk(5'd30, 32'd8,          "fwd branch");

            // JAL: link = pc + 4, two wrong-path instructions flushed
            p_a = cur_pc(0);
            emit(enc_j(5'd13, 21'd12)); expect_gap(3); emit_poison; emit_poison;
            chk(5'd13, p_a + 32'd4,    "jal link");

            // JALR: target = (rs1 + imm) & ~1
            p_b = cur_pc(0);
            emit(enc_u(AUIPC, 5'd14, 20'd0));
            emit(enc_i(JALR, 3'b000, 5'd15, 5'd14, 12'd17)); expect_gap(3); // (p_b+17)&~1 = p_b+16
            emit_poison; emit_poison;
            chk(5'd15, p_b + 32'd8,    "jalr link");

            // Call / return
            p_c = cur_pc(0);
            emit(enc_j(5'd1, 21'd12)); expect_gap(3);    // call func (p_c+12)
            op_i(ADD, 5'd27, 5'd0, 12'd55);              // p_c+4 : after return
            emit(enc_j(5'd0, 21'd16)); expect_gap(3);    // p_c+8 : jump to p_c+24
            op_i(ADD, 5'd28, 5'd0, 12'd77);              // p_c+12: func body
            emit(enc_i(JALR, 3'b000, 5'd0, 5'd1, 12'd0)); expect_gap(RET_GAP); // p_c+16: ret
            emit_poison;                                 // p_c+20
            chk(5'd1,  p_c + 32'd4,    "call link");     // p_c+24
            chk(5'd27, 32'd55,         "after return");
            chk(5'd28, 32'd77,         "func body");

            // JALR whose base comes from a load (load-use)
            p_a = cur_pc(0);
            li(5'd16, p_a + 32'd28);                     // p_a .. p_a+4
            op_st(SW, 5'd16, 5'd10, 12'd24);             // p_a+8
            op_ld(LW, 5'd17, 5'd10, 12'd24);             // p_a+12
            emit(enc_i(JALR, 3'b000, 5'd18, 5'd17, 12'd0)); expect_gap(3); // p_a+16
            emit_poison;                                 // p_a+20
            emit_poison;                                 // p_a+24
            chk(5'd18, p_a + 32'd20,   "jalr from load"); // p_a+28

            // Poison counter must be untouched
            chk(5'd31, 32'd0,          "wrong-path flushed");

            // ---------------- End of test: tohost = 1 ---------------------
            op_i(ADD, 5'd1, 5'd0, 12'd1);
            op_i(ADD, 5'd2, 5'd0, 12'hFF0);              // x2 = 0xFFFFFFF0
            op_st(SW, 5'd1, 5'd2, 12'd0);
            emit(enc_j(5'd0, 21'd0));                    // halt: j .
        end
    endtask

    // ------------------------------------------------------------------------
    // Retirement monitor: wrong-path and pipeline-timing checks
    // ------------------------------------------------------------------------
    integer cycle      = 0;
    integer errors     = 0;
    integer retired    = 0;
    integer last_cycle = 0;
    integer last_idx   = -1;
    integer gap_checks = 0;

    always @(posedge clk) begin
        if (!reset) begin
            cycle <= cycle + 1;
            if (retire_valid) begin
                retired <= retired + 1;
                if (poison[retire_pc[11:2]]) begin
                    $display("[FAIL] wrong-path instruction retired at PC 0x%08h (cycle %0d)",
                             retire_pc, cycle);
                    errors = errors + 1;
                end
                if (last_idx >= 0 && gap_exp[last_idx] != 0) begin
                    gap_checks = gap_checks + 1;
                    if (cycle - last_cycle != gap_exp[last_idx]) begin
                        $display("[FAIL] PC 0x%08h: next retire after %0d cycles, expected %0d",
                                 last_idx * 4, cycle - last_cycle, gap_exp[last_idx]);
                        errors = errors + 1;
                    end
                end
                last_idx   <= retire_pc[11:2];
                last_cycle <= cycle;
            end
        end
    end

    // ------------------------------------------------------------------------
    // Main sequence
    // ------------------------------------------------------------------------
    integer k;
    integer sig_pass;
    reg [31:0] got;

    initial begin
        for (k = 0; k < DMEM_WORDS; k = k + 1)
            dmem[k] = 32'hDEAD_BEEF;
        build_program;
        $display("Config : USE_RADIX4=%0d USE_BPRED=%0d", USE_RADIX4, USE_BPRED);
        $display("Program: %0d instructions, %0d signature checks", pc_idx, sig_idx);

        reset = 1'b1;
        repeat (3) @(posedge clk);
        #1 reset = 1'b0;

        while (!tohost_done && cycle < MAX_CYCLES)
            @(posedge clk);
        repeat (2) @(posedge clk);

        if (!tohost_done) begin
            $display("[FAIL] timeout after %0d cycles (PC = 0x%08h)", cycle, imem_addr);
            errors = errors + 1;
        end

        sig_pass = 0;
        for (k = 0; k < sig_idx; k = k + 1) begin
            got = dmem[(SIG_BASE >> 2) + k];
            if (got === sig_exp[k]) begin
                sig_pass = sig_pass + 1;
            end else begin
                $display("[FAIL] %0s: got 0x%08h expected 0x%08h", sig_name[k], got, sig_exp[k]);
                errors = errors + 1;
            end
        end

        $display("--------------------------------------------------------------");
        $display("Cycles: %0d  Retired: %0d  CPI: %0d.%02d", cycle, retired,
                 (cycle * 100 / retired) / 100, (cycle * 100 / retired) % 100);
        $display("Signature checks passed: %0d / %0d", sig_pass, sig_idx);
        $display("Pipeline timing checks : %0d", gap_checks);
        if (errors == 0)
            $display("*** ALL TESTS PASSED ***");
        else
            $display("*** %0d ERROR(S) ***", errors);
        $display("--------------------------------------------------------------");
        $finish;
    end

endmodule
