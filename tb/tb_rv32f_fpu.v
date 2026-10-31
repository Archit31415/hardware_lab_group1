// ============================================================================
// tb_rv32f_fpu.v
// Randomized + directed unit test of rv32f_fpu (FADD.S / FSUB.S / FMUL.S /
// FDIV.S) against a behavioural reference model, and exact FDIV latency for
// the engine selected by +define+TB_RADIX4.
//
// Reference model (testbench only): the FP32 operands are widened to double,
// the operation is performed with Verilog `real` arithmetic and the double
// result is rounded to single (RNE) bit-exactly. Double rounding is
// innocuous for +, -, *, / because 53 >= 2*24 + 2, so this yields the
// correctly rounded FP32 result. The model applies the same IEEE subset as
// the RTL: flush-to-zero on inputs and on exponent underflow, canonical
// quiet NaN, x - x = +0.
// ============================================================================
`timescale 1ns / 1ps

module tb_rv32f_fpu;

    `include "rv32im_defs.vh"

`ifdef TB_RADIX4
    localparam USE_RADIX4 = 1;
`else
    localparam USE_RADIX4 = 0;
`endif
    localparam NORMAL_LAT = USE_RADIX4 ? 15 : 28;   // cycles FDIV.S spends in EX
    localparam N_RANDOM   = 20000;                  // per operation

    reg         clk = 1'b0, reset = 1'b1, valid = 1'b0;
    reg  [1:0]  fpu_op = FPU_ADD;
    reg  [31:0] op_a = 32'd0, op_b = 32'd0;
    wire [31:0] result;
    wire        busy, done;

    always #5 clk = ~clk;

    rv32f_fpu #(.USE_RADIX4(USE_RADIX4)) dut (
        .clk(clk), .reset(reset), .valid(valid), .fpu_op(fpu_op),
        .op_a(op_a), .op_b(op_b), .result(result),
        .fdiv_busy(busy), .fdiv_done(done)
    );

    // ------------------------------------------------------------------------
    // Reference model
    // ------------------------------------------------------------------------
    function [63:0] f2d;                    // normal FP32 -> double bits
        input [31:0] f;
        f2d = {f[31], {3'b000, f[30:23]} + 11'd896, f[22:0], 29'd0};
    endfunction

    function [31:0] d2f;                    // double -> FP32, RNE + FTZ
        input [63:0] d;
        integer    e;
        reg [24:0] m;
        begin
            if (d[62:0] == 63'd0) begin
                d2f = FP32_POS_ZERO;        // exact cancellation
            end else begin
                e = d[62:52] - 896;
                m = {2'b01, d[51:29]} + (d[28] & ((|d[27:0]) | d[29]));
                if (m[24]) begin
                    e = e + 1;
                    m = m >> 1;
                end
                if (e >= 255)     d2f = {d[63], 8'hFF, 23'd0};
                else if (e <= 0)  d2f = {d[63], 31'd0};
                else              d2f = {d[63], e[7:0], m[22:0]};
            end
        end
    endfunction

    function [31:0] ref_fp;
        input [1:0] op; input [31:0] a, b;
        reg  z_a, z_b, i_a, i_b, n_a, n_b, sb, rs;
        real ra, rb, rr;
        begin
            z_a = (a[30:23] == 8'h00);
            z_b = (b[30:23] == 8'h00);
            i_a = (a[30:23] == 8'hFF) && (a[22:0] == 0);
            i_b = (b[30:23] == 8'hFF) && (b[22:0] == 0);
            n_a = (a[30:23] == 8'hFF) && (a[22:0] != 0);
            n_b = (b[30:23] == 8'hFF) && (b[22:0] != 0);
            sb  = b[31] ^ (op == FPU_SUB);
            rs  = a[31] ^ b[31];
            ra  = $bitstoreal(f2d(a));
            rb  = $bitstoreal(f2d(b));
            case (op)
                FPU_ADD, FPU_SUB: begin
                    if (n_a || n_b || (i_a && i_b && (a[31] != sb))) ref_fp = FP32_QNAN;
                    else if (i_a)              ref_fp = {a[31], 8'hFF, 23'd0};
                    else if (i_b)              ref_fp = {sb, 8'hFF, 23'd0};
                    else if (z_a && z_b)       ref_fp = {a[31] & sb, 31'd0};
                    else if (z_a)              ref_fp = {sb, b[30:0]};
                    else if (z_b)              ref_fp = a;
                    else begin
                        rr = (op == FPU_SUB) ? ra - rb : ra + rb;
                        ref_fp = d2f($realtobits(rr));
                    end
                end
                FPU_MUL: begin
                    if (n_a || n_b || (z_a && i_b) || (i_a && z_b)) ref_fp = FP32_QNAN;
                    else if (i_a || i_b)       ref_fp = {rs, 8'hFF, 23'd0};
                    else if (z_a || z_b)       ref_fp = {rs, 31'd0};
                    else begin
                        rr = ra * rb;
                        ref_fp = d2f($realtobits(rr));
                    end
                end
                default: begin
                    if (n_a || n_b || (z_a && z_b) || (i_a && i_b)) ref_fp = FP32_QNAN;
                    else if (z_b || i_a)       ref_fp = {rs, 8'hFF, 23'd0};
                    else if (z_a || i_b)       ref_fp = {rs, 31'd0};
                    else begin
                        rr = ra / rb;
                        ref_fp = d2f($realtobits(rr));
                    end
                end
            endcase
        end
    endfunction

    // ------------------------------------------------------------------------
    // Stimulus helpers
    // ------------------------------------------------------------------------
    integer errors = 0, tests = 0, lat;
    integer n_op [0:3];

    task run_one;
        input [1:0] op; input [31:0] a, b;
        reg   [31:0] exp;
        integer      exp_lat;
        begin
            exp = ref_fp(op, a, b);
            // New operands arrive just after a clock edge, as in the pipeline
            @(posedge clk); #1;
            fpu_op = op; op_a = a; op_b = b; valid = 1'b1;
            lat = 1;
            @(negedge clk);
            if (op == FPU_DIV) begin
                while (!done && lat < 64) begin
                    @(negedge clk);
                    lat = lat + 1;
                end
                exp_lat = ((a[30:23] == 8'h00) || (a[30:23] == 8'hFF) ||
                           (b[30:23] == 8'h00) || (b[30:23] == 8'hFF)) ? 1 : NORMAL_LAT;
                if (lat != exp_lat) begin
                    if (errors < 20)
                        $display("[FAIL] fdiv latency %08h / %08h: %0d cycles, expected %0d",
                                 a, b, lat, exp_lat);
                    errors = errors + 1;
                end
            end else if (busy || done) begin
                if (errors < 20)
                    $display("[FAIL] divider active during op %0d", op);
                errors = errors + 1;
            end
            if (result !== exp) begin
                if (errors < 20)
                    $display("[FAIL] op %0d: %08h , %08h -> %08h, expected %08h",
                             op, a, b, result, exp);
                errors = errors + 1;
            end
            tests    = tests + 1;
            n_op[op] = n_op[op] + 1;
        end
    endtask

    // Random FP32 with a mix of special values, exponent ranges and patterns
    function [31:0] rnd_fp;
        input integer dummy;
        reg [31:0] r, f;
        reg [3:0]  cat;
        begin
            r   = $random;
            f   = $random;
            cat = r[3:0];
            case (cat)
                4'd0:    rnd_fp = {r[31], 31'd0};                         // +-0
                4'd1:    rnd_fp = {r[31], 8'h00, f[22:0] | 23'd1};        // subnormal
                4'd2:    rnd_fp = {r[31], 8'hFF, 23'd0};                  // +-Inf
                4'd3:    rnd_fp = {r[31], 8'hFF, f[22:0] | 23'd1};        // NaN
                4'd4:    rnd_fp = {r[31], 8'hFE - {7'd0, f[23]}, f[22:0]};// huge
                4'd5:    rnd_fp = {r[31], 8'h01 + {7'd0, f[23]}, f[22:0]};// tiny
                4'd6:    rnd_fp = {r[31], 8'd127, f[22:0] & 23'h7F0000};  // short mantissa
                4'd7:    rnd_fp = {r[31], 8'd127, 23'h7FFFFF};            // 1.99999
                4'd8, 4'd9, 4'd10:
                         rnd_fp = {r[31], 8'd112 + {3'd0, f[27:23]}, f[22:0]}; // mid range
                default: rnd_fp = {r[31], (f[30:23] == 8'h00) ? 8'h01 :
                                          (f[30:23] == 8'hFF) ? 8'hFE : f[30:23], f[22:0]};
            endcase
        end
    endfunction

    // Operand close to 'a' (cancellation / exact-tie stress for add/sub)
    function [31:0] near_fp;
        input [31:0] a;
        reg [31:0] r;
        begin
            r = $random;
            case (r[2:0])
                3'd0:    near_fp = a;
                3'd1:    near_fp = {~a[31], a[30:0]};
                3'd2:    near_fp = {r[31], a[30:8], r[15:8]};
                3'd3:    near_fp = {r[31], a[30:23] + {6'd0, r[9:8]}, r[30:8]};
                3'd4:    near_fp = {r[31], a[30:23] - 8'd24 - {6'd0, r[9:8]}, r[30:8]};
                3'd5:    near_fp = {r[31], a[30:23] - 8'd1, a[22:0] ^ {r[14:0], 8'd0}};
                default: near_fp = {r[31], a[30:0] ^ {29'd0, r[10:8]}};
            endcase
        end
    endfunction

    integer k, op;
    reg [31:0] a, b;

    initial begin
        n_op[0] = 0; n_op[1] = 0; n_op[2] = 0; n_op[3] = 0;
        repeat (3) @(posedge clk);
        reset = 1'b0;

        // ---- Directed vectors --------------------------------------------------
        run_one(FPU_ADD, 32'h3FC0_0000, 32'h4010_0000);  // 1.5 + 2.25 = 3.75
        run_one(FPU_SUB, 32'h4070_0000, 32'h40A0_0000);  // 3.75 - 5.0 = -1.25
        run_one(FPU_MUL, 32'hBFA0_0000, 32'h4080_0000);  // -1.25 * 4.0 = -5.0
        run_one(FPU_DIV, 32'h4110_0000, 32'h4000_0000);  // 9.0 / 2.0 = 4.5
        run_one(FPU_MUL, 32'h4090_0000, 32'h0000_0000);  // 4.5 * 0 = +0
        run_one(FPU_DIV, 32'h3F80_0000, 32'h0000_0000);  // 1 / 0 = +Inf
        run_one(FPU_DIV, 32'h0000_0000, 32'h0000_0000);  // 0 / 0 = QNaN
        run_one(FPU_DIV, 32'h3F80_0000, 32'h4040_0000);  // 1 / 3 = 0x3EAAAAAB
        run_one(FPU_DIV, 32'h4000_0000, 32'h4040_0000);  // 2 / 3
        run_one(FPU_DIV, 32'h3F80_0000, 32'h3F80_0001);  // q < 1 -> normalize
        run_one(FPU_DIV, 32'h3FFF_FFFF, 32'h3F80_0000);  // q just below 2
        run_one(FPU_DIV, 32'h7F7F_FFFF, 32'h3F00_0000);  // overflow -> +Inf
        run_one(FPU_DIV, 32'h0080_0000, 32'h4000_0000);  // underflow -> +0
        run_one(FPU_ADD, 32'h3F80_0000, 32'h3380_0000);  // 1 + 2^-24: tie -> even (1.0)
        run_one(FPU_ADD, 32'h3F80_0001, 32'h3380_0000);  // tie -> even (round up)
        run_one(FPU_ADD, 32'h3F80_0000, 32'h3380_0001);  // just above tie
        run_one(FPU_SUB, 32'h3F80_0000, 32'h3F80_0000);  // x - x = +0
        run_one(FPU_ADD, 32'h8000_0000, 32'h8000_0000);  // -0 + -0 = -0
        run_one(FPU_SUB, 32'h8000_0000, 32'h0000_0000);  // -0 - +0 = -0
        run_one(FPU_ADD, 32'h7F80_0000, 32'hFF80_0000);  // Inf - Inf = QNaN
        run_one(FPU_ADD, 32'h7F7F_FFFF, 32'h7F7F_FFFF);  // overflow -> +Inf
        run_one(FPU_SUB, 32'h0080_0001, 32'h0080_0000);  // underflow -> +0
        run_one(FPU_SUB, 32'h3F80_0000, 32'h3F7F_FFFF);  // massive cancellation
        run_one(FPU_ADD, 32'h4B7F_FFFF, 32'h3F00_0000);  // carry-out on rounding
        run_one(FPU_MUL, 32'h3FFF_FFFF, 32'h3FFF_FFFF);  // product in [2,4)
        run_one(FPU_MUL, 32'h7F80_0000, 32'h0000_0000);  // Inf * 0 = QNaN
        run_one(FPU_MUL, 32'hFF80_0000, 32'h4000_0000);  // -Inf * 2 = -Inf
        run_one(FPU_MUL, 32'h0080_0000, 32'h3F00_0000);  // underflow -> +0
        run_one(FPU_MUL, 32'h7F00_0000, 32'h4000_0000);  // overflow -> +Inf
        run_one(FPU_MUL, 32'h7FC0_1234, 32'h3F80_0000);  // NaN in -> canonical QNaN
        run_one(FPU_DIV, 32'h7F80_0000, 32'h7F80_0000);  // Inf / Inf = QNaN
        run_one(FPU_DIV, 32'hC000_0000, 32'h7F80_0000);  // -2 / Inf = -0
        run_one(FPU_DIV, 32'h7F80_0000, 32'hC000_0000);  // Inf / -2 = -Inf
        run_one(FPU_DIV, 32'h0000_0001, 32'h3F80_0000);  // subnormal / 1 = +0 (FTZ)

        // ---- Back-to-back FDIV (FSM must restart from IDLE) ---------------------
        run_one(FPU_DIV, 32'h4120_0000, 32'h4040_0000);
        run_one(FPU_DIV, 32'hC120_0000, 32'h4040_0000);
        run_one(FPU_DIV, 32'h3F80_0000, 32'h0000_0000);
        run_one(FPU_DIV, 32'h4120_0000, 32'hC0E0_0000);

        // ---- Random vectors ---------------------------------------------------
        for (op = 0; op < 4; op = op + 1) begin
            for (k = 0; k < ((op == FPU_DIV) ? N_RANDOM / 4 : N_RANDOM); k = k + 1) begin
                a = rnd_fp(0);
                b = ((op <= FPU_SUB) && k[0]) ? near_fp(a) : rnd_fp(0);
                run_one(op[1:0], a, b);
            end
        end

        valid = 1'b0;
        if (errors == 0)
            $display("rv32f_fpu (USE_RADIX4=%0d): %0d tests PASSED (add %0d, sub %0d, mul %0d, div %0d), fdiv latency %0d cycles",
                     USE_RADIX4, tests, n_op[0], n_op[1], n_op[2], n_op[3], NORMAL_LAT);
        else
            $display("rv32f_fpu (USE_RADIX4=%0d): %0d / %0d tests FAILED", USE_RADIX4, errors, tests);
        $finish;
    end

endmodule
