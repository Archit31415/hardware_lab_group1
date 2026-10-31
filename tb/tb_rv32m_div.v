// ============================================================================
// tb_rv32m_div.v
// Randomized + directed unit test of rv32m_div against a behavioural
// reference model (testbench-only use of / and %). Checks results and
// exact latency for the engine selected by +define+TB_RADIX4.
// ============================================================================
`timescale 1ns / 1ps

module tb_rv32m_div;

`ifdef TB_RADIX4
    localparam USE_RADIX4 = 1;
`else
    localparam USE_RADIX4 = 0;
`endif
    localparam NORMAL_LAT = USE_RADIX4 ? 19 : 35;   // cycles from start to done
    localparam N_RANDOM   = 4000;

    reg         clk = 1'b0, reset = 1'b1, start = 1'b0;
    reg  [2:0]  funct3;
    reg  [31:0] rs1, rs2;
    wire        busy, done;
    wire [31:0] result;

    always #5 clk = ~clk;

    rv32m_div #(.USE_RADIX4(USE_RADIX4)) dut (
        .clk(clk), .reset(reset), .start(start), .funct3(funct3),
        .rs1(rs1), .rs2(rs2), .div_busy(busy), .div_done(done), .div_result(result)
    );

    function [31:0] ref_div;
        input [2:0] f3; input [31:0] a, b;
        reg   [31:0] ua, ub, q, r;
        begin
            ua = (a[31] && !f3[0]) ? -a : a;
            ub = (b[31] && !f3[0]) ? -b : b;
            if (b == 0) begin
                q = 32'hFFFF_FFFF; r = a;
            end else if (!f3[0] && a == 32'h8000_0000 && b == 32'hFFFF_FFFF) begin
                q = 32'h8000_0000; r = 0;
            end else begin
                q = ua / ub; r = ua % ub;
                if (!f3[0] && (a[31] ^ b[31])) q = -q;
                if (!f3[0] && a[31])           r = -r;
            end
            ref_div = f3[1] ? r : q;
        end
    endfunction

    integer errors = 0, tests = 0, lat;

    task run_one;
        input [2:0] f3; input [31:0] a, b;
        reg   [31:0] exp;
        integer exp_lat;
        begin
            @(negedge clk);
            funct3 = f3; rs1 = a; rs2 = b; start = 1'b1; lat = 1;
            #1;
            exp = ref_div(f3, a, b);
            exp_lat = (b == 0 || (!f3[0] && a == 32'h8000_0000 && b == 32'hFFFF_FFFF)) ? 1 : NORMAL_LAT;
            while (!done) begin
                @(negedge clk);
                #1;
                lat = lat + 1;
            end
            tests = tests + 1;
            if (result !== exp || lat != exp_lat) begin
                errors = errors + 1;
                if (errors <= 10)
                    $display("[FAIL] f3=%0d a=%08h b=%08h got %08h (lat %0d) exp %08h (lat %0d)",
                             f3, a, b, result, lat, exp, exp_lat);
            end
            @(negedge clk);       // instruction leaves EX
            start = 1'b0;
        end
    endtask

    integer i, f;
    reg [31:0] ra, rb;
    initial begin
        repeat (2) @(negedge clk);
        reset = 1'b0;
        for (f = 4; f < 8; f = f + 1) begin
            run_one(f, 32'd100, 32'd7);         run_one(f, -32'd100, 32'd7);
            run_one(f, 32'd100, -32'd7);        run_one(f, -32'd100, -32'd7);
            run_one(f, 32'h8000_0000, 32'hFFFF_FFFF);
            run_one(f, 32'h8000_0000, 32'd1);   run_one(f, 32'hFFFF_FFFF, 32'd1);
            run_one(f, 32'hFFFF_FFFF, 32'hFFFF_FFFF);
            run_one(f, 32'd5, 32'd0);           run_one(f, 32'd0, 32'd5);
            run_one(f, 32'd1071, 32'd462);      run_one(f, 32'h7FFF_FFFF, 32'h8000_0000);
        end
        for (i = 0; i < N_RANDOM; i = i + 1) begin
            ra = $random; rb = $random;
            case (i % 4)                         // vary divisor magnitude
                1: rb = rb >> (rb[4:0]);
                2: rb = rb & 32'hFF;
                3: ra = ra >> (ra[4:0]);
            endcase
            run_one(4 + (i % 4), ra, rb);
        end
        if (errors == 0)
            $display("rv32m_div (USE_RADIX4=%0d): %0d tests PASSED, latency %0d cycles", USE_RADIX4, tests, NORMAL_LAT);
        else
            $display("rv32m_div (USE_RADIX4=%0d): %0d / %0d FAILED", USE_RADIX4, errors, tests);
        $finish;
    end
endmodule
